import UIKit
import PDFKit
import PencilKit

nonisolated struct PDFReaderFlattenedDrawing: Sendable {
    var pageIndex: Int
    var rect: CGRect
    var pngData: Data
}

nonisolated enum PDFReaderDrawingIO {
    static let queue = DispatchQueue(label: "com.renothingg.rbook.pdf.drawings", qos: .utility)

    static func url(bookID: UUID, page: Int) -> URL {
        FileLocations.pageDrawingURL(bookID: bookID, pageIndex: page)
    }

    static func write(_ data: Data?, bookID: UUID, page: Int) {
        let target = url(bookID: bookID, page: page)
        if let data {
            try? data.write(to: target, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: target)
        }
    }

    static func listPagesSynchronously(bookID: UUID) -> Set<Int> {
        let directory = FileLocations.drawingsDirectory(for: bookID)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var pages = Set<Int>()
        for name in names where name.hasPrefix("page-") && name.hasSuffix(".drawing") {
            let number = name.dropFirst(5).dropLast(8)
            if let value = Int(number), value >= 0 { pages.insert(value) }
        }
        return pages
    }

    @concurrent static func listPages(bookID: UUID) async -> Set<Int> {
        queue.sync { listPagesSynchronously(bookID: bookID) }
    }

    static func readSynchronously(bookID: UUID, page: Int) -> Data? {
        queue.sync { try? Data(contentsOf: url(bookID: bookID, page: page)) }
    }

    @concurrent static func read(bookID: UUID, page: Int) async -> Data? {
        readSynchronously(bookID: bookID, page: page)
    }
}

final class PDFReaderDrawingStore {
    let bookID: UUID
    private(set) var pagesWithDrawings: Set<Int> = []
    private var cache: [Int: PKDrawing] = [:]
    private var unloaded: Set<Int> = []
    private var dirty: Set<Int> = []
    private var saveTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private(set) var indexLoaded = false

    init(bookID: UUID) {
        self.bookID = bookID
    }

    func loadIndex() async {
        if indexLoaded { return }
        if let indexTask {
            await indexTask.value
            return
        }
        let bookID = self.bookID
        let task = Task { [weak self] in
            let pages = await PDFReaderDrawingIO.listPages(bookID: bookID)
            guard let self, !self.indexLoaded else { return }
            self.applyIndex(pages)
        }
        indexTask = task
        await task.value
    }

    private func applyIndex(_ pages: Set<Int>) {
        pagesWithDrawings.formUnion(pages)
        unloaded.formUnion(pages)
        indexLoaded = true
    }

    func hasDrawing(_ index: Int) -> Bool {
        if !unloaded.contains(index), let drawing = cache[index] { return !drawing.strokes.isEmpty }
        return pagesWithDrawings.contains(index)
    }

    func cachedDrawing(_ index: Int) -> PKDrawing? {
        unloaded.contains(index) ? nil : cache[index]
    }

    func drawing(for index: Int) async -> PKDrawing? {
        guard unloaded.contains(index) else { return cache[index] }
        let data = await PDFReaderDrawingIO.read(bookID: bookID, page: index)
        guard unloaded.contains(index) else { return cache[index] }
        merge(diskData: data, into: index)
        return cache[index]
    }

    private func merge(diskData data: Data?, into index: Int) {
        unloaded.remove(index)
        let disk = data.flatMap { try? PKDrawing(data: $0) }
        if let pending = cache[index] {
            guard let disk, !disk.strokes.isEmpty else { return }
            cache[index] = disk.appending(pending)
            dirty.insert(index)
            pagesWithDrawings.insert(index)
        } else if let disk {
            cache[index] = disk
        } else {
            pagesWithDrawings.remove(index)
        }
    }

    func update(_ drawing: PKDrawing, for index: Int) {
        cache[index] = drawing
        dirty.insert(index)
        if drawing.strokes.isEmpty && !unloaded.contains(index) {
            pagesWithDrawings.remove(index)
        } else {
            pagesWithDrawings.insert(index)
        }
        scheduleSave()
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.saveDirty()
        }
    }

    func saveDirty() {
        saveTask?.cancel()
        saveTask = nil
        guard !dirty.isEmpty else { return }
        if !indexLoaded || !dirty.isDisjoint(with: unloaded) {
            saveTask = BackgroundPersistence.run { [self] in
                await loadIndex()
                for index in dirty.intersection(unloaded).sorted() {
                    _ = await drawing(for: index)
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled else { return }
                saveTask = nil
                saveDirty()
            }
            return
        }
        let bookID = self.bookID
        var jobs: [(Int, PKDrawing?)] = []
        for index in dirty.sorted() {
            guard let drawing = cache[index] else { continue }
            if drawing.strokes.isEmpty {
                pagesWithDrawings.remove(index)
                jobs.append((index, nil))
            } else {
                pagesWithDrawings.insert(index)
                jobs.append((index, drawing))
            }
        }
        dirty.removeAll()
        let snapshot = jobs
        let work: @Sendable () -> Void = {
            for (page, drawing) in snapshot {
                PDFReaderDrawingIO.write(drawing?.dataRepresentation(), bookID: bookID, page: page)
            }
        }
        BackgroundPersistence.perform(on: PDFReaderDrawingIO.queue, work)
    }

    func evict(keeping visible: Set<Int>) {
        for key in Array(cache.keys) where !visible.contains(key) && !dirty.contains(key) {
            cache.removeValue(forKey: key)
            if pagesWithDrawings.contains(key) { unloaded.insert(key) }
        }
    }
}

