import UIKit
import PencilKit

private final class ImagePagesInkHoverDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

final class ImagePagesInkCanvas: PKCanvasView {
    weak var inkController: ImagePagesMarkupController?
    private(set) var inkPencilHovering = false
    private let inkHoverDelegate = ImagePagesInkHoverDelegate()

    override init(frame: CGRect) {
        super.init(frame: frame)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(rbInkHoverChanged(_:)))
        hover.delegate = inkHoverDelegate
        hover.cancelsTouchesInView = false
        addGestureRecognizer(hover)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeFirstResponder: Bool { true }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let inkController, inkController.canvasAccepts(event) else { return nil }
        return super.hitTest(point, with: event)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let inkController, inkController.canvasAccepts(event) else { return false }
        return super.point(inside: point, with: event)
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            if inkPencilHovering {
                inkPencilHovering = false
                inkController?.canvasPencilHover(self, isHovering: false)
            }
            if isFirstResponder {
                inkController?.responderCanvasWillLeaveWindow(self)
            }
        }
        super.willMove(toWindow: newWindow)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        inkController?.canvasDidMoveToWindow(self)
    }

    @objc private func rbInkHoverChanged(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            let pencil = recognizer.zOffset > 0
            guard pencil != inkPencilHovering else { return }
            inkPencilHovering = pencil
            inkController?.canvasPencilHover(self, isHovering: pencil)
        case .ended, .cancelled, .failed:
            guard inkPencilHovering else { return }
            inkPencilHovering = false
            inkController?.canvasPencilHover(self, isHovering: false)
        default:
            break
        }
    }
}

final class ImagePagesMarkupController: NSObject, PKCanvasViewDelegate, PKToolPickerObserver {
    static let canvasWidth: CGFloat = 1000
    nonisolated private static let ioQueue = DispatchQueue(label: "RBook.ImagePages.drawings", qos: .utility)
    private static let maxCachedCanvases = 24
    private static let maxSpareBlankCanvases = 6
    private static let hoverGrace: CFTimeInterval = 0.6

    let bookID: UUID
    let undoManager = UndoManager()
    private(set) var isActive = false
    private(set) var isPaletteShown = false
    private(set) var drawsImmediately: Bool
    private(set) var pencilOnly: Bool
    private(set) var fingerDrawingApplied = false
    private(set) var pagesWithDrawings: Set<Int> = []
    private var canvases: [[Int]: ImagePagesInkCanvas] = [:]
    private var surfaceByCanvas: [ObjectIdentifier: [Int]] = [:]
    private var surfaceParts: [[Int]: [InkSpreadPart]] = [:]
    private var staleSurfaces: Set<[Int]> = []
    private var usageOrder: [[Int]] = []
    private var drawings: [Int: PKDrawing] = [:]
    private var loading: Set<Int> = []
    private var loadTasks: [Int: Task<Void, Never>] = [:]
    private var resolved: Set<Int> = []
    private var dirty: Set<Int> = []
    private var indexLoaded = false
    private var saveTask: Task<Void, Never>?
    private var isApplyingDrawing = false
    private var toolPickerStorage: PKToolPicker?
    private weak var responderCanvas: ImagePagesInkCanvas?
    private var awaitingResponder = false
    private var restoreScheduled = false
    private var hoveringCanvases: Set<ObjectIdentifier> = []
    private var lastPencilHoverEnd: CFTimeInterval = 0
    private var strokingCanvases: Set<ObjectIdentifier> = []
    private var needsInteractionRefresh = false
    private var isInvalidated = false
    private var lassoSelected = false
    private var rulerActive = false
    private var usedCanvases: Set<ObjectIdentifier> = []
    private var slotRefs: [ObjectIdentifier: Int] = [:]

    var onActiveChange: ((Bool) -> Void)?
    var onCanvasSetChange: (() -> Void)?
    var onStrokeBegan: (() -> Void)?
    var currentPage: (() -> Int)?

    var inkStyle: UIUserInterfaceStyle {
        didSet {
            guard oldValue != inkStyle else { return }
            for canvas in canvases.values { canvas.overrideUserInterfaceStyle = inkStyle }
            toolPickerStorage?.colorUserInterfaceStyle = inkStyle
        }
    }

    var capturesPencil: Bool { drawsImmediately || isActive }

    var requiresTwoFingerScrolling: Bool { fingerDrawingApplied }

    var touchPolicy: ImagePagesTouchPolicy {
        ImagePagesTouchPolicy(twoFingerPan: fingerDrawingApplied, excludePencil: capturesPencil)
    }

