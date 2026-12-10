import UIKit
import PencilKit

final class ImagePagesSession {
    let document: ImagePageDocument
    let loader: any ImagePageLoader
    let pageCount: Int
    let book: Book
    let geometry: ImagePagesGeometry
    let pipeline: ImagePagesPipeline
    let markup: ImagePagesMarkupController
    let textStore: ImagePagesTextStore
    private(set) var appearance: ReaderAppearance
    private(set) var style: ImagePagesStyle
    private(set) var isRightToLeft: Bool
    private(set) var layoutStamp = 0
    private(set) var page = 0
    private(set) var offset: Double = 0
    private(set) var displayPage = 0
    private(set) var progression: Double = 0
    private(set) var hasShownImage = false
    var screenScale: CGFloat = 2
    weak var rootView: ImagePagesRootView?
    var onPositionChange: (() -> Void)?
    var onFirstImage: (() -> Void)?
    private var sizeTask: Task<Void, Never>?
    private var cropLoadTask: Task<Void, Never>?
    private var cropSaveTask: Task<Void, Never>?
    private var geometryChangeScheduled = false
    private var cropsDirty = false
    private let cropURL: URL
    private var isInvalidated = false
    private var isSceneActive = true
    private var sizeScanIndex = 0

    init(document: ImagePageDocument, book: Book, appearance: ReaderAppearance) {
        self.document = document
        self.loader = document.loader
        self.pageCount = max(0, document.loader.pageCount)
        self.book = book
        self.appearance = appearance
        self.style = ImagePagesStyle(settings: appearance.fixed)
        self.isRightToLeft = Self.rightToLeft(document: document, settings: appearance.fixed)
        self.geometry = ImagePagesGeometry(pageCount: max(0, document.loader.pageCount), cropEnabled: !appearance.fixed.showPageMargins)
        self.pipeline = ImagePagesPipeline(loader: document.loader)
        self.markup = ImagePagesMarkupController(bookID: book.id, drawsImmediately: appearance.pencil.drawsImmediately, pencilOnly: appearance.pencil.pencilOnlyDrawing, inkStyle: ImagePagesStyle(settings: appearance.fixed).inkInterfaceStyle)
        self.textStore = ImagePagesTextStore(loader: document.loader)
        self.cropURL = ImagePagesCropStore.url(bookID: book.id, fingerprint: book.fingerprint)
        if let position = book.position, pageCount > 0 {
            page = min(max(position.index, 0), pageCount - 1)
            offset = min(max(position.offset, 0), 1)
            displayPage = page
            progression = min(max(position.progression, 0), 1)
        }
        pipeline.onDecoded = { [weak self] page, output in
            self?.handleDecoded(page: page, output: output)
        }
        markup.currentPage = { [weak self] in
            self?.displayPage ?? 0
        }
    }

    static func rightToLeft(document: ImagePageDocument, settings: FixedLayoutSettings) -> Bool {
        settings.textDirection == .rightToLeft || document.isRightToLeft
    }

    func start() {
        markup.loadIndex()
        let url = cropURL
        cropLoadTask = Task { [weak self] in
            let stored = await ImagePagesCropStore.load(from: url)
            guard let self, !self.isInvalidated, !Task.isCancelled, !stored.isEmpty else { return }
            self.geometry.restoreCrops(stored)
            if self.geometry.cropEnabled {
                self.scheduleGeometryChange()
            }
        }
        startSizeScan()
    }

    private func startSizeScan() {
        guard sizeScanIndex < pageCount, !isInvalidated, isSceneActive else { return }
        let loader = self.loader
        let count = pageCount
        let initialIndex = sizeScanIndex
        sizeTask = Task(priority: .utility) { [weak self] in
            var start = initialIndex
            var chunk = 24
            while start < count {
                if Task.isCancelled { return }
                let end = min(count, start + chunk)
                let sizes = await Self.readSizes(loader: loader, range: start..<end)
                guard let self, !Task.isCancelled, !self.isInvalidated else { return }
                var changed = false
                for (index, size) in sizes {
                    if let size, self.geometry.setSize(size, for: index, isNatural: false) {
                        changed = true
                    }
                }
                if changed { self.scheduleGeometryChange() }
                start = end
                self.sizeScanIndex = end
                chunk = min(256, chunk * 2)
            }
        }
    }

    @concurrent private static func readSizes(loader: any ImagePageLoader, range: Range<Int>) async -> [(Int, CGSize?)] {
        var result: [(Int, CGSize?)] = []
        result.reserveCapacity(range.count)
        for index in range {
            if Task.isCancelled { break }
            let size = loader.pageSize(at: index)
            if let size, size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite {
                result.append((index, size))
            } else {
                result.append((index, nil))
            }
        }
        return result
    }