final class PDFReaderPageOverlayView: UIView {
    let pageIndex: Int
    weak var page: PDFPage?
    weak var hostPDFView: PDFView?
    var originalBox: CGRect {
        didSet { if originalBox != oldValue { setNeedsLayout() } }
    }
    let contentHost = UIView()
    private(set) var canvas: PDFReaderCanvasView?
    private var scrollObservations: [NSKeyValueObservation] = []
    var windowDidChange: ((PDFReaderPageOverlayView) -> Void)?
    var spreadFrame: CGRect? {
        didSet {
            guard spreadFrame != oldValue else { return }
            clipsToBounds = spreadFrame == nil
            updateGeometry()
        }
    }

    init(pageIndex: Int, page: PDFPage, pdfView: PDFView, originalBox: CGRect) {
        self.pageIndex = pageIndex
        self.page = page
        self.hostPDFView = pdfView
        self.originalBox = originalBox
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        contentHost.backgroundColor = .clear
        contentHost.isOpaque = false
        contentHost.layer.anchorPoint = .zero
        addSubview(contentHost)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        if view === self || view === contentHost { return nil }
        return view
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateGeometry()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        scrollObservations.removeAll()
        if window != nil { setNeedsLayout() }
        windowDidChange?(self)
    }

    private func updateGeometry() {
        let size = CGSize(width: max(1, originalBox.width), height: max(1, originalBox.height))
        let contentBounds = CGRect(origin: .zero, size: size)
        if contentHost.bounds != contentBounds { contentHost.bounds = contentBounds }
        let transform = resolveTransform()
        if contentHost.transform != transform { contentHost.transform = transform }
        layoutCanvas()
    }

    private func resolveTransform() -> CGAffineTransform {
        let o = originalBox
        guard o.width > 0, o.height > 0, bounds.width > 0, bounds.height > 0 else { return fallbackTransform() }
        guard let page, let pdfView = hostPDFView, window != nil, isDescendant(of: pdfView) else { return fallbackTransform() }
        let v0 = convert(pdfView.convert(CGPoint(x: o.minX, y: o.maxY), from: page), from: pdfView)
        let v1 = convert(pdfView.convert(CGPoint(x: o.maxX, y: o.maxY), from: page), from: pdfView)
        let v2 = convert(pdfView.convert(CGPoint(x: o.minX, y: o.minY), from: page), from: pdfView)
        let t = CGAffineTransform(a: (v1.x - v0.x) / o.width, b: (v1.y - v0.y) / o.width, c: (v2.x - v0.x) / o.height, d: (v2.y - v0.y) / o.height, tx: v0.x, ty: v0.y)
        let values = [t.a, t.b, t.c, t.d, t.tx, t.ty]
        guard values.allSatisfy({ $0.isFinite }), abs(t.a * t.d - t.b * t.c) > 1e-6 else { return fallbackTransform() }
        let current = page.bounds(for: .cropBox)
        let center = CGPoint(x: current.midX - o.minX, y: o.maxY - current.midY).applying(t)
        let tolerance = bounds.insetBy(dx: -bounds.width * 0.2, dy: -bounds.height * 0.2)
        guard tolerance.contains(center) else { return fallbackTransform() }
        return t
    }