    private var canvasDrawingPolicy: PKCanvasViewDrawingPolicy {
        fingerDrawingApplied ? .anyInput : .pencilOnly
    }

    private var acceptsFingerTouches: Bool {
        fingerDrawingApplied || (isActive && isPaletteShown && (lassoSelected || rulerActive))
    }

    private var isPencilNear: Bool {
        !hoveringCanvases.isEmpty || CACurrentMediaTime() - lastPencilHoverEnd < Self.hoverGrace
    }

    init(bookID: UUID, drawsImmediately: Bool, pencilOnly: Bool, inkStyle: UIUserInterfaceStyle) {
        self.bookID = bookID
        self.drawsImmediately = drawsImmediately
        self.pencilOnly = pencilOnly
        self.inkStyle = inkStyle
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(rbInkApplicationWillResignActive(_:)), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(rbInkApplicationDidEnterBackground(_:)), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    isolated deinit {
        saveTask?.cancel()
        let jobs = dirty.map { page in
            (FileLocations.pageDrawingURL(bookID: bookID, pageIndex: page), drawings[page] ?? PKDrawing(), loading.contains(page))
        }
        guard !jobs.isEmpty else { return }
        BackgroundPersistence.perform(on: Self.ioQueue) {
            for (url, drawing, mergesDisk) in jobs {
                var merged = drawing
                if mergesDisk, let data = try? Data(contentsOf: url), let disk = try? PKDrawing(data: data) {
                    merged = disk.appending(drawing)
                }
                Self.write(merged.strokes.isEmpty ? nil : merged.dataRepresentation(), to: url)
            }
        }
    }

    @objc private func rbInkApplicationWillResignActive(_ notification: Notification) {
        guard !isInvalidated else { return }
        flush()
    }

    @objc private func rbInkApplicationDidEnterBackground(_ notification: Notification) {
        guard !isInvalidated else { return }
        flushPending()
    }

    func configure(drawsImmediately: Bool, pencilOnly: Bool) {
        guard drawsImmediately != self.drawsImmediately || pencilOnly != self.pencilOnly else { return }
        self.drawsImmediately = drawsImmediately
        self.pencilOnly = pencilOnly
        if strokingCanvases.isEmpty {
            applyInteractionState()
        } else {
            needsInteractionRefresh = true
        }
    }

    func loadIndex() {
        let directory = FileLocations.drawingsDirectory(for: bookID)
        Task { [weak self] in
            let pages = await Self.scanDrawingPages(in: directory)
            guard let self, !self.isInvalidated else { return }
            self.indexLoaded = true
            guard !pages.isEmpty else { return }
            self.pagesWithDrawings.formUnion(pages)
            self.onCanvasSetChange?()
        }
    }

    @concurrent private static func scanDrawingPages(in directory: URL) async -> Set<Int> {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var result = Set<Int>()
        for name in names where name.hasPrefix("page-") && name.hasSuffix(".drawing") {
            let core = name.dropFirst(5).dropLast(8)
            if let index = Int(core) { result.insert(index) }
        }
        return result
    }

    @concurrent private static func readDrawing(at url: URL) async -> PKDrawing? {
        guard let data = ioQueue.sync(execute: { try? Data(contentsOf: url) }), !data.isEmpty else { return nil }
        return try? PKDrawing(data: data)
    }

    func shouldShowCanvas(surface: [Int]) -> Bool {
        capturesPencil || surface.contains { pagesWithDrawings.contains($0) }
    }

    func canvasAccepts(_ event: UIEvent?) -> Bool {
        guard !isInvalidated, let event else { return false }
        if acceptsFingerTouches { return true }
        guard capturesPencil else { return false }
        switch event.type {
        case .hover:
            return true
        case .touches:
            if isPencilNear { return true }
            guard let touches = event.allTouches, !touches.isEmpty else { return true }
            let began = touches.filter { $0.phase == .began }
            let fresh = began.filter { $0.view == nil }
            let candidates = fresh.isEmpty ? began : fresh
            guard !candidates.isEmpty else { return true }
            return candidates.contains { $0.type == .pencil }
        default:
            return false
        }
    }

    func canvas(for surface: [Int], parts: [InkSpreadPart]) -> PKCanvasView? {
        guard !isInvalidated, !surface.isEmpty, shouldShowCanvas(surface: surface) else { return nil }
        if surface.count > 1 {
            if let previous = surfaceParts[surface], !InkSpreadComposer.isClose(previous, parts) {
                staleSurfaces.insert(surface)
            }
            surfaceParts[surface] = parts
        }
        if let existing = canvases[surface] {
            touch(surface)
            if staleSurfaces.contains(surface) { refresh(surface, canvas: existing) }
            return existing
        }
        let canvas = reusableCanvas() ?? makeCanvas()
        canvases[surface] = canvas
        surfaceByCanvas[ObjectIdentifier(canvas)] = surface
        staleSurfaces.remove(surface)
        touch(surface)
        for page in surface where drawings[page] == nil && !resolved.contains(page) {
            if indexLoaded && !pagesWithDrawings.contains(page) {
                resolved.insert(page)
            } else {
                load(page: page)
            }
        }
        let drawing = composedDrawing(for: surface)
        if !drawing.strokes.isEmpty || !canvas.drawing.strokes.isEmpty {
            apply(drawing, to: canvas)
        }
        evictIfNeeded()
        return canvas
    }

    private func composedDrawing(for surface: [Int]) -> PKDrawing {
        guard surface.count > 1 else { return surface.first.flatMap { drawings[$0] } ?? PKDrawing() }
        return InkSpreadComposer.compose(drawings, parts: surfaceParts[surface] ?? [])
    }

    private func refresh(_ surface: [Int], canvas: ImagePagesInkCanvas) {
        staleSurfaces.remove(surface)
        apply(composedDrawing(for: surface), to: canvas)
    }

    private func pagesDidChange(_ pages: Set<Int>, from source: [Int]) {
        for (surface, canvas) in canvases where surface != source && surface.contains(where: pages.contains) {
            if canvas.window != nil && !strokingCanvases.contains(ObjectIdentifier(canvas)) {
                refresh(surface, canvas: canvas)
            } else {
                staleSurfaces.insert(surface)
            }
        }
    }

    private func makeCanvas() -> ImagePagesInkCanvas {
        let canvas = ImagePagesInkCanvas(frame: .zero)
        canvas.inkController = self
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.scrollsToTop = false
        canvas.drawingPolicy = canvasDrawingPolicy
        canvas.overrideUserInterfaceStyle = inkStyle
        canvas.isUserInteractionEnabled = capturesPencil
        canvas.accessibilityElementsHidden = true
        canvas.delegate = self
        let picker = toolPicker
        picker.addObserver(canvas)
        if let tool = picker.selectedToolItem.tool {
            canvas.tool = tool
        }
        return canvas
    }

    private func reusableCanvas() -> ImagePagesInkCanvas? {
        for surface in usageOrder {
            guard let canvas = canvases[surface], canvas.superview == nil, isBlank(surface: surface) else { continue }
            let id = ObjectIdentifier(canvas)
            guard !usedCanvases.contains(id), slotRefs[id] == nil, !strokingCanvases.contains(id), responderCanvas !== canvas else { continue }
            canvases[surface] = nil
            surfaceByCanvas[id] = nil
            surfaceParts[surface] = nil
            staleSurfaces.remove(surface)
            usageOrder.removeAll { $0 == surface }
            hoveringCanvases.remove(id)
            canvas.transform = .identity
            return canvas
        }
        return nil
    }

    private func markUsed(_ canvas: PKCanvasView) {
        usedCanvases.insert(ObjectIdentifier(canvas))
    }

    func slotDidAttach(_ canvas: PKCanvasView) {
        slotRefs[ObjectIdentifier(canvas), default: 0] += 1
    }

    func slotDidDetach(_ canvas: PKCanvasView) {
        let id = ObjectIdentifier(canvas)
        guard let count = slotRefs[id] else { return }
        slotRefs[id] = count > 1 ? count - 1 : nil
    }

    func prepareToDetach(_ leaving: [PKCanvasView]) {
        guard !isInvalidated, isActive, isPaletteShown, !leaving.isEmpty else { return }
        guard let responder = responderCanvas, responder.isFirstResponder else { return }
        let ids = Set(leaving.map { ObjectIdentifier($0) })
        guard ids.contains(ObjectIdentifier(responder)) else { return }
        let candidates = attachedCanvases().filter { !ids.contains(ObjectIdentifier($0)) }
        guard let target = preferredCanvas(among: candidates) else { return }
        focus(target)
    }

    private func touch(_ surface: [Int]) {
        if let i = usageOrder.firstIndex(of: surface) { usageOrder.remove(at: i) }
        usageOrder.append(surface)
    }

    private func evictIfNeeded() {
        guard canvases.count > Self.maxCachedCanvases else { return }
        for surface in usageOrder {
            guard canvases.count > Self.maxCachedCanvases else { break }
            guard let canvas = canvases[surface], canvas.superview == nil else { continue }
            evict(surface: surface, canvas: canvas)
        }
    }

    private func evict(surface: [Int], canvas: PKCanvasView) {
        if surface.contains(where: dirty.contains) { flush() }
        let id = ObjectIdentifier(canvas)
        undoManager.removeAllActions(withTarget: canvas)
        toolPickerStorage?.setVisible(false, forFirstResponder: canvas)
        toolPickerStorage?.removeObserver(canvas)
        canvas.delegate = nil
        (canvas as? ImagePagesInkCanvas)?.inkController = nil
        if responderCanvas === canvas { responderCanvas = nil }
        canvases[surface] = nil
        surfaceByCanvas[id] = nil
        surfaceParts[surface] = nil
        staleSurfaces.remove(surface)
        hoveringCanvases.remove(id)
        strokingCanvases.remove(id)
        usedCanvases.remove(id)
        slotRefs[id] = nil
        usageOrder.removeAll { $0 == surface }
    }

    func canvasDidDetach(surface: [Int]) {
        if surface.contains(where: dirty.contains) { flush() }
        guard let canvas = canvases[surface], canvas.superview == nil, isBlank(surface: surface) else { return }
        if !capturesPencil || spareBlankCanvasCount() > Self.maxSpareBlankCanvases {
            evict(surface: surface, canvas: canvas)
        }
    }

    private func isBlank(surface: [Int]) -> Bool {
        surface.allSatisfy { drawings[$0]?.strokes.isEmpty ?? true }
    }

    private func spareBlankCanvasCount() -> Int {
        var count = 0
        for (surface, canvas) in canvases where canvas.superview == nil && isBlank(surface: surface) {
            count += 1
        }
        return count
    }

    private func load(page: Int) {
        guard !loading.contains(page), !resolved.contains(page) else { return }
        loading.insert(page)
        let url = FileLocations.pageDrawingURL(bookID: bookID, pageIndex: page)
        loadTasks[page] = Task { [weak self] in
            let drawing = await Self.readDrawing(at: url)
            self?.finishLoad(page: page, disk: drawing)
            self?.loadTasks[page] = nil
        }
    }

    private func finishLoad(page: Int, disk: PKDrawing?) {
        guard loading.remove(page) != nil else { return }
        resolved.insert(page)
        guard let disk, !disk.strokes.isEmpty else {
            if dirty.contains(page) {
                if isInvalidated { flush() } else { scheduleSave() }
            }
            return
        }
        var merged = disk
        if dirty.contains(page), let local = drawings[page], !local.strokes.isEmpty {
            merged = disk.appending(local)
        }
        drawings[page] = merged
        pagesWithDrawings.insert(page)
        if !isInvalidated {
            for (surface, canvas) in canvases where surface.contains(page) {
                refresh(surface, canvas: canvas)
            }
        }
        if dirty.contains(page) {
            if isInvalidated { flush() } else { scheduleSave() }
        }
    }

    private func apply(_ drawing: PKDrawing, to canvas: PKCanvasView) {
        if !drawing.strokes.isEmpty { markUsed(canvas) }
        isApplyingDrawing = true
        canvas.drawing = drawing
        isApplyingDrawing = false
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isApplyingDrawing, !isInvalidated, let surface = surfaceByCanvas[ObjectIdentifier(canvasView)] else { return }
        markUsed(canvasView)
        let drawing = canvasView.drawing
        let pieces: [Int: PKDrawing]
        if surface.count == 1 {
            pieces = [surface[0]: drawing]
        } else {
            guard let parts = surfaceParts[surface] else { return }
            pieces = InkSpreadComposer.decompose(drawing, parts: parts)
        }
        var changed: Set<Int> = []
        for (page, piece) in pieces {
            if let existing = drawings[page] {
                if existing == piece { continue }
            } else if piece.strokes.isEmpty {
                continue
            }
            drawings[page] = piece
            dirty.insert(page)
            if piece.strokes.isEmpty {
                pagesWithDrawings.remove(page)
            } else {
                pagesWithDrawings.insert(page)
            }
            changed.insert(page)
        }
        guard !changed.isEmpty else { return }
        pagesDidChange(changed, from: surface)
        scheduleSave()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard !isInvalidated, let canvas = canvasView as? ImagePagesInkCanvas, canvas.inkController === self else { return }
        strokingCanvases.insert(ObjectIdentifier(canvas))
        markUsed(canvas)
        onStrokeBegan?()
        let wasActive = isActive
        let wasShown = isPaletteShown
        if wasActive, wasShown, canvas.isFirstResponder, toolPickerStorage?.isVisible == true {
            responderCanvas = canvas
            return
        }
        isActive = true
        showPicker(on: canvas)
        guard !wasActive || !wasShown else { return }
        needsInteractionRefresh = true
        guard !wasActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isInvalidated, self.isActive else { return }
            self.onActiveChange?(true)
        }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        strokingCanvases.remove(ObjectIdentifier(canvasView))
        refreshInteractionIfNeeded()
    }

