import UIKit
import PDFKit
import PencilKit

nonisolated struct PDFReaderLayout: Equatable, Sendable {
    var horizontal = false
    var twoUp = false
    var pageController = false

    var isPaged: Bool { horizontal }
}

nonisolated struct PDFReaderOutline {
    var entries: [TOCEntry] = []
    var destinations: [Int: PDFDestination] = [:]
}

nonisolated enum PDFReaderLoadResult: Sendable {
    case opened(PDFReaderBox<PDFDocument>, PDFReaderBox<PDFReaderOutline>)
    case locked(PDFReaderBox<PDFDocument>)
    case failed(String)
}

nonisolated enum PDFReaderLoader {
    @concurrent static func open(url: URL) async -> PDFReaderLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failed(DocumentError.notFound.errorDescription ?? "")
        }
        guard let document = PDFDocument(url: url) else {
            return .failed(DocumentError.corrupted(String(localized: "The PDF could not be read.")).errorDescription ?? "")
        }
        if document.isLocked {
            return .locked(PDFReaderBox(value: document))
        }
        return .opened(PDFReaderBox(value: document), PDFReaderBox(value: outline(of: document)))
    }

    @concurrent static func prepare(_ box: PDFReaderBox<PDFDocument>) async -> PDFReaderBox<PDFReaderOutline> {
        PDFReaderBox(value: outline(of: box.value))
    }

    static func outline(of document: PDFDocument) -> PDFReaderOutline {
        var result = PDFReaderOutline()
        guard let root = document.outlineRoot else { return result }
        var nextID = 0

        func pageIndex(of node: PDFOutline) -> Int? {
            let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination
            guard let page = destination?.page else { return nil }
            let index = document.index(for: page)
            return index == NSNotFound ? nil : index
        }

        func firstDescendantPage(_ node: PDFOutline, depth: Int) -> Int? {
            guard depth < 16 else { return nil }
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let index = pageIndex(of: child) { return index }
                if let index = firstDescendantPage(child, depth: depth + 1) { return index }
            }
            return nil
        }

        func visit(_ node: PDFOutline, level: Int, depth: Int) {
            guard depth < 32, nextID < 50000 else { return }
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                let title = PDFReaderText.collapse(child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                var childLevel = level
                if !title.isEmpty, let index = pageIndex(of: child) ?? firstDescendantPage(child, depth: 0) {
                    let id = nextID
                    nextID += 1
                    result.entries.append(TOCEntry(id: id, title: title, level: level, index: index))
                    if let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination {
                        result.destinations[id] = destination
                    }
                    childLevel = level + 1
                }
                visit(child, level: childLevel, depth: depth + 1)
            }
        }

        visit(root, level: 0, depth: 0)
        return result
    }
}

final class PDFReaderController: NSObject {
    weak var engine: PDFReaderEngine?
    weak var host: (any ReaderHost)?
    let url: URL
    let book: Book
    var appearance: ReaderAppearance
    var schemeStyle: PDFReaderSchemeStyle
    let container = PDFReaderContainerView()
    var pdfView: PDFReaderPDFView { container.pdfView }

    var document: PDFDocument?
    var lockedDocument: PDFDocument?
    var password: String?
    var pageCount = 0
    var tocEntries: [TOCEntry] = []
    var tocDestinations: [Int: PDFDestination] = [:]
    var chapterStarts: [(page: Int, position: Int)] = []
    var originalBoxes: [Int: CGRect] = [:]
    var originalMediaBoxes: [Int: CGRect] = [:]
    var spreadWidth: CGFloat?
    var referencePageSize: CGSize?

    let searchWorker: PDFReaderDocumentWorker
    let renderWorker: PDFReaderDocumentWorker
    lazy var markup = PDFReaderMarkupController(controller: self)
    lazy var cropper = PDFReaderMarginCropper(controller: self)
    lazy var annotationLayer = PDFReaderAnnotationLayer(controller: self)

    var layout = PDFReaderLayout()
    var isConfigured = false
    var isResizing = false
    var resizeLocator: ReaderLocator?
    var resizeGeneration = 0
    var pendingLocator: ReaderLocator?
    var status = ReaderStatus()
    var lastStatusEmit: CFTimeInterval = 0
    var statusUpdateScheduled = false
    var trailingStatusTask: Task<Void, Never>?
    var suppressStatus = 0
    var lastAutoScale: CGFloat?
    weak var observedScrollView: UIScrollView?
    var scrollObservation: NSKeyValueObservation?
    var loadTask: Task<Void, Never>?
    let thumbnailCache = NSCache<NSString, UIImage>()
    var lastReportedPage = -1