    private func fallbackTransform() -> CGAffineTransform {
        guard let page else { return .identity }
        let current = page.bounds(for: .cropBox)
        let o = originalBox
        guard current.width > 0, current.height > 0 else { return .identity }
        let sx = bounds.width > 0 ? bounds.width / current.width : 1
        let sy = bounds.height > 0 ? bounds.height / current.height : 1
        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: (o.minX - current.minX) * sx, ty: (current.maxY - o.maxY) * sy)
    }

    func installCanvas(router: any PDFReaderCanvasRouting) -> PDFReaderCanvasView {
        if let canvas { return canvas }
        let view = PDFReaderCanvasView(frame: .zero)
        view.router = router
        view.backgroundColor = .clear
        view.isOpaque = false
        view.overrideUserInterfaceStyle = .light
        view.isScrollEnabled = false
        view.bounces = false
        view.pinchGestureRecognizer?.isEnabled = false
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.accessibilityLabel = String(localized: "Handwriting on page \(pageIndex + 1)")
        contentHost.addSubview(view)
        canvas = view
        layoutCanvas()
        return view
    }

    func removeCanvas() {
        scrollObservations.removeAll()
        canvas?.delegate = nil
        canvas?.router = nil
        canvas?.removeFromSuperview()
        canvas = nil
    }

    func setInteractive(_ interactive: Bool) {
        isUserInteractionEnabled = interactive
        canvas?.isUserInteractionEnabled = interactive
    }

    private func layoutCanvas() {
        guard let canvas, let pdfView = hostPDFView, window != nil, isDescendant(of: pdfView) else { return }
        let frame = spreadFrame ?? contentHost.bounds
        let origin = contentHost.convert(CGPoint.zero, to: pdfView)
        let end = contentHost.convert(CGPoint(x: 100, y: 0), to: pdfView)
        let zoom = hypot(end.x - origin.x, end.y - origin.y) / 100
        guard zoom.isFinite, zoom > 0 else { return }
        let visible = canvasViewport(for: frame, in: pdfView)
        canvas.isHidden = visible.isNull || visible.isEmpty
        guard !canvas.isHidden else { return }
        let transform = CGAffineTransform(scaleX: 1 / zoom, y: 1 / zoom)
        if canvas.transform != transform { canvas.transform = transform }
        let center = CGPoint(x: visible.midX, y: visible.midY)
        if canvas.center != center { canvas.center = center }
        let viewport = CGSize(width: visible.width * zoom, height: visible.height * zoom)
        if canvas.bounds.size != viewport { canvas.bounds.size = viewport }
        if abs(canvas.zoomScale - zoom) > 0.0001 {
            if canvas.minimumZoomScale > zoom { canvas.minimumZoomScale = zoom }
            if canvas.maximumZoomScale < zoom { canvas.maximumZoomScale = zoom }
            canvas.setZoomScale(zoom, animated: false)
        }
        let contentSize = CGSize(width: frame.width * zoom, height: frame.height * zoom)
        if canvas.contentSize != contentSize { canvas.contentSize = contentSize }
        let offset = CGPoint(x: (visible.minX - frame.minX) * zoom, y: (visible.minY - frame.minY) * zoom)
        if canvas.contentOffset != offset { canvas.setContentOffset(offset, animated: false) }
    }

    private func canvasViewport(for frame: CGRect, in pdfView: PDFView) -> CGRect {
        let screen = contentHost.convert(pdfView.bounds, from: pdfView)
        guard screen.width > 0, screen.height > 0,
              frame.width > screen.width * 2 || frame.height > screen.height * 2 else {
            scrollObservations.removeAll()
            return frame
        }
        observeCanvasScroll(in: pdfView)
        let stepX = screen.width / 2
        let stepY = screen.height / 2
        let minX = (floor(screen.minX / stepX) - 1) * stepX
        let minY = (floor(screen.minY / stepY) - 1) * stepY
        let overscan = CGRect(x: minX, y: minY, width: screen.width * 2, height: screen.height * 2)
        return frame.intersection(overscan)
    }

    private func observeCanvasScroll(in pdfView: PDFView) {
        guard scrollObservations.isEmpty else { return }
        var ancestor = superview
        while let view = ancestor, view !== pdfView {
            if let scrollView = view as? UIScrollView {
                scrollObservations.append(scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.setNeedsLayout() }
                })
            }
            ancestor = view.superview
        }
    }
}

final class PDFReaderSpreadLink {
    let pages: [Int]
    let host: Int
    let frame: CGRect
    let parts: [InkSpreadPart]

    init(pages: [Int], host: Int, frame: CGRect, parts: [InkSpreadPart]) {
        self.pages = pages
        self.host = host
        self.frame = frame
        self.parts = parts
    }

    func matches(_ other: PDFReaderSpreadLink) -> Bool {
        pages == other.pages && host == other.host && InkSpreadComposer.isClose(frame, other.frame) && InkSpreadComposer.isClose(parts, other.parts)
    }
}

final class PDFReaderMarkupController: NSObject {
    unowned let controller: PDFReaderController
    let store: PDFReaderDrawingStore
    private(set) var isActive = false
    private(set) var isImmediate: Bool
    private(set) var isDrawing = false
    private var isClosed = false
    private var overlays: [Int: PDFReaderPageOverlayView] = [:]
    private weak var activeCanvas: PKCanvasView?
    private var isApplyingDrawing = false
    private var spreadZoomTask: Task<Void, Never>?
    private var focusYielded = false
    private var focusPending = false
    private var pickerCreated = false
    private var links: [Int: PDFReaderSpreadLink] = [:]
    private var spreadUpdateScheduled = false
    private var spreadUpdateDeferred = false

    lazy var toolPicker: PKToolPicker = makeToolPicker()