    private func handleDecoded(page: Int, output: ImagePagesDecodeOutput) {
        var changed = false
        if output.sourceSize.width > 0, output.sourceSize.height > 0 {
            if geometry.setSize(output.sourceSize, for: page, isNatural: output.isNatural) { changed = true }
        }
        if let crop = output.crop {
            if geometry.setCrop(crop, for: page) { changed = true }
            cropsDirty = true
            scheduleCropSave()
        }
        if changed {
            layoutStamp += 1
            rootView?.modeView?.geometryDidChange()
        }
        if output.image == nil, output.sourceSize == .zero {
            imageDidAppear()
        }
    }

    private func scheduleGeometryChange() {
        guard !geometryChangeScheduled else { return }
        geometryChangeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard !Task.isCancelled, let self, !self.isInvalidated else { return }
            self.geometryChangeScheduled = false
            self.layoutStamp += 1
            self.rootView?.modeView?.geometryDidChange()
        }
    }

    private func scheduleCropSave() {
        guard cropSaveTask == nil else { return }
        cropSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, !self.isInvalidated else { return }
            self.cropSaveTask = nil
            self.saveCrops()
        }
    }

    private func saveCrops() {
        guard cropsDirty else { return }
        cropsDirty = false
        let crops = geometry.knownCrops()
        let url = cropURL
        BackgroundPersistence.perform {
            ImagePagesCropStore.save(crops, to: url)
        }
    }

    func setSceneActive(_ active: Bool) {
        guard !isInvalidated, active != isSceneActive else { return }
        isSceneActive = active
        pipeline.setSceneActive(active)
        if active {
            startSizeScan()
            rootView?.setNeedsLayout()
        } else {
            rootView?.modeView?.haltMomentum()
            sizeTask?.cancel()
            markup.flushPending()
            saveCrops()
        }
    }

    func trimMemory() {
        pipeline.trim()
        textStore.trim()
        let loader = loader
        Task.detached(priority: .utility) { loader.trimMemory() }
    }

    func loadImage(into view: ImagePagesPageView, displaySize: CGSize, priority: ImagePagesRequestPriority) {
        let page = view.pageIndex
        guard geometry.contains(page), displaySize.width > 0.5, displaySize.height > 0.5 else { return }
        let source = geometry.sourceRect(page)
        let fullPixels = CGSize(width: displaySize.width / max(source.width, 0.01) * screenScale, height: displaySize.height / max(source.height, 0.01) * screenScale)
        let natural = pipeline.limit(page: page, naturalLongSide: geometry.naturalLongSide(page))
        let needed = pipeline.neededLongSide(fullPixelSize: fullPixels, naturalLongSide: natural)
        let treatment = style.treatment
        let treatmentKey = treatment.cacheKey
        let wantsCrop = geometry.needsCrop(page)
        if pipeline.hasFailed(page: page) {
            view.showFailure()
            imageDidAppear()
            return
        }
        if view.isSharp(for: needed, treatmentKey: treatmentKey) {
            if wantsCrop { pipeline.requestCrop(page: page) }
            if view.isOversized(for: needed) {
                replaceOversized(view, page: page, needed: needed, natural: natural, treatment: treatment)
            }
            return
        }
        if let cached = pipeline.bestCached(page: page, treatmentKey: treatmentKey, needed: needed) {
            view.setImage(cached)
            imageDidAppear()
            if cached.satisfies(needed) {
                if wantsCrop { pipeline.requestCrop(page: page) }
                return
            }
        }
        let bucket = pipeline.bucket(for: needed, naturalLongSide: natural)
        pipeline.request(page: page, longSide: bucket, treatment: treatment, priority: priority, wantsCrop: wantsCrop, owner: view) { [weak self, weak view] entry in
            guard let self, let view, view.pageIndex == page else { return }
            if let entry {
                view.setImage(entry)
                self.imageDidAppear()
            } else if self.pipeline.hasFailed(page: page) {
                if !view.hasImage { view.showFailure() }
                self.imageDidAppear()
            } else if self.pipeline.limit(page: page, naturalLongSide: self.geometry.naturalLongSide(page)).map({ $0 < bucket }) ?? false {
                self.loadImage(into: view, displaySize: displaySize, priority: priority)
            } else {
                if !view.hasImage { view.showFailure() }
                self.imageDidAppear()
            }
        }
    }

    private func replaceOversized(_ view: ImagePagesPageView, page: Int, needed: Int, natural: Int?, treatment: ImagePagesTreatment) {
        let current = view.loadedLongSide
        if let cached = pipeline.bestCached(page: page, treatmentKey: treatment.cacheKey, needed: needed), cached.satisfies(needed), cached.longSide < current {
            view.setImage(cached, allowDowngrade: true)
            return
        }
        let bucket = pipeline.bucket(for: needed, naturalLongSide: natural)
        guard bucket < current else { return }
        pipeline.request(page: page, longSide: bucket, treatment: treatment, priority: .prefetch, wantsCrop: false, owner: view) { [weak view] entry in
            guard let view, let entry, view.pageIndex == page, view.loadedLongSide == current else { return }
            view.setImage(entry, allowDowngrade: true)
        }
    }

    func prefetch(page: Int, displaySize: CGSize) {
        guard geometry.contains(page), displaySize.width > 0.5, displaySize.height > 0.5, !pipeline.hasFailed(page: page) else { return }
        let source = geometry.sourceRect(page)
        let fullPixels = CGSize(width: displaySize.width / max(source.width, 0.01) * screenScale, height: displaySize.height / max(source.height, 0.01) * screenScale)
        let natural = pipeline.limit(page: page, naturalLongSide: geometry.naturalLongSide(page))
        let needed = pipeline.neededLongSide(fullPixelSize: fullPixels, naturalLongSide: natural)
        let treatment = style.treatment
        if let cached = pipeline.bestCached(page: page, treatmentKey: treatment.cacheKey, needed: needed), cached.satisfies(needed) {
            return
        }
        let bucket = pipeline.bucket(for: needed, naturalLongSide: natural)
        pipeline.request(page: page, longSide: bucket, treatment: treatment, priority: .prefetch, wantsCrop: geometry.needsCrop(page), owner: nil, completion: nil)
    }

    func retain(pages: Set<Int>) {
        pipeline.cancelRequests(keeping: pages)
    }

    private func imageDidAppear() {
        guard !hasShownImage else { return }
        hasShownImage = true
        onFirstImage?()
    }

    func markEmptyDocumentReady() {
        guard !hasShownImage else { return }
        hasShownImage = true
        onFirstImage?()
    }

    func reportPaged(pages: [Int]) {
        guard let first = pages.min(), let last = pages.max(), pageCount > 0 else {
            page = 0
            offset = 0
            displayPage = 0
            progression = 1
            onPositionChange?()
            return
        }
        page = first
        offset = 0
        displayPage = last >= pageCount - 1 ? last : first
        if pageCount <= 1 || last >= pageCount - 1 {
            progression = 1
        } else {
            progression = Double(first) / Double(pageCount - 1)
        }
        onPositionChange?()
    }

    func reportStrip(page: Int, offset: Double, displayPage: Int, progression: Double) {
        self.page = page
        self.offset = offset
        self.displayPage = displayPage
        self.progression = progression
        onPositionChange?()
    }

    func setPendingPosition(page: Int, offset: Double) {
        guard pageCount > 0 else { return }
        self.page = min(max(page, 0), pageCount - 1)
        self.offset = min(max(offset, 0), 1)
        self.displayPage = self.page
    }

    var accessibilityPositionText: String {
        String(localized: "Page \(displayPage + 1) of \(max(pageCount, 1))")
    }

    struct AppearanceChange {
        var paging = false
        var layout = false
        var style = false
    }

    func apply(_ newValue: ReaderAppearance) -> AppearanceChange {
        let old = appearance
        appearance = newValue
        var change = AppearanceChange()
        let newStyle = ImagePagesStyle(settings: newValue.fixed)
        if newStyle != style {
            style = newStyle
            change.style = true
            pipeline.cancelRequests(otherThan: newStyle.treatment.cacheKey)
        }
        let rtl = Self.rightToLeft(document: document, settings: newValue.fixed)
        let rtlChanged = rtl != isRightToLeft
        isRightToLeft = rtl
        let cropChanged = geometry.setCropEnabled(!newValue.fixed.showPageMargins)
        change.paging = old.fixed.paging != newValue.fixed.paging
        change.layout = change.paging || rtlChanged || cropChanged
            || old.fixed.zoomMode != newValue.fixed.zoomMode
            || old.fixed.twoPagesInLandscape != newValue.fixed.twoPagesInLandscape
            || old.fixed.skipCover != newValue.fixed.skipCover
        if change.layout { layoutStamp += 1 }
        markup.configure(drawsImmediately: newValue.pencil.drawsImmediately, pencilOnly: newValue.pencil.pencilOnlyDrawing)
        markup.inkStyle = style.inkInterfaceStyle
        return change
    }

    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true
        sizeTask?.cancel()
        sizeTask = nil
        cropSaveTask?.cancel()
        cropSaveTask = nil
        cropLoadTask?.cancel()
        saveCrops()
        pipeline.invalidate()
        markup.invalidate()
        onPositionChange = nil
        onFirstImage = nil
        rootView = nil
    }
}