    private func refreshInteractionIfNeeded() {
        guard needsInteractionRefresh, strokingCanvases.isEmpty, !isInvalidated else { return }
        needsInteractionRefresh = false
        applyInteractionState()
        onCanvasSetChange?()
    }

    private func applyInteractionState() {
        fingerDrawingApplied = isActive && isPaletteShown && !pencilOnly
        let policy = canvasDrawingPolicy
        let interactive = capturesPencil
        for canvas in canvases.values {
            if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
            if canvas.isUserInteractionEnabled != interactive { canvas.isUserInteractionEnabled = interactive }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func pendingWrites() -> [(URL, PKDrawing?)] {
        var jobs: [(URL, PKDrawing?)] = []
        var deferred: Set<Int> = []
        for page in dirty {
            if loading.contains(page) {
                deferred.insert(page)
                continue
            }
            let url = FileLocations.pageDrawingURL(bookID: bookID, pageIndex: page)
            let drawing = drawings[page] ?? PKDrawing()
            jobs.append((url, drawing.strokes.isEmpty ? nil : drawing))
        }
        dirty = deferred
        return jobs
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        guard !dirty.isEmpty else { return }
        let jobs = pendingWrites()
        guard !jobs.isEmpty else { return }
        BackgroundPersistence.perform(on: Self.ioQueue) {
            for (url, drawing) in jobs { Self.write(drawing?.dataRepresentation(), to: url) }
        }
    }

    func flushPending() {
        flush()
        let tasks = Array(loadTasks.values)
        guard !tasks.isEmpty, !dirty.isEmpty else { return }
        BackgroundPersistence.run { [self] in
            for task in tasks { await task.value }
            flush()
        }
    }

    nonisolated private static func write(_ data: Data?, to url: URL) {
        if let data {
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func drawingsForExport() -> [Int: PKDrawing] {
        flush()
        var result: [Int: PKDrawing] = [:]
        for (page, drawing) in drawings where !drawing.strokes.isEmpty {
            result[page] = drawing
        }
        return result
    }

    var toolPicker: PKToolPicker {
        if let picker = toolPickerStorage { return picker }
        let picker = PKToolPicker()
        picker.showsDrawingPolicyControls = false
        picker.stateAutosaveName = "com.renothingg.rbook.toolpicker"
        picker.colorUserInterfaceStyle = inkStyle
        picker.addObserver(self)
        toolPickerStorage = picker
        lassoSelected = picker.selectedToolItem is PKToolPickerLassoItem
        rulerActive = picker.isRulerActive
        for canvas in canvases.values {
            picker.addObserver(canvas)
            if let tool = picker.selectedToolItem.tool { canvas.tool = tool }
        }
        return picker
    }

    func setActive(_ active: Bool) {
        guard !isInvalidated else { return }
        let wasActive = isActive
        needsInteractionRefresh = false
        if active {
            isActive = true
            isPaletteShown = true
            applyInteractionState()
            onCanvasSetChange?()
            showPicker(on: nil)
            if !wasActive { onActiveChange?(true) }
        } else {
            isActive = false
            hidePicker()
            flush()
            applyInteractionState()
            onCanvasSetChange?()
            if wasActive { onActiveChange?(false) }
        }
    }

    private func syncToolToCanvases() {
        guard let picker = toolPickerStorage else { return }
        lassoSelected = picker.selectedToolItem is PKToolPickerLassoItem
        guard let tool = picker.selectedToolItem.tool else { return }
        for canvas in canvases.values { canvas.tool = tool }
    }

    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        syncToolToCanvases()
    }

    func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
        rulerActive = toolPicker.isRulerActive
    }

    private func attachedCanvases() -> [ImagePagesInkCanvas] {
        canvases.values.filter { $0.window != nil }
    }

    private func preferredCanvas(among list: [ImagePagesInkCanvas]) -> ImagePagesInkCanvas? {
        guard !list.isEmpty else { return nil }
        let target = currentPage?() ?? 0
        let shown = list.filter { !$0.isHidden }
        let pool = shown.isEmpty ? list : shown
        return pool.min { a, b in
            let da = surfaceByCanvas[ObjectIdentifier(a)]?.map { abs($0 - target) }.min() ?? Int.max
            let db = surfaceByCanvas[ObjectIdentifier(b)]?.map { abs($0 - target) }.min() ?? Int.max
            return da < db
        }
    }

    private func focus(_ canvas: ImagePagesInkCanvas) {
        awaitingResponder = false
        toolPicker.setVisible(true, forFirstResponder: canvas)
        if !canvas.isFirstResponder {
            canvas.becomeFirstResponder()
        }
        responderCanvas = canvas
    }

    private func showPicker(on preferred: ImagePagesInkCanvas?) {
        isPaletteShown = true
        let picker = toolPicker
        let attached = attachedCanvases()
        for canvas in attached {
            picker.setVisible(true, forFirstResponder: canvas)
        }
        if let preferred, preferred.window != nil {
            focus(preferred)
            return
        }
        if let current = responderCanvas, current.window != nil {
            focus(current)
            return
        }
        if let target = preferredCanvas(among: attached) {
            focus(target)
        } else {
            awaitingResponder = true
        }
    }

    private func hidePicker() {
        isPaletteShown = false
        awaitingResponder = false
        let responder = responderCanvas
        responderCanvas = nil
        guard let picker = toolPickerStorage else { return }
        for canvas in canvases.values {
            picker.setVisible(false, forFirstResponder: canvas)
        }
        if let responder, responder.isFirstResponder {
            responder.resignFirstResponder()
        }
    }

    private func scheduleResponderRestore() {
        awaitingResponder = true
        guard !restoreScheduled else { return }
        restoreScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.restoreScheduled = false
            guard !self.isInvalidated, self.isActive, self.isPaletteShown, self.awaitingResponder else { return }
            if let current = self.responderCanvas, current.window != nil, current.isFirstResponder {
                self.awaitingResponder = false
                return
            }
            guard let target = self.preferredCanvas(among: self.attachedCanvases()) else { return }
            self.focus(target)
        }
    }

    func responderCanvasWillLeaveWindow(_ canvas: ImagePagesInkCanvas) {
        guard !isInvalidated, canvas.inkController === self else { return }
        if responderCanvas === canvas { responderCanvas = nil }
        guard isActive, isPaletteShown else { return }
        scheduleResponderRestore()
    }

    func canvasDidMoveToWindow(_ canvas: ImagePagesInkCanvas) {
        guard !isInvalidated, canvas.inkController === self else { return }
        let id = ObjectIdentifier(canvas)
        guard canvas.window != nil else {
            hoveringCanvases.remove(id)
            if strokingCanvases.remove(id) != nil {
                DispatchQueue.main.async { [weak self] in
                    self?.refreshInteractionIfNeeded()
                }
            }
            return
        }
        guard isActive, isPaletteShown else { return }
        toolPicker.setVisible(true, forFirstResponder: canvas)
        if awaitingResponder {
            scheduleResponderRestore()
        }
    }

    func canvasPencilHover(_ canvas: ImagePagesInkCanvas, isHovering: Bool) {
        guard !isInvalidated else { return }
        let id = ObjectIdentifier(canvas)
        guard isHovering else {
            if hoveringCanvases.remove(id) != nil {
                lastPencilHoverEnd = CACurrentMediaTime()
            }
            return
        }
        hoveringCanvases.insert(id)
        guard isActive, isPaletteShown, canvas.window != nil, !canvas.isHidden, !canvas.isFirstResponder, canvas.inkController === self else { return }
        if awaitingResponder || responderCanvas?.isFirstResponder == true {
            focus(canvas)
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        flushPending()
        hidePicker()
        isInvalidated = true
        NotificationCenter.default.removeObserver(self)
        if let picker = toolPickerStorage {
            picker.removeObserver(self)
            for canvas in canvases.values { picker.removeObserver(canvas) }
        }
        for canvas in canvases.values {
            canvas.delegate = nil
            canvas.inkController = nil
            canvas.removeFromSuperview()
        }
        canvases.removeAll()
        surfaceByCanvas.removeAll()
        surfaceParts.removeAll()
        staleSurfaces.removeAll()
        usageOrder.removeAll()
        hoveringCanvases.removeAll()
        strokingCanvases.removeAll()
        usedCanvases.removeAll()
        slotRefs.removeAll()
        undoManager.removeAllActions()
        onActiveChange = nil
        onCanvasSetChange = nil
        onStrokeBegan = nil
        currentPage = nil
    }
}

struct ImagePagesCanvasPlacement {
    var surface: [Int]
    var displayFrame: CGRect
    var source: CGRect
    var parts: [InkSpreadPart] = []

    init(page: Int, displayFrame: CGRect, source: CGRect) {
        self.surface = [page]
        self.displayFrame = displayFrame
        self.source = source
    }

    init(spread items: [(page: Int, displayFrame: CGRect, source: CGRect)]) {
        let union = items.dropFirst().reduce(items.first?.displayFrame ?? .zero) { $0.union($1.displayFrame) }
        surface = items.map(\.page)
        displayFrame = union
        source = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard union.width > 0 else { return }
        let k = ImagePagesMarkupController.canvasWidth / union.width
        parts = InkSpreadComposer.parts(pages: items.map { item in
            let full = ImagePagesCanvasHost.fullFrame(display: item.displayFrame, source: item.source)
            let scale = full.width / union.width
            let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: (full.minX - union.minX) * k, ty: (full.minY - union.minY) * k)
            let frame = CGRect(x: (item.displayFrame.minX - union.minX) * k, y: (item.displayFrame.minY - union.minY) * k, width: item.displayFrame.width * k, height: item.displayFrame.height * k)
            return (item.page, frame, transform)
        })
    }
}

final class ImagePagesCanvasHost {
    private struct Slot {
        let canvas: PKCanvasView
        var frame: CGRect = .null
        var full: CGRect = .null
    }