    init(controller: PDFReaderController) {
        self.controller = controller
        self.store = PDFReaderDrawingStore(bookID: controller.book.id)
        self.isImmediate = Self.drawsImmediately(controller.appearance.pencil)
        super.init()
        controller.pdfView.spreadCanvasProvider = { [weak self] in self?.spreadCanvases ?? [] }
        let center = NotificationCenter.default
        let pdfView = controller.pdfView
        center.addObserver(self, selector: #selector(pdfLayoutChanged(_:)), name: .PDFViewVisiblePagesChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pdfLayoutChanged(_:)), name: .PDFViewPageChanged, object: pdfView)
        center.addObserver(self, selector: #selector(pdfLayoutChanged(_:)), name: .PDFViewDisplayModeChanged, object: pdfView)
    }

    @objc private func pdfLayoutChanged(_ note: Notification) {
        scheduleSpreadUpdate()
    }

    static func drawsImmediately(_ settings: PencilSettings) -> Bool {
        settings.drawsImmediately && !settings.pencilHighlightsText
    }

    private func makeToolPicker() -> PKToolPicker {
        let picker = PKToolPicker()
        picker.stateAutosaveName = "com.renothingg.rbook.toolpicker"
        picker.colorUserInterfaceStyle = .light
        picker.showsDrawingPolicyControls = false
        pickerCreated = true
        return picker
    }

    var fingersDraw: Bool {
        isActive && !controller.appearance.pencil.pencilOnlyDrawing
    }

    var capturesReadingGestures: Bool {
        isActive && (!isImmediate || fingersDraw)
    }

    var reservesPencil: Bool {
        !isClosed && (isImmediate || isActive)
    }

    private var drawingPolicy: PKCanvasViewDrawingPolicy {
        fingersDraw ? .anyInput : .pencilOnly
    }

    private var canvases: [PDFReaderCanvasView] {
        overlays.values.compactMap(\.canvas)
    }

    func documentDidAttach() {
        let store = self.store
        Task { [weak self, weak controller] in
            await store.loadIndex()
            guard let self, controller != nil, !self.isClosed else { return }
            for overlay in self.overlays.values where self.store.hasDrawing(overlay.pageIndex) {
                if overlay.canvas == nil {
                    self.attachCanvas(to: overlay)
                } else {
                    self.loadDrawing(into: overlay)
                }
            }
            self.scheduleSpreadUpdate()
        }
    }

    @discardableResult
    func setActive(_ active: Bool, focusing preferred: PKCanvasView? = nil) -> Bool {
        guard !isClosed, active != isActive else { return false }
        isActive = active
        if active {
            for overlay in overlays.values { attachCanvas(to: overlay) }
        }
        refreshInteractionState()
        if active {
            showToolPicker(focus: preferred)
        } else {
            hideToolPicker()
            deactivateRuler()
            store.saveDirty()
            if !isImmediate { releaseIdleCanvases() }
        }
        scheduleSpreadUpdate()
        return true
    }

    private func refreshInteractionState() {
        let interactive = !isClosed && (isActive || isImmediate)
        let policy = drawingPolicy
        for overlay in overlays.values {
            overlay.setInteractive(interactive)
            if let canvas = overlay.canvas, canvas.drawingPolicy != policy {
                canvas.drawingPolicy = policy
            }
        }
        let markupMode = !isClosed && capturesReadingGestures
        if controller.pdfView.isInMarkupMode != markupMode {
            controller.pdfView.isInMarkupMode = markupMode
        }
    }

    private func deactivateRuler() {
        guard pickerCreated else { return }
        if toolPicker.isRulerActive { toolPicker.isRulerActive = false }
        for canvas in canvases where canvas.isRulerActive { canvas.isRulerActive = false }
    }

    private func attachCanvas(to overlay: PDFReaderPageOverlayView) {
        if overlay.canvas != nil { return }
        if let link = links[overlay.pageIndex], link.host != overlay.pageIndex { return }
        let canvas = overlay.installCanvas(router: self)
        canvas.delegate = self
        canvas.drawingPolicy = drawingPolicy
        canvas.isUserInteractionEnabled = !isClosed && (isActive || isImmediate)
        toolPicker.addObserver(canvas)
        if let tool = toolPicker.selectedToolItem.tool { canvas.tool = tool }
        canvas.isRulerActive = isActive && toolPicker.isRulerActive
        if isActive {
            toolPicker.setVisible(true, forFirstResponder: canvas)
            if activeCanvas == nil { focusCanvasForCurrentPage() }
        }
        loadDrawing(into: overlay)
    }

    private func detachCanvas(from overlay: PDFReaderPageOverlayView) {
        if let link = links[overlay.pageIndex], link.host == overlay.pageIndex {
            unlink(link, restoringHost: false)
        }
        guard let canvas = overlay.canvas else { return }
        if canvas === activeCanvas {
            let hadFocus = canvas.isFirstResponder
            let wasPending = focusPending
            activeCanvas = nil
            focusPending = false
            let refocus = isActive && !focusYielded && (hadFocus || wasPending || canvas.window == nil)
            if isActive && !refocus { focusYielded = true }
            if refocus, let replacement = replacementCanvas(excluding: canvas) {
                focus(replacement)
            }
        }
        if pickerCreated {
            toolPicker.setVisible(false, forFirstResponder: canvas)
            toolPicker.removeObserver(canvas)
        }
        overlay.removeCanvas()
    }

    private func releaseIdleCanvases() {
        for overlay in overlays.values where !store.hasDrawing(overlay.pageIndex) {
            if let link = links[overlay.pageIndex], link.pages.contains(where: store.hasDrawing) { continue }
            detachCanvas(from: overlay)
        }
    }

    private func loadDrawing(into overlay: PDFReaderPageOverlayView) {
        let index = overlay.pageIndex
        if let link = links[index] {
            if link.host == index { loadSpreadDrawing(link) }
            return
        }
        if let cached = store.cachedDrawing(index) {
            if let canvas = overlay.canvas { setDrawing(cached, on: canvas) }
            return
        }
        guard store.hasDrawing(index) else { return }
        let store = self.store
        Task { [weak self, weak overlay] in
            guard let drawing = await store.drawing(for: index) else { return }
            guard let self, !self.isClosed, let overlay, overlay.pageIndex == index, let canvas = overlay.canvas else { return }
            let current = canvas.drawing
            if current.strokes.count < drawing.strokes.count {
                self.setDrawing(drawing, on: canvas)
            } else if current.strokes.count > drawing.strokes.count {
                let merged = drawing.appending(current)
                self.setDrawing(merged, on: canvas)
                self.store.update(merged, for: index)
            } else if !current.strokes.isEmpty, current.dataRepresentation() != drawing.dataRepresentation() {
                self.setDrawing(drawing, on: canvas)
            }
        }
    }

    private func canvas(forPage index: Int) -> PDFReaderCanvasView? {
        if let link = links[index] { return overlays[link.host]?.canvas }
        return overlays[index]?.canvas
    }

    private func replacementCanvas(excluding excluded: PKCanvasView) -> PKCanvasView? {
        let index = controller.pdfView.currentPage.flatMap { controller.pageIndex(of: $0) }
        if let index, let canvas = canvas(forPage: index), canvas !== excluded, canvas.window != nil { return canvas }
        return canvases.first { $0 !== excluded && $0.window != nil }
    }

    fileprivate func overlayDidChangeWindow(_ overlay: PDFReaderPageOverlayView) {
        guard !isClosed, isActive, overlay.window != nil, let canvas = overlay.canvas, overlays[overlay.pageIndex] === overlay else { return }
        if focusPending, canvas === activeCanvas {
            focusPending = false
            if !isDrawing, !canvas.isFirstResponder { canvas.becomeFirstResponder() }
        } else if !focusYielded, !isDrawing, activeCanvas == nil || activeCanvas?.window == nil {
            focusCanvasForCurrentPage()
        }
        scheduleSpreadUpdate()
    }

    private func setDrawing(_ drawing: PKDrawing, on canvas: PKCanvasView) {
        isApplyingDrawing = true
        canvas.drawing = drawing
        isApplyingDrawing = false
    }

    func showToolPicker(focus preferred: PKCanvasView? = nil) {
        guard isActive else { return }
        for canvas in canvases { toolPicker.setVisible(true, forFirstResponder: canvas) }
        if let preferred, canvases.contains(where: { $0 === preferred }) {
            focus(preferred)
        } else {
            focusCanvasForCurrentPage(force: true)
        }
    }

    private func hideToolPicker() {
        focusYielded = false
        focusPending = false
        guard pickerCreated else {
            activeCanvas = nil
            return
        }
        for canvas in canvases { toolPicker.setVisible(false, forFirstResponder: canvas) }
        for canvas in canvases where canvas.isFirstResponder { canvas.resignFirstResponder() }
        if let canvas = activeCanvas, canvas.isFirstResponder { canvas.resignFirstResponder() }
        activeCanvas = nil
    }

    private func focus(_ canvas: PKCanvasView) {
        focusYielded = false
        activeCanvas = canvas
        guard canvas.window != nil else {
            focusPending = true
            return
        }
        focusPending = false
        if !canvas.isFirstResponder { canvas.becomeFirstResponder() }
    }

    func reclaimFocusAfterTap() {
        guard !isClosed, isActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isClosed, self.isActive, !self.isDrawing else { return }
            guard !self.controller.hasTextSelection, !self.canvases.contains(where: { $0.isFirstResponder }) else { return }
            self.focusCanvasForCurrentPage(force: true)
        }
    }

    private func focusCanvasForCurrentPage(force: Bool = false) {
        guard isActive, !isDrawing else { return }
        if !force {
            if let active = activeCanvas, active.window != nil, !focusPending, !active.isFirstResponder, !canvases.contains(where: { $0.isFirstResponder }) {
                focusYielded = true
            }
            if focusYielded { return }
        }
        let index = controller.pdfView.currentPage.flatMap { controller.pageIndex(of: $0) }
        let target = index.flatMap { canvas(forPage: $0) } ?? canvases.first(where: { $0.window != nil }) ?? canvases.first
        guard let target else { return }
        if target === activeCanvas && target.isFirstResponder && !force { return }
        focus(target)
    }

    func currentPageDidChange() {
        scheduleSpreadUpdate()
        guard isActive else { return }
        focusCanvasForCurrentPage()
    }

    func pencilSettingsDidChange() {
        guard !isClosed else { return }
        let wasImmediate = isImmediate
        isImmediate = Self.drawsImmediately(controller.appearance.pencil)
        if isImmediate != wasImmediate {
            if isImmediate {
                for overlay in overlays.values { attachCanvas(to: overlay) }
            } else if !isActive {
                hideToolPicker()
                releaseIdleCanvases()
            }
        }
        refreshInteractionState()
        scheduleSpreadUpdate()
    }

    func scaleDidChange() {
        for overlay in overlays.values { overlay.setNeedsLayout() }
        spreadZoomTask?.cancel()
        guard controller.layout.twoUp else { return }
        spreadZoomTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.updateSpreads()
        }
    }