final class ImagePagesRootView: UIView, UIGestureRecognizerDelegate {
    private let session: ImagePagesSession
    private(set) var modeView: (any ImagePagesModeView)?
    private var modeKind: PagingMode?
    private let singleTap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private var emptyLabel: UILabel?
    var onTap: ((CGPoint, CGSize) -> Void)?
    var onDismantle: ((ImagePagesRootView) -> Void)?

    init(session: ImagePagesSession) {
        self.session = session
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = session.style.backgroundColor
        doubleTap.numberOfTapsRequired = 2
        doubleTap.addTarget(self, action: #selector(handleDoubleTap(_:)))
        doubleTap.delegate = self
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        singleTap.addTarget(self, action: #selector(handleSingleTap(_:)))
        singleTap.delegate = self
        addGestureRecognizer(doubleTap)
        addGestureRecognizer(singleTap)
        applyTapTouchPolicy()
        rebuildMode()
        registerForTraitChanges([UITraitDisplayScale.self]) { (view: ImagePagesRootView, _: UITraitCollection) in
            view.displayScaleDidChange()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var undoManager: UndoManager? { session.markup.undoManager }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateScreenScale()
    }

    private func updateScreenScale() {
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : (window?.windowScene?.screen.scale ?? 0)
        if scale > 0 { session.screenScale = scale }
    }

    private func displayScaleDidChange() {
        let previous = session.screenScale
        updateScreenScale()
        if abs(previous - session.screenScale) > 0.01 {
            modeView?.styleDidChange()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        modeView?.frame = bounds
        emptyLabel?.frame = bounds.insetBy(dx: 24, dy: 24)
    }

    func rebuildMode() {
        let kind = session.appearance.fixed.paging
        if modeView != nil && kind == modeKind { return }
        if let modeView {
            modeView.teardown()
            modeView.removeFromSuperview()
        }
        modeView = nil
        modeKind = kind
        guard session.pageCount > 0 else {
            showEmptyState()
            return
        }
        let view: any ImagePagesModeView = kind == .horizontal ? ImagePagesPagedView(session: session) : ImagePagesStripView(session: session)
        view.frame = bounds
        insertSubview(view, at: 0)
        modeView = view
        view.markupDidChange()
    }

    private var emptyTextColor: UIColor {
        session.style.scheme.isDark ? UIColor(white: 0.7, alpha: 1) : UIColor(white: 0.4, alpha: 1)
    }

    private func showEmptyState() {
        if let emptyLabel {
            emptyLabel.textColor = emptyTextColor
            return
        }
        let label = UILabel()
        label.text = String(localized: "This document has no pages.")
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = emptyTextColor
        addSubview(label)
        emptyLabel = label
        DispatchQueue.main.async { [weak session] in
            session?.markEmptyDocumentReady()
        }
    }

    func appearanceDidChange(_ change: ImagePagesSession.AppearanceChange) {
        backgroundColor = session.style.backgroundColor
        emptyLabel?.textColor = emptyTextColor
        if change.paging {
            rebuildMode()
            return
        }
        if change.layout {
            modeView?.settingsDidChange()
        }
        if change.style {
            modeView?.styleDidChange()
        }
        markupDidChange()
    }

    func markupDidChange() {
        applyTapTouchPolicy()
        modeView?.markupDidChange()
    }

    private func applyTapTouchPolicy() {
        let policy = session.markup.touchPolicy
        policy.apply(to: singleTap)
        policy.apply(to: doubleTap)
    }

    func dismantle() {
        onDismantle?(self)
        onDismantle = nil
        onTap = nil
    }

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onTap?(recognizer.location(in: self), bounds.size)
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let modeView else { return }
        modeView.handleDoubleTap(at: recognizer.location(in: modeView))
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === singleTap || gestureRecognizer === doubleTap {
            return !session.markup.requiresTwoFingerScrolling
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.type == .pencil && session.markup.capturesPencil { return false }
        if session.markup.requiresTwoFingerScrolling { return false }
        if touch.view is UIControl { return false }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer
    }
}