    private let markup: ImagePagesMarkupController
    private weak var scrollView: UIScrollView?
    private weak var container: UIView?
    private var placements: [[Int]: ImagePagesCanvasPlacement] = [:]
    private var slots: [[Int]: Slot] = [:]
    private var lastWindow: CGRect = .null
    private var isInterim = false

    init(markup: ImagePagesMarkupController, scrollView: UIScrollView, container: UIView) {
        self.markup = markup
        self.scrollView = scrollView
        self.container = container
    }

    var isEmpty: Bool { slots.isEmpty }

    func update(_ list: [ImagePagesCanvasPlacement]) {
        guard let scrollView else { return }
        var next: [[Int]: ImagePagesCanvasPlacement] = [:]
        for placement in list where markup.shouldShowCanvas(surface: placement.surface) {
            next[placement.surface] = placement
        }
        placements = next
        for surface in next.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let placement = next[surface], let canvas = markup.canvas(for: surface, parts: placement.parts) else {
                if let stale = slots.removeValue(forKey: surface) {
                    detach(stale, surface: surface, scrollView: scrollView)
                }
                continue
            }
            if let existing = slots[surface], existing.canvas === canvas {
                if canvas.superview !== scrollView { scrollView.addSubview(canvas) }
                continue
            }
            if let stale = slots[surface] {
                markup.slotDidDetach(stale.canvas)
                if stale.canvas.superview === scrollView, !slots.contains(where: { $0.key != surface && $0.value.canvas === stale.canvas }) {
                    stale.canvas.removeFromSuperview()
                }
            }
            canvas.transform = .identity
            scrollView.addSubview(canvas)
            slots[surface] = Slot(canvas: canvas)
            markup.slotDidAttach(canvas)
        }
        layoutAll(force: true)
        let leaving = slots.filter { next[$0.key] == nil }
        guard !leaving.isEmpty else { return }
        markup.prepareToDetach(leaving.values.map(\.canvas))
        for (surface, slot) in leaving {
            slots[surface] = nil
            detach(slot, surface: surface, scrollView: scrollView)
        }
    }