    func invalidateOverlayLayout() {
        for overlay in overlays.values {
            if let page = overlay.page {
                overlay.originalBox = controller.originalBox(for: page, index: overlay.pageIndex)
            }
            overlay.setNeedsLayout()
        }
        scheduleSpreadUpdate()
        scaleDidChange()
    }

    func flushDrawings() {
        store.saveDirty()
    }

    func trimMemory() {
        store.evict(keeping: Set(overlays.keys))
    }

    func prepareForClose() {
        spreadZoomTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        controller.pdfView.spreadCanvasProvider = nil
        hideToolPicker()
        deactivateRuler()
        isActive = false
        isDrawing = false
        isClosed = true
        refreshInteractionState()
        store.saveDirty()
        guard pickerCreated else { return }
        for canvas in canvases { toolPicker.removeObserver(canvas) }
    }

    func flattenedDrawings() async -> [PDFReaderFlattenedDrawing] {
        await store.loadIndex()
        var output: [PDFReaderFlattenedDrawing] = []
        for index in store.pagesWithDrawings.sorted() {
            guard let drawing = await store.drawing(for: index), !drawing.strokes.isEmpty else { continue }
            let bounds = drawing.bounds.insetBy(dx: -2, dy: -2)
            guard bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite else { continue }
            let area = bounds.width * bounds.height
            let scale = max(1, min(3, sqrt(20_000_000 / max(1, area))))
            var data: Data?
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                data = drawing.image(from: bounds, scale: scale).pngData()
            }
            if let data {
                output.append(PDFReaderFlattenedDrawing(pageIndex: index, rect: bounds, pngData: data))
            }
            await Task.yield()
        }
        store.evict(keeping: Set(overlays.keys))
        return output
    }
}