    var tapRecognizer: UITapGestureRecognizer?
    var pencilRecognizer: UIPanGestureRecognizer?
    var hoverRecognizer: UIHoverGestureRecognizer?
    var pencilProbe: PDFReaderPencilProbe?
    let pencilTracker = PDFReaderPencilTracker()
    let touchTypePolicy = PDFReaderTouchTypePolicy()
    var touchPolicyRefreshScheduled = false
    var swipeRecognizers: [UISwipeGestureRecognizer] = []
    var feedback: UICanvasFeedbackGenerator?
    let linkedDoubleTaps = NSHashTable<UIGestureRecognizer>.weakObjects()
    let zoomDoubleTaps = NSHashTable<UIGestureRecognizer>.weakObjects()
    var tapHadSelection = false
    var tapTouchType: UITouch.TouchType = .direct
    var pencilStroke: PDFReaderPencilStroke?
    var hoverWord: NSRange?
    var hoverPageIndex = -1

    var searchSelections: [PDFSelection] = []
    var currentSearchSelection: PDFSelection?
    var lastAnnotationSelection: (id: UUID, time: CFTimeInterval)?
    var isClosed = false
    var isSceneActive = true
    var speechSelection: PDFSelection?
    var pencilPreview: PDFSelection?
    var hoverPreview: PDFSelection?
    var searchResults: [ReaderSearchResult] = []
    var searchMatchesByPage: [Int: [(id: Int, range: NSRange)]] = [:]
    var searchTask: Task<[PDFReaderRawMatch], Never>?
    var flashTask: Task<Void, Never>?
    var pageNumbering: PDFReaderPageNumbering = .none
    var pageNumberingTask: Task<Void, Never>?
    var imageRegionCache: [Int: [CGRect]] = [:]
    var imageRegionRequests: Set<Int> = []

    init(url: URL, book: Book, appearance: ReaderAppearance) {
        self.url = url
        self.book = book
        self.appearance = appearance
        self.schemeStyle = PDFReaderSchemeStyle(scheme: appearance.fixed.colorScheme, invertImages: appearance.fixed.invertImagesInNight)
        self.searchWorker = PDFReaderDocumentWorker(url: url)
        self.renderWorker = PDFReaderDocumentWorker(url: url)
        super.init()
        thumbnailCache.countLimit = 240
        thumbnailCache.totalCostLimit = 48 * 1024 * 1024
        configureBaseView()
    }