    private func detach(_ slot: Slot, surface: [Int], scrollView: UIScrollView) {
        if slot.canvas.superview === scrollView {
            slot.canvas.removeFromSuperview()
        }
        markup.slotDidDetach(slot.canvas)
        markup.canvasDidDetach(surface: surface)
    }

    func detachAll() {
        let current = slots
        slots.removeAll()
        placements.removeAll()
        guard !current.isEmpty else { return }
        markup.prepareToDetach(current.values.map(\.canvas))
        for (surface, slot) in current {
            if slot.canvas.superview === scrollView {
                slot.canvas.removeFromSuperview()
            }
            markup.slotDidDetach(slot.canvas)
            markup.canvasDidDetach(surface: surface)
        }
    }

    func layoutAll(force: Bool = false) {
        guard let scrollView, let container else { return }
        let window = Self.quantizedWindow(scrollView.bounds)
        lastWindow = window
        let wasInterim = isInterim
        isInterim = false
        for (surface, placement) in placements {
            guard var slot = slots[surface], slot.canvas.superview === scrollView else { continue }
            let display = container.convert(placement.displayFrame, to: scrollView)
            guard display.width >= 1, display.height >= 1 else {
                slot.canvas.isHidden = true
                continue
            }
            let full = Self.fullFrame(display: display, source: placement.source)
            var visible = display
            let bounds = scrollView.bounds
            if display.width * display.height > bounds.width * bounds.height * 3 {
                visible = display.intersection(window)
            }
            guard !visible.isNull, visible.width >= 1, visible.height >= 1 else {
                slot.canvas.isHidden = true
                continue
            }
            visible = CGRect(x: visible.minX.rounded(.down), y: visible.minY.rounded(.down), width: (visible.maxX.rounded(.up) - visible.minX.rounded(.down)), height: (visible.maxY.rounded(.up) - visible.minY.rounded(.down)))
            if !force && !wasInterim && slot.frame == visible && slot.full == full && !slot.canvas.isHidden {
                continue
            }
            let canvas = slot.canvas
            canvas.isHidden = false
            canvas.transform = .identity
            canvas.frame = visible
            let zoom = max(full.width / ImagePagesMarkupController.canvasWidth, 0.01)
            if abs(canvas.zoomScale - zoom) > 0.00001 || canvas.minimumZoomScale != zoom || canvas.maximumZoomScale != zoom {
                canvas.minimumZoomScale = min(zoom, canvas.minimumZoomScale)
                canvas.maximumZoomScale = max(zoom, canvas.maximumZoomScale)
                canvas.zoomScale = zoom
                canvas.minimumZoomScale = zoom
                canvas.maximumZoomScale = zoom
            }
            canvas.contentSize = full.size
            canvas.contentOffset = CGPoint(x: visible.minX - full.minX, y: visible.minY - full.minY)
            slot.frame = visible
            slot.full = full
            slots[surface] = slot
        }
    }