extension PDFReaderMarkupController: PDFReaderCanvasRouting {
    func canvasShouldReceive(_ event: UIEvent?, at point: CGPoint, in canvas: PDFReaderCanvasView) -> Bool {
        guard !isClosed else { return false }
        guard isImmediate else { return isActive }
        if fingersDraw { return true }
        guard let event else { return false }
        let hasPencil = event.allTouches?.contains { $0.type == .pencil } ?? false
        switch event.type {
        case .touches:
            if hasPencil { return true }
            if isActive && (canvas.isRulerActive || canvas.tool is PKLassoTool) { return true }
            return controller.pencilTracker.isPencilLikely(at: canvas.convert(point, to: nil))
        case .hover:
            guard controller.appearance.pencil.hoverPreview else { return false }
            return hasPencil || controller.pencilTracker.isPencilHovering(near: canvas.convert(point, to: nil))
        default:
            return false
        }
    }
}

extension PDFReaderMarkupController: PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        guard let index = controller.pageIndex(of: page) else { return nil }
        let overlay = PDFReaderPageOverlayView(pageIndex: index, page: page, pdfView: view, originalBox: controller.originalBox(for: page, index: index))
        if let previous = overlays[index], previous !== overlay {
            detachCanvas(from: previous)
        }
        overlays[index] = overlay
        overlay.windowDidChange = { [weak self] view in self?.overlayDidChangeWindow(view) }
        overlay.setInteractive(!isClosed && (isActive || isImmediate))
        if !isClosed && (isActive || isImmediate || store.hasDrawing(index)) {
            attachCanvas(to: overlay)
        }
        scheduleSpreadUpdate()
        return overlay
    }

    func pdfView(_ pdfView: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
        guard let overlay = overlayView as? PDFReaderPageOverlayView else { return }
        overlay.setNeedsLayout()
        guard !isClosed else { return }
        controller.scheduleTouchPolicyRefresh()
        if isActive && activeCanvas == nil { focusCanvasForCurrentPage() }
        scheduleSpreadUpdate()
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        guard let overlay = overlayView as? PDFReaderPageOverlayView else { return }
        if let canvas = overlay.canvas, !isApplyingDrawing, store.cachedDrawing(overlay.pageIndex) != nil || !canvas.drawing.strokes.isEmpty {
            store.saveDirty()
        }
        if overlays[overlay.pageIndex] === overlay, let link = links[overlay.pageIndex] {
            unlink(link, restoringHost: link.host != overlay.pageIndex)
        }
        detachCanvas(from: overlay)
        if overlays[overlay.pageIndex] === overlay {
            overlays.removeValue(forKey: overlay.pageIndex)
        }
        store.evict(keeping: Set(overlays.keys))
        scheduleSpreadUpdate()
    }
}