    private func configureBaseView() {
        container.sizeWillChange = { [weak self] size in self?.containerWillResize(to: size) }
        container.sizeDidChange = { [weak self] size in
            self?.containerDidResize(to: size)
            self?.updateImageRegionOverlay()
        }
        pdfView.delegate = self
        pdfView.displayBox = .cropBox
        pdfView.interpolationQuality = .high
        pdfView.isFindInteractionEnabled = false
        pdfView.displaysPageBreaks = true
        pdfView.autoScales = true
        pdfView.selectionMenuProvider = { [weak self] in self?.selectionMenuGroups() }
        pdfView.pageOverlayViewProvider = markup
        installGestures()
        applySchemeToViews()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pdfPageChanged(_:)), name: .PDFViewPageChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pdfVisiblePagesChanged(_:)), name: .PDFViewVisiblePagesChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pdfScaleChanged(_:)), name: .PDFViewScaleChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pdfSelectionChanged(_:)), name: .PDFViewSelectionChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pdfAnnotationHit(_:)), name: .PDFViewAnnotationHit, object: pdfView)
        center.addObserver(self, selector: #selector(applicationWillResignActive(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(applicationWillResignActive(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    func load() {
        engine?.setPhase(.loading)
        let url = self.url
        loadTask = Task { [weak self] in
            let result = await PDFReaderLoader.open(url: url)
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            self.handleLoad(result)
        }
    }

    private func handleLoad(_ result: PDFReaderLoadResult) {
        switch result {
        case .failed(let message):
            engine?.setPhase(.failed(message))
        case .locked(let box):
            lockedDocument = box.value
            engine?.setPhase(.locked)
            engine?.presentPasswordPrompt(rejected: false)
        case .opened(let documentBox, let outlineBox):
            attach(documentBox.value, outline: outlineBox.value)
        }
    }

    func unlock(with password: String) {
        guard !isClosed, let locked = lockedDocument else { return }
        guard !password.isEmpty, locked.unlock(withPassword: password) else {
            engine?.presentPasswordPrompt(rejected: true)
            return
        }
        self.password = password
        lockedDocument = nil
        engine?.setPhase(.loading)
        let box = PDFReaderBox(value: locked)
        loadTask = Task { [weak self] in
            let outline = await PDFReaderLoader.prepare(box)
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            self.attach(box.value, outline: outline.value)
        }
    }

    private func attach(_ document: PDFDocument, outline: PDFReaderOutline) {
        self.document = document
        pageCount = document.pageCount
        guard pageCount > 0 else {
            engine?.setPhase(.failed(String(localized: "This PDF has no pages.")))
            return
        }
        searchWorker.setPassword(password)
        renderWorker.setPassword(password)
        tocEntries = outline.entries
        tocDestinations = outline.destinations
        chapterStarts = tocEntries.enumerated()
            .map { (page: $0.element.index, position: $0.offset) }
            .sorted { $0.page == $1.page ? $0.position < $1.position : $0.page < $1.page }
        engine?.setTOC(tocEntries)
        status.pageCount = pageCount
        pdfView.document = document
        annotationLayer.reload(host?.annotations ?? book.annotations)
        markup.documentDidAttach()
        if pendingLocator == nil { pendingLocator = book.position }
        engine?.setPhase(.ready)
        detectPageNumbering()
        applySchemeToViews()
        container.setNeedsLayout()
        if container.bounds.width > 1 && container.bounds.height > 1 {
            completeInitialLayout()
        }
    }

    private func detectPageNumbering() {
        pageNumberingTask?.cancel()
        let worker = PDFReaderDocumentWorker(url: url)
        worker.setPassword(password)
        pageNumberingTask = Task { [weak self] in
            let numbering = await worker.pageNumbering()
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            self.pageNumbering = numbering
            self.engine?.setPageNumbering(numbering)
            self.emitStatus()
        }
    }

    func completeInitialLayout() {
        guard document != nil, !isConfigured, container.bounds.width > 1, container.bounds.height > 1 else { return }
        suppressStatus += 1
        configureDisplay()
        applyZoom()
        isConfigured = true
        let target = pendingLocator ?? makeLocator(index: 0, offset: 0)
        pendingLocator = nil
        navigate(to: target, animated: false)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if !(self.observedScrollView?.isTracking ?? false) {
                self.navigate(to: target, animated: false)
            }
            self.suppressStatus -= 1
            self.emitStatus()
            self.annotationLayer.refreshColors()
            self.applyTouchPolicies()
            if !self.appearance.fixed.showPageMargins { self.cropper.activate() }
        }
    }

    private func containerWillResize(to size: CGSize) {
        guard isConfigured else { return }
        if !isResizing {
            resizeLocator = status.locator
            isResizing = true
        }
    }

    private func containerDidResize(to size: CGSize) {
        guard document != nil, size.width > 1, size.height > 1 else { return }
        guard isConfigured else {
            completeInitialLayout()
            return
        }
        resizeGeneration += 1
        let generation = resizeGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.resizeGeneration else { return }
            let locator = self.resizeLocator ?? self.status.locator
            self.resizeLocator = nil
            self.configureDisplay()
            self.applyZoom()
            self.navigate(to: locator, animated: false)
            self.markup.invalidateOverlayLayout()
            self.isResizing = false
            self.emitStatus()
        }
    }

    func configureDisplay() {
        guard document != nil else { return }
        let fixed = appearance.fixed
        let size = container.bounds.size
        let wide = size.width > size.height * 1.08 && size.width >= 700
        let twoUp = fixed.twoPagesInLandscape && !fixed.singleColumnMode && wide && pageCount > 1
        let horizontal = fixed.paging == .horizontal
        let usePageController = horizontal && !twoUp
        if pdfView.isUsingPageViewController != usePageController {
            pdfView.usePageViewController(usePageController, withViewOptions: usePageController ? [UIPageViewController.OptionsKey.interPageSpacing: 18] : nil)
        }
        pdfView.displayDirection = usePageController ? .horizontal : .vertical
        let mode: PDFDisplayMode = horizontal ? (twoUp ? .twoUp : .singlePage) : (twoUp ? .twoUpContinuous : .singlePageContinuous)
        if pdfView.displayMode != mode { pdfView.displayMode = mode }
        pdfView.displaysAsBook = twoUp && fixed.skipCover
        pdfView.displaysRTL = fixed.textDirection == .rightToLeft
        let vertical: CGFloat = horizontal ? 8 : 5
        let side: CGFloat = twoUp ? 0 : (horizontal ? 6 : 5)
        pdfView.pageBreakMargins = UIEdgeInsets(top: vertical, left: side, bottom: vertical, right: side)
        layout = PDFReaderLayout(horizontal: horizontal, twoUp: twoUp, pageController: usePageController)
        pdfView.pageShadowsEnabled = schemeStyle.showsPageShadows && !twoUp
        applyPageBoxes()
        pdfView.layoutDocumentView()
        for recognizer in swipeRecognizers { recognizer.isEnabled = horizontal && twoUp }
        bindScrollView()
        refreshGestureDependencies()
        applyTouchPolicies()
        updateImageRegionOverlay()
    }

    func applyZoom() {
        guard let document, let page = pdfView.currentPage ?? document.page(at: 0) else { return }
        pdfView.layoutIfNeeded()
        let insets = layout.pageController ? pdfView.safeAreaInsets : (observedScrollView?.adjustedContentInset ?? pdfView.safeAreaInsets)
        let availableWidth = max(60, pdfView.bounds.width - insets.left - insets.right)
        let availableHeight = max(60, pdfView.bounds.height - insets.top - insets.bottom)
        let box = page.bounds(for: pdfView.displayBox)
        let rotated = page.rotation % 180 != 0
        let pageWidth = referencePageSize?.width ?? (rotated ? box.height : box.width)
        let pageHeight = referencePageSize?.height ?? (rotated ? box.width : box.height)
        guard pageWidth > 1, pageHeight > 1 else { return }
        let margins = pdfView.pageBreakMargins
        let columns: CGFloat = layout.twoUp ? 2 : 1
        let usableWidth = availableWidth - columns * (margins.left + margins.right)
        let widthScale = usableWidth / (columns * pageWidth)
        let pageScale = min(widthScale, (availableHeight - margins.top - margins.bottom) / pageHeight)
        let target = appearance.fixed.zoomMode == .fitWidth ? widthScale : pageScale
        guard target.isFinite, target > 0.01 else { return }
        lastAutoScale = target
        pdfView.autoScales = false
        pdfView.maxScaleFactor = max(target * 8, 5)
        pdfView.minScaleFactor = target
        if layout.pageController {
            for scrollView in PDFReaderViewTree.allScrollViews(in: pdfView) { applyPageControllerZoomLimits(to: scrollView) }
        }
        pdfView.scaleFactor = target
        centerHorizontally()
    }

    func applyPageControllerZoomLimits(to scrollView: UIScrollView) {
        guard layout.pageController, let minimum = lastAutoScale, scrollView.maximumZoomScale > scrollView.minimumZoomScale else { return }
        let maximum = pdfView.maxScaleFactor
        if scrollView.maximumZoomScale != maximum { scrollView.maximumZoomScale = maximum }
        if scrollView.minimumZoomScale != minimum { scrollView.minimumZoomScale = minimum }
    }

    func centeredContentOffsetX(in scrollView: UIScrollView) -> CGFloat? {
        guard !layout.pageController else { return nil }
        let inset = scrollView.adjustedContentInset
        let minX = -inset.left
        let maxX = scrollView.contentSize.width + inset.right - scrollView.bounds.width
        guard maxX > minX + 0.5 else { return nil }
        return (minX + maxX) / 2
    }

    func restorePagedAutoScale() {
        guard layout.isPaged, isConfigured, let target = lastAutoScale else { return }
        let scale = pdfView.scaleFactor
        let tolerance = max(0.005, target * 0.01)
        let fellBelowMinimum = scale < target - max(0.0001, target * 0.0001)
        let resetToFit = !layout.pageController && abs(scale - target) > tolerance && abs(scale - pdfView.scaleFactorForSizeToFit) < tolerance
        let restore = fellBelowMinimum || resetToFit
        if restore { pdfView.scaleFactor = target }
        if pdfView.minScaleFactor != target { pdfView.minScaleFactor = target }
        guard restore, !layout.pageController else { return }
        pdfView.layoutIfNeeded()
        guard let scrollView = observedScrollView else { return }
        let inset = scrollView.adjustedContentInset
        let maxY = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        let y = appearance.fixed.zoomMode == .fitWidth ? -inset.top : (maxY - inset.top) / 2
        let x = centeredContentOffsetX(in: scrollView) ?? scrollView.contentOffset.x
        scrollView.setContentOffset(CGPoint(x: x, y: y), animated: false)
    }

    func centerHorizontally() {
        guard let scrollView = observedScrollView else { return }
        pdfView.layoutIfNeeded()
        guard let x = centeredContentOffsetX(in: scrollView), abs(scrollView.contentOffset.x - x) > 0.5 else { return }
        scrollView.setContentOffset(CGPoint(x: x, y: scrollView.contentOffset.y), animated: false)
    }

    var isAtAutoScale: Bool {
        guard let lastAutoScale else { return true }
        return abs(pdfView.scaleFactor - lastAutoScale) < max(0.005, lastAutoScale * 0.01)
    }

    func bindScrollView() {
        let scrollView = PDFReaderViewTree.firstScrollView(in: pdfView)
        guard scrollView !== observedScrollView || scrollObservation == nil else { return }
        scrollObservation?.invalidate()
        observedScrollView = scrollView
        scrollObservation = scrollView?.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.setNeedsStatusUpdate()
                self.updateImageRegionOverlay()
            }
        }
    }

    func withPreservedLocation(_ body: () -> Void) {
        let locator = isConfigured ? currentLocator() : nil
        suppressStatus += 1
        body()
        if let locator { navigate(to: locator, animated: false) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let locator, !(self.observedScrollView?.isTracking ?? false) {
                self.navigate(to: locator, animated: false)
            }
            self.suppressStatus -= 1
            self.emitStatus()
        }
    }

    func apply(_ newAppearance: ReaderAppearance) {
        let old = appearance
        appearance = newAppearance
        let newStyle = PDFReaderSchemeStyle(scheme: newAppearance.fixed.colorScheme, invertImages: newAppearance.fixed.invertImagesInNight)
        if newStyle != schemeStyle {
            schemeStyle = newStyle
            applySchemeToViews()
            annotationLayer.refreshColors()
            recolorTransientSelections()
            updateImageRegionOverlay()
        }
        engine?.setColorScheme(newAppearance.fixed.colorScheme)
        if old.pencil != newAppearance.pencil {
            markup.pencilSettingsDidChange()
            applyTouchPolicies()
            if !newAppearance.pencil.pencilHighlightsText { clearPencilPreview() }
            if !newAppearance.pencil.hoverPreview || !newAppearance.pencil.pencilHighlightsText { clearHoverPreview() }
        }
        guard isConfigured else { return }
        let o = old.fixed
        let n = newAppearance.fixed
        let layoutChanged = o.paging != n.paging || o.twoPagesInLandscape != n.twoPagesInLandscape || o.skipCover != n.skipCover || o.textDirection != n.textDirection || o.singleColumnMode != n.singleColumnMode
        if layoutChanged {
            withPreservedLocation {
                configureDisplay()
                applyZoom()
            }
        } else if o.zoomMode != n.zoomMode {
            withPreservedLocation { applyZoom() }
        }
        if o.showPageMargins != n.showPageMargins {
            if n.showPageMargins { cropper.deactivate() } else { cropper.activate() }
        }
    }

    func applySchemeToViews() {
        container.schemeOverlay.apply(schemeStyle)
        pdfView.backgroundColor = schemeStyle.pageBackground
        pdfView.pageShadowsEnabled = schemeStyle.showsPageShadows && !layout.twoUp
        pdfView.tintColor = schemeStyle.selectionTint
        container.backgroundColor = UIColor(pdfReaderHex: schemeStyle.scheme.backgroundHex)
    }

    func originalBox(for page: PDFPage, index: Int) -> CGRect {
        originalBoxes[index] ?? page.bounds(for: .cropBox)
    }

    func makeLocator(index: Int, offset: Double, textOffset: Int? = nil) -> ReaderLocator {
        let count = max(1, pageCount)
        let clampedIndex = max(0, min(count - 1, index))
        let clampedOffset = max(0, min(0.9999, offset.isFinite ? offset : 0))
        let progression = min(1, max(0, (Double(clampedIndex) + clampedOffset) / Double(count)))
        return ReaderLocator(index: clampedIndex, offset: clampedOffset, textOffset: textOffset, progression: progression)
    }

    func pageIndex(of page: PDFPage) -> Int? {
        guard let document else { return nil }
        let index = document.index(for: page)
        return index == NSNotFound ? nil : index
    }

    func currentLocator() -> ReaderLocator {
        let probe = probeLocation()
        return makeLocator(index: probe.index, offset: probe.offset)
    }

    func probeLocation() -> (index: Int, offset: Double) {
        guard let document else { return (0, 0) }
        if layout.isPaged {
            let index = pdfView.currentPage.flatMap { pageIndex(of: $0) } ?? 0
            return (index, 0)
        }
        let top = observedScrollView?.adjustedContentInset.top ?? pdfView.safeAreaInsets.top
        let point = CGPoint(x: pdfView.bounds.midX, y: top + 1)
        guard let page = pdfView.page(for: point, nearest: true), let index = pageIndex(of: page) else {
            let index = pdfView.currentPage.flatMap { pageIndex(of: $0) } ?? 0
            return (index, 0)
        }
        let pagePoint = pdfView.convert(point, to: page)
        let box = originalBox(for: page, index: index)
        guard box.height > 0 else { return (index, 0) }
        var offset = Double((box.maxY - pagePoint.y) / box.height)
        if offset >= 1 && index + 1 < document.pageCount {
            return (index + 1, 0)
        }
        offset = max(0, min(0.9999, offset))
        return (index, offset)
    }

    func visiblePageIndex() -> Int? {
        if layout.isPaged || observedScrollView == nil {
            return pdfView.currentPage.flatMap { pageIndex(of: $0) }
        }
        let inset = observedScrollView?.adjustedContentInset ?? .zero
        let top = inset.top
        let bottom = pdfView.bounds.height - inset.bottom
        let point = CGPoint(x: pdfView.bounds.midX, y: top + max(1, bottom - top) / 2)
        guard let page = pdfView.page(for: point, nearest: true) else {
            return pdfView.currentPage.flatMap { pageIndex(of: $0) }
        }
        return pageIndex(of: page)
    }

    var isAtDocumentEnd: Bool {
        guard let document else { return false }
        if layout.isPaged {
            guard let last = document.page(at: document.pageCount - 1) else { return false }
            return pdfView.visiblePages.contains(last) || pdfView.currentPage == last
        }
        guard let scrollView = observedScrollView else { return false }
        let inset = scrollView.adjustedContentInset
        let maxOffset = scrollView.contentSize.height + inset.bottom - scrollView.bounds.height
        return scrollView.contentSize.height > 0 && scrollView.contentOffset.y >= maxOffset - 2
    }

    func chapterInfo(forPage page: Int) -> (position: Int, entry: TOCEntry, nextStart: Int)? {
        guard !chapterStarts.isEmpty else { return nil }
        var low = 0
        var high = chapterStarts.count - 1
        var found = -1
        while low <= high {
            let mid = (low + high) / 2
            if chapterStarts[mid].page <= page {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        guard found >= 0 else { return nil }
        let position = chapterStarts[found].position
        let entry = tocEntries[position]
        var nextStart = pageCount
        var i = found + 1
        while i < chapterStarts.count {
            if chapterStarts[i].page > entry.index {
                nextStart = chapterStarts[i].page
                break
            }
            i += 1
        }
        return (position, entry, nextStart)
    }

    func chapterTitle(forPage page: Int) -> String? {
        chapterInfo(forPage: page)?.entry.title
    }

    func computeStatus() -> ReaderStatus? {
        guard let document, pageCount > 0 else { return nil }
        let probe = probeLocation()
        let currentIndex = visiblePageIndex() ?? probe.index
        var next = ReaderStatus()
        next.pageCount = pageCount
        next.pageNumber = max(1, min(pageCount, currentIndex + 1))
        var locator = makeLocator(index: probe.index, offset: probe.offset)
        if isAtDocumentEnd {
            locator.progression = 1
            if layout.isPaged || probe.index >= pageCount - 2 {
                next.pageNumber = pageCount
            }
        }
        next.locator = locator
        if let chapter = chapterInfo(forPage: next.pageNumber - 1) {
            next.chapterIndex = chapter.position
            next.chapterTitle = chapter.entry.title
            next.chapterPage = next.pageNumber - chapter.entry.index
            next.chapterPageCount = max(1, chapter.nextStart - chapter.entry.index)
        } else {
            next.chapterIndex = 0
            next.chapterTitle = nil
            next.chapterPage = nil
            next.chapterPageCount = nil
        }
        next.isReady = isConfigured && document.pageCount > 0
        return next
    }

    func currentPageLabel(for pageNumber: Int) -> String? {
        guard let label = pageNumbering.label(forIndex: pageNumber - 1), label != String(pageNumber) else { return nil }
        return label
    }

    func setNeedsStatusUpdate() {
        guard !statusUpdateScheduled else { return }
        statusUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusUpdateScheduled = false
            self.emitStatus()
        }
    }

    func emitStatus() {
        guard isConfigured, !isResizing, suppressStatus == 0, let next = computeStatus() else { return }
        let label = currentPageLabel(for: next.pageNumber)
        guard next != status || label != engine?.currentPageLabel else { return }
        let pageChanged = next.pageNumber != status.pageNumber || next.locator.index != status.locator.index || next.isReady != status.isReady
        let now = CACurrentMediaTime()
        if pageChanged || now - lastStatusEmit >= 0.2 {
            trailingStatusTask?.cancel()
            trailingStatusTask = nil
            lastStatusEmit = now
            status = next
            engine?.update(status: next, pageLabel: label)
            host?.readerStatusDidChange(next)
            if next.pageNumber != lastReportedPage {
                lastReportedPage = next.pageNumber
                markup.currentPageDidChange()
            }
        } else if trailingStatusTask == nil {
            trailingStatusTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(220))
                guard let self, !Task.isCancelled else { return }
                self.trailingStatusTask = nil
                self.lastStatusEmit = 0
                self.emitStatus()
            }
        }
    }

    func navigate(to locator: ReaderLocator, animated: Bool) {
        guard let document, pageCount > 0 else {
            pendingLocator = locator
            return
        }
        guard isConfigured else {
            pendingLocator = locator
            return
        }
        let index = max(0, min(pageCount - 1, locator.index))
        guard let page = document.page(at: index) else { return }
        if layout.isPaged {
            if pdfView.currentPage != page { pdfView.go(to: page) }
            restorePagedAutoScale()
            setNeedsStatusUpdate()
            return
        }
        scroll(to: page, index: index, offset: locator.offset, animated: animated)
    }

    func scroll(to page: PDFPage, index: Int, offset: Double, animated: Bool, topMargin: CGFloat = 0) {
        let box = originalBox(for: page, index: index)
        let current = page.bounds(for: pdfView.displayBox)
        var y = box.maxY - CGFloat(max(0, min(1, offset))) * box.height
        y = min(max(y, current.minY), current.maxY)
        let target = CGPoint(x: current.minX, y: y)
        guard let scrollView = observedScrollView, scrollView.contentSize.height > 0 else {
            pdfView.go(to: PDFDestination(page: page, at: target))
            setNeedsStatusUpdate()
            return
        }
        pdfView.layoutIfNeeded()
        let viewPoint = pdfView.convert(target, from: page)
        let inScroll = scrollView.convert(viewPoint, from: pdfView)
        guard inScroll.y.isFinite else {
            pdfView.go(to: PDFDestination(page: page, at: target))
            return
        }
        let inset = scrollView.adjustedContentInset
        var newOffset = scrollView.contentOffset
        if isAtAutoScale, let x = centeredContentOffsetX(in: scrollView) { newOffset.x = x }
        newOffset.y = inScroll.y - inset.top - topMargin
        let maxY = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        newOffset.y = min(max(newOffset.y, -inset.top), maxY)
        scrollView.setContentOffset(newOffset, animated: animated && appearance.pageAnimation)
        setNeedsStatusUpdate()
    }

    func go(toProgression progression: Double) {
        guard pageCount > 0 else { return }
        let p = max(0, min(1, progression.isFinite ? progression : 0)) * Double(pageCount)
        let index = min(pageCount - 1, Int(p))
        navigate(to: makeLocator(index: index, offset: p - Double(index)), animated: false)
    }

    func go(toPage pageNumber: Int) {
        guard pageCount > 0 else { return }
        navigate(to: makeLocator(index: pageNumber - 1, offset: 0), animated: false)
    }

    func go(to entry: TOCEntry) {
        guard let document else { return }
        if let destination = tocDestinations[entry.id], let page = destination.page, let index = pageIndex(of: page) {
            var offset = 0.0
            let point = destination.point
            let box = originalBox(for: page, index: index)
            if point.y != kPDFDestinationUnspecifiedValue, point.y.isFinite, abs(point.y) < 1_000_000, box.height > 0 {
                offset = Double((box.maxY - point.y) / box.height)
            }
            navigate(to: makeLocator(index: index, offset: offset), animated: false)
        } else if entry.index >= 0, entry.index < document.pageCount {
            navigate(to: makeLocator(index: entry.index, offset: 0), animated: false)
        }
    }

    func nextPage(animated: Bool) {
        turnPage(forward: true, animated: animated)
    }

    func previousPage(animated: Bool) {
        turnPage(forward: false, animated: animated)
    }

    private func turnPage(forward: Bool, animated: Bool) {
        guard document != nil, isConfigured else { return }
        let animate = animated && appearance.pageAnimation
        if layout.isPaged {
            let can = forward ? pdfView.canGoToNextPage : pdfView.canGoToPreviousPage
            guard can else { return }
            if layout.twoUp && animate {
                let transition = CATransition()
                transition.type = .push
                let rtl = appearance.fixed.textDirection == .rightToLeft
                transition.subtype = (forward != rtl) ? .fromRight : .fromLeft
                transition.duration = 0.28
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                pdfView.layer.add(transition, forKey: "pdfReaderPageTurn")
            }
            if forward { pdfView.goToNextPage(nil) } else { pdfView.goToPreviousPage(nil) }
            restorePagedAutoScale()
            setNeedsStatusUpdate()
            return
        }
        guard let scrollView = observedScrollView else {
            if forward { pdfView.goToNextPage(nil) } else { pdfView.goToPreviousPage(nil) }
            return
        }
        let inset = scrollView.adjustedContentInset
        let visible = scrollView.bounds.height - inset.top - inset.bottom
        let step = max(40, visible - min(56, visible * 0.06))
        var offset = scrollView.contentOffset
        let maxY = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        offset.y = min(max(offset.y + (forward ? step : -step), -inset.top), maxY)
        guard abs(offset.y - scrollView.contentOffset.y) > 0.5 else { return }
        scrollView.setContentOffset(offset, animated: animate)
        setNeedsStatusUpdate()
    }

    func ensureVisible(_ selection: PDFSelection, on page: PDFPage, animated: Bool) {
        guard let index = pageIndex(of: page) else { return }
        if layout.isPaged {
            if !pdfView.visiblePages.contains(page) { pdfView.go(to: page) }
            return
        }
        let rect = selection.bounds(for: page)
        guard !rect.isNull, let scrollView = observedScrollView else {
            pdfView.go(to: selection)
            return
        }
        let viewRect = pdfView.convert(rect, from: page)
        let inset = scrollView.adjustedContentInset
        let visible = pdfView.bounds.inset(by: UIEdgeInsets(top: inset.top + 12, left: 0, bottom: inset.bottom + 12, right: 0))
        if visible.contains(CGPoint(x: visible.midX, y: viewRect.minY)) && visible.contains(CGPoint(x: visible.midX, y: viewRect.maxY)) { return }
        let box = originalBox(for: page, index: index)
        guard box.height > 0 else { return }
        let offset = Double((box.maxY - rect.maxY) / box.height)
        scroll(to: page, index: index, offset: offset, animated: animated, topMargin: max(24, visible.height * 0.2))
    }

    func prepareForClose() {
        guard !isClosed else { return }
        isClosed = true
        loadTask?.cancel()
        searchTask?.cancel()
        pageNumberingTask?.cancel()
        _ = searchWorker.nextSearchToken()
        flashTask?.cancel()
        trailingStatusTask?.cancel()
        pencilProbe?.isEnabled = false
        pencilTracker.reset()
        markup.prepareForClose()
        applyTouchPolicies()
        cropper.prepareForClose()
        clearPencilPreview()
        clearHoverPreview()
        if hasTextSelection { pdfView.clearSelection() }
        thumbnailCache.removeAllObjects()
        imageRegionCache.removeAll()
        searchWorker.releaseDocument()
        renderWorker.releaseDocument()
        NotificationCenter.default.removeObserver(self)
        scrollObservation?.invalidate()
        scrollObservation = nil
        pdfView.delegate = nil
        pdfView.pageOverlayViewProvider = nil
        pdfView.document = nil
        document = nil
        lockedDocument = nil
        host = nil
    }

    func setSceneActive(_ active: Bool) {
        guard !isClosed, active != isSceneActive else { return }
        isSceneActive = active
        if active {
            cropper.resume()
            container.setNeedsLayout()
            bindScrollView()
            setNeedsStatusUpdate()
            updateImageRegionOverlay()
        } else {
            cropper.suspend()
            markup.flushDrawings()
            cropper.persistIfNeeded()
        }
    }

    func reportAnnotationSelection(_ id: UUID) {
        let now = CACurrentMediaTime()
        if let last = lastAnnotationSelection, last.id == id, now - last.time < 0.5 { return }
        lastAnnotationSelection = (id, now)
        host?.readerDidSelectAnnotation(id, sourceRect: annotationLayer.sourceRect(for: id))
    }

    @objc private func pdfPageChanged(_ note: Notification) {
        setNeedsStatusUpdate()
        updateImageRegionOverlay()
        if layout.pageController { refreshGestureDependencies() }
        scheduleTouchPolicyRefresh()
        if layout.isPaged, isConfigured {
            restorePagedAutoScale()
            DispatchQueue.main.async { [weak self] in self?.restorePagedAutoScale() }
        }
    }

    @objc private func pdfVisiblePagesChanged(_ note: Notification) {
        setNeedsStatusUpdate()
        updateImageRegionOverlay()
        scheduleTouchPolicyRefresh()
    }

    @objc private func pdfScaleChanged(_ note: Notification) {
        markup.scaleDidChange()
        updateImageRegionOverlay()
        setNeedsStatusUpdate()
    }

    @objc private func pdfSelectionChanged(_ note: Notification) {
        if pdfView.currentSelection != nil { clearHoverPreview() }
    }

    @objc private func pdfAnnotationHit(_ note: Notification) {
        guard isConfigured, !markup.capturesReadingGestures, let annotation = note.userInfo?["PDFAnnotationHit"] as? PDFAnnotation, let id = annotationLayer.annotationID(for: annotation) else { return }
        reportAnnotationSelection(id)
    }

    @objc private func applicationWillResignActive(_ note: Notification) {
        guard document != nil, !isClosed else { return }
        markup.flushDrawings()
        cropper.persistIfNeeded()
    }

    func trimMemory() {
        thumbnailCache.removeAllObjects()
        trimImageRegionCache()
        searchWorker.releaseDocument()
        renderWorker.releaseDocument()
        markup.trimMemory()
    }
}