    func scrollViewDidScroll() {
        guard !isInterim, !slots.isEmpty, let scrollView else { return }
        let window = Self.quantizedWindow(scrollView.bounds)
        if window != lastWindow {
            layoutAll()
        }
    }

    func zoomDidChange() {
        guard !slots.isEmpty, let scrollView, let container else { return }
        isInterim = true
        for (surface, placement) in placements {
            guard let slot = slots[surface], slot.canvas.superview === scrollView, !slot.frame.isNull, !slot.full.isNull, slot.full.width > 0, slot.full.height > 0, slot.frame.width > 0, slot.frame.height > 0 else { continue }
            let display = container.convert(placement.displayFrame, to: scrollView)
            let full = Self.fullFrame(display: display, source: placement.source)
            let rx = (slot.frame.minX - slot.full.minX) / slot.full.width
            let ry = (slot.frame.minY - slot.full.minY) / slot.full.height
            let rw = slot.frame.width / slot.full.width
            let rh = slot.frame.height / slot.full.height
            let target = CGRect(x: full.minX + rx * full.width, y: full.minY + ry * full.height, width: rw * full.width, height: rh * full.height)
            slot.canvas.transform = CGAffineTransform(scaleX: target.width / slot.frame.width, y: target.height / slot.frame.height)
            slot.canvas.center = CGPoint(x: target.midX, y: target.midY)
        }
    }

    func zoomDidEnd() {
        layoutAll(force: true)
    }

    static func fullFrame(display: CGRect, source: CGRect) -> CGRect {
        let sw = max(source.width, 0.01)
        let sh = max(source.height, 0.01)
        let fullW = display.width / sw
        let fullH = display.height / sh
        return CGRect(x: display.minX - source.minX * fullW, y: display.minY - source.minY * fullH, width: fullW, height: fullH)
    }

    private static func quantizedWindow(_ bounds: CGRect) -> CGRect {
        let stepX = max(bounds.width * 0.5, 64)
        let stepY = max(bounds.height * 0.5, 64)
        let x0 = ((bounds.minX / stepX).rounded(.down) - 1) * stepX
        let y0 = ((bounds.minY / stepY).rounded(.down) - 1) * stepY
        return CGRect(x: x0, y: y0, width: bounds.width + 2 * stepX, height: bounds.height + 2 * stepY)
    }
}