extension PDFReaderMarkupController: PKCanvasViewDelegate {
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isApplyingDrawing else { return }
        if let link = spreadLink(for: canvasView) {
            let pieces = InkSpreadComposer.decompose(canvasView.drawing, parts: link.parts)
            for (page, piece) in pieces {
                if let cached = store.cachedDrawing(page) {
                    if cached == piece { continue }
                } else if piece.strokes.isEmpty {
                    continue
                }
                store.update(piece, for: page)
            }
            return
        }
        guard let index = overlays.first(where: { $0.value.canvas === canvasView })?.key else { return }
        store.update(canvasView.drawing, for: index)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard !isClosed else { return }
        isDrawing = true
        if isImmediate && !isActive {
            controller.setMarkupActive(true, focusing: canvasView)
        } else if isActive {
            controller.prepareForPencilStroke()
            if canvasView !== activeCanvas || !canvasView.isFirstResponder { focus(canvasView) }
        }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        isDrawing = false
        if spreadUpdateDeferred { scheduleSpreadUpdate() }
    }
}

extension PDFReaderMarkupController {
    var spreadCanvases: [UIView] {
        var result: [UIView] = []
        for (page, link) in links where page == link.host {
            if let canvas = overlays[page]?.canvas { result.append(canvas) }
        }
        return result
    }