extension PDFReaderController: PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
        host?.readerDidRequestOpenURL(url)
    }

    func pdfViewParentViewController() -> UIViewController {
        PDFReaderViewTree.owningViewController(of: container) ?? UIViewController()
    }
}

enum PDFReaderViewTree {
    static func firstScrollView(in root: UIView) -> UIScrollView? {
        var queue: [UIView] = [root]
        var index = 0
        while index < queue.count {
            let view = queue[index]
            index += 1
            if view !== root, let scroll = view as? UIScrollView, !(scroll is PKCanvasView) { return scroll }
            if view is PKCanvasView || view is PDFReaderPageOverlayView { continue }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    static func allScrollViews(in root: UIView) -> [UIScrollView] {
        var result: [UIScrollView] = []
        var queue: [UIView] = [root]
        var index = 0
        while index < queue.count {
            let view = queue[index]
            index += 1
            if view is PKCanvasView || view is PDFReaderPageOverlayView { continue }
            if view !== root, let scroll = view as? UIScrollView { result.append(scroll) }
            queue.append(contentsOf: view.subviews)
        }
        return result
    }

    static func gestureRecognizers(in root: UIView) -> [UIGestureRecognizer] {
        var result: [UIGestureRecognizer] = []
        var queue: [UIView] = [root]
        var index = 0
        while index < queue.count {
            let view = queue[index]
            index += 1
            if view is PKCanvasView || view is PDFReaderPageOverlayView { continue }
            result.append(contentsOf: view.gestureRecognizers ?? [])
            queue.append(contentsOf: view.subviews)
        }
        return result
    }

    static func isInsideCanvas(_ view: UIView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is PKCanvasView { return true }
            if candidate is PDFView { return false }
            current = candidate.superview
        }
        return false
    }

    static func owningViewController(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