    func scheduleSpreadUpdate() {
        guard !spreadUpdateScheduled, !isClosed else { return }
        spreadUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.spreadUpdateScheduled = false
            self.updateSpreads()
        }
    }

    private func spreadLink(for canvas: PKCanvasView) -> PDFReaderSpreadLink? {
        for (page, link) in links where page == link.host && overlays[page]?.canvas === canvas {
            return link
        }
        return nil
    }

    private func spreadPartner(of index: Int) -> Int? {
        guard controller.layout.twoUp else { return nil }
        let count = controller.pageCount
        let leading = (index + (controller.pdfView.displaysAsBook ? 1 : 0)) % 2 == 0
        let partner = leading ? index + 1 : index - 1
        return partner >= 0 && partner < count ? partner : nil
    }

    private func needsCanvas(_ index: Int) -> Bool {
        isActive || isImmediate || store.hasDrawing(index)
    }

    private func updateSpreads() {
        guard !isClosed else { return }
        if isDrawing {
            spreadUpdateDeferred = true
            return
        }
        spreadUpdateDeferred = false
        var wanted: [Int: PDFReaderSpreadLink] = [:]
        for (index, overlay) in overlays {
            guard let partner = spreadPartner(of: index), partner > index, let other = overlays[partner] else { continue }
            guard overlay.window != nil, other.window != nil, needsCanvas(index) || needsCanvas(partner) else { continue }
            if let link = makeLink(overlay, other) { wanted[index] = link }
        }
        let current = Dictionary(links.values.map { ($0.pages[0], $0) }, uniquingKeysWith: { first, _ in first })
        for (anchor, link) in current {
            if let next = wanted[anchor], next.matches(link) {
                wanted[anchor] = nil
            } else {
                unlink(link, restoringHost: true)
            }
        }
        for link in wanted.values.sorted(by: { $0.pages[0] < $1.pages[0] }) {
            install(link)
        }
    }

    private func makeLink(_ first: PDFReaderPageOverlayView, _ second: PDFReaderPageOverlayView) -> PDFReaderSpreadLink? {
        let firstOnTop = Self.isDrawn(first, above: second)
        let host = firstOnTop ? first : second
        let partner = firstOnTop ? second : first
        let pdfView = controller.pdfView
        guard let hostPage = host.page, let partnerPage = partner.page else { return nil }
        let H = host.originalBox
        let P = partner.originalBox
        guard H.width > 1, H.height > 1, P.width > 1, P.height > 1 else { return nil }
        func map(_ point: CGPoint) -> CGPoint {
            let pagePoint = CGPoint(x: P.minX + point.x, y: P.maxY - point.y)
            let viewPoint = pdfView.convert(pagePoint, from: partnerPage)
            let hostPoint = pdfView.convert(viewPoint, to: hostPage)
            return CGPoint(x: hostPoint.x - H.minX, y: H.maxY - hostPoint.y)
        }
        let p0 = map(.zero)
        let p1 = map(CGPoint(x: P.width, y: 0))
        let p2 = map(CGPoint(x: 0, y: P.height))
        let toHost = CGAffineTransform(a: (p1.x - p0.x) / P.width, b: (p1.y - p0.y) / P.width, c: (p2.x - p0.x) / P.height, d: (p2.y - p0.y) / P.height, tx: p0.x, ty: p0.y)
        let values = [toHost.a, toHost.b, toHost.c, toHost.d, toHost.tx, toHost.ty]
        guard values.allSatisfy({ $0.isFinite }), abs(toHost.a * toHost.d - toHost.b * toHost.c) > 1e-4 else { return nil }
        let hostRect = CGRect(origin: .zero, size: H.size)
        let partnerRect = CGRect(origin: .zero, size: P.size).applying(toHost)
        let frame = hostRect.union(partnerRect)
        guard frame.width <= (hostRect.width + partnerRect.width) * 1.25, frame.height <= max(hostRect.height, partnerRect.height) * 1.5 else { return nil }
        let shift = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
        let parts = InkSpreadComposer.parts(pages: [
            (host.pageIndex, hostRect.applying(shift), shift),
            (partner.pageIndex, partnerRect.applying(shift), toHost.concatenating(shift))
        ])
        return PDFReaderSpreadLink(pages: [first.pageIndex, second.pageIndex].sorted(), host: host.pageIndex, frame: frame, parts: parts)
    }

    private static func isDrawn(_ a: UIView, above b: UIView) -> Bool {
        var chain: [UIView] = []
        var node: UIView? = a
        while let view = node {
            chain.append(view)
            node = view.superview
        }
        var child: UIView = b
        var parent = b.superview
        while let container = parent {
            if let position = chain.firstIndex(of: container), position > 0 {
                let ia = container.subviews.firstIndex(of: chain[position - 1]) ?? 0
                let ib = container.subviews.firstIndex(of: child) ?? 0
                return ia > ib
            }
            child = container
            parent = container.superview
        }
        return a.pageIndexHint >= b.pageIndexHint
    }

    private func install(_ link: PDFReaderSpreadLink) {
        guard let hostOverlay = overlays[link.host] else { return }
        for page in link.pages {
            if let existing = links[page] { unlink(existing, restoringHost: true) }
        }
        for page in link.pages { links[page] = link }
        for page in link.pages where page != link.host {
            if let overlay = overlays[page] { detachCanvas(from: overlay) }
        }
        hostOverlay.spreadFrame = link.frame
        if hostOverlay.canvas == nil {
            attachCanvas(to: hostOverlay)
        } else {
            loadSpreadDrawing(link)
        }
        if isActive, let canvas = hostOverlay.canvas, activeCanvas == nil || activeCanvas?.window == nil {
            focus(canvas)
        }
    }

    private func unlink(_ link: PDFReaderSpreadLink, restoringHost: Bool) {
        guard link.pages.contains(where: { links[$0] === link }) else { return }
        for page in link.pages where links[page] === link { links[page] = nil }
        guard let hostOverlay = overlays[link.host] else { return }
        hostOverlay.spreadFrame = nil
        if restoringHost, let canvas = hostOverlay.canvas {
            setDrawing(store.cachedDrawing(link.host) ?? PKDrawing(), on: canvas)
            loadDrawing(into: hostOverlay)
        }
        guard !isClosed else { return }
        for page in link.pages where page != link.host {
            if let overlay = overlays[page], overlay.canvas == nil, needsCanvas(page) { attachCanvas(to: overlay) }
        }
    }

    private func loadSpreadDrawing(_ link: PDFReaderSpreadLink) {
        guard let canvas = overlays[link.host]?.canvas else { return }
        setDrawing(composedDrawing(link), on: canvas)
        let missing = link.pages.filter { store.cachedDrawing($0) == nil && store.hasDrawing($0) }
        guard !missing.isEmpty else { return }
        let store = self.store
        Task { [weak self] in
            for page in missing { _ = await store.drawing(for: page) }
            guard let self, !self.isClosed, self.links[link.host] === link, let canvas = self.overlays[link.host]?.canvas else { return }
            self.setDrawing(self.composedDrawing(link), on: canvas)
        }
    }

    private func composedDrawing(_ link: PDFReaderSpreadLink) -> PKDrawing {
        var drawings: [Int: PKDrawing] = [:]
        for page in link.pages {
            if let drawing = store.cachedDrawing(page) { drawings[page] = drawing }
        }
        return InkSpreadComposer.compose(drawings, parts: link.parts)
    }
}

private extension UIView {
    var pageIndexHint: Int { (self as? PDFReaderPageOverlayView)?.pageIndex ?? 0 }
}
