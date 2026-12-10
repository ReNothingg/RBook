import UIKit
import PencilKit
import CryptoKit

nonisolated struct ReflowInkSlot: Hashable, Sendable {
    static let scrollPage = -1

    let keyHash: String
    let chapter: Int
    let page: Int

    var fileName: String {
        page == Self.scrollPage ? "c\(chapter)-scroll.drawing" : "c\(chapter)-p\(page).drawing"
    }

    var chapterPrefix: String { "c\(chapter)-" }
}

nonisolated struct ReflowInkPlacement: Equatable, Sendable {
    var slot: ReflowInkSlot
    var frame: CGRect
    var contentSize: CGSize
    var contentOffset: CGPoint
}

nonisolated struct ReflowInkWriteJob: Sendable {
    let slot: ReflowInkSlot
    let drawing: PKDrawing
    let layoutKey: String
    let mergesDisk: Bool
}

nonisolated enum ReflowInkTouchKind: Sendable {
    case pencil
    case finger
    case unknown
    case other
}

nonisolated enum ReflowInkFiles {
    static let queue = DispatchQueue(label: "com.renothingg.rbook.reflow.ink", qos: .userInitiated)
    static let layoutFileName = "layout.txt"

    static func root(bookID: UUID) -> URL {
        FileLocations.drawingsDirectory(for: bookID).appendingPathComponent("Reflow", isDirectory: true)
    }

    static func url(bookID: UUID, slot: ReflowInkSlot) -> URL {
        root(bookID: bookID).appendingPathComponent(slot.keyHash, isDirectory: true).appendingPathComponent(slot.fileName)
    }

    static func hash(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    static func scan(bookID: UUID) -> [String: Set<String>] {
        let fm = FileManager.default
        let base = root(bookID: bookID)
        guard let keys = try? fm.contentsOfDirectory(atPath: base.path) else { return [:] }
        var result: [String: Set<String>] = [:]
        for key in keys where !key.hasPrefix(".") {
            guard let names = try? fm.contentsOfDirectory(atPath: base.appendingPathComponent(key, isDirectory: true).path) else { continue }
            let drawings = Set(names.filter { $0.hasSuffix(".drawing") })
            if !drawings.isEmpty { result[key] = drawings }
        }
        return result
    }

    static func read(bookID: UUID, slot: ReflowInkSlot) -> PKDrawing? {
        let url = url(bookID: bookID, slot: slot)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else { return nil }
        return try? PKDrawing(data: data)
    }

    static func perform(_ jobs: [ReflowInkWriteJob], bookID: UUID) {
        let fm = FileManager.default
        for job in jobs {
            let url = url(bookID: bookID, slot: job.slot)
            let directory = url.deletingLastPathComponent()
            var drawing = job.drawing
            if job.mergesDisk, let existing = read(bookID: bookID, slot: job.slot), !existing.strokes.isEmpty {
                drawing = existing.appending(drawing)
            }
            if drawing.strokes.isEmpty {
                try? fm.removeItem(at: url)
                if let rest = try? fm.contentsOfDirectory(atPath: directory.path), !rest.contains(where: { $0.hasSuffix(".drawing") }) {
                    try? fm.removeItem(at: directory)
                }
                continue
            }
            if !fm.fileExists(atPath: directory.path) {
                try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            let layoutFile = directory.appendingPathComponent(layoutFileName)
            if !job.layoutKey.isEmpty, !fm.fileExists(atPath: layoutFile.path) {
                try? Data(job.layoutKey.utf8).write(to: layoutFile, options: .atomic)
            }
            try? drawing.dataRepresentation().write(to: url, options: .atomic)
        }
    }
}

final class ReflowInkCanvas: PKCanvasView {
    weak var ink: ReflowInkController?
    var slot: ReflowInkSlot?
    let ownUndoManager = UndoManager()

    override var undoManager: UndoManager? { ownUndoManager }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let ink, ink.canvasShouldReceive(event) else { return nil }
        return super.hitTest(point, with: event)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let ink, super.point(inside: point, with: event) else { return false }
        return ink.canvasShouldReceive(event)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { ink?.canvasDidResignFirstResponder(self) }
        return resigned
    }
}

final class ReflowInkController: NSObject, PKCanvasViewDelegate, PKToolPickerObserver, UIGestureRecognizerDelegate {
    nonisolated struct Policy: Equatable, Sendable {
        var drawsImmediately: Bool
        var pencilOnly: Bool
        var highlightsText: Bool
        var hoverPreview: Bool

        init(_ settings: PencilSettings) {
            drawsImmediately = settings.drawsImmediately
            pencilOnly = settings.pencilOnlyDrawing
            highlightsText = settings.pencilHighlightsText
            hoverPreview = settings.hoverPreview
        }

        var drawsAlways: Bool { drawsImmediately && !highlightsText }
    }

    private static let maxCanvases = 5
    private static let maxSpares = 2
    private static let maxCachedDrawings = 40
    private static let pickerAutosaveName = "com.renothingg.rbook.reflow.markup"
    private static let hoverGrace: TimeInterval = 0.45
    private static let pencilGrace: TimeInterval = 2

    let bookID: UUID
    let hoverRecognizer = UIHoverGestureRecognizer()
    let touchProbe = UITapGestureRecognizer()
    let hintView = ReflowInkHintView()

    var onMarkupChange: ((Bool, Bool) -> Void)?
    var onInteractionChange: (() -> Void)?
    var onNeedsSync: (() -> Void)?
    var onWillDraw: (() -> Void)?

    private(set) var isMarkupActive = false
    private(set) var policy: Policy
    private(set) var inkStyle: UIUserInterfaceStyle

    private weak var container: UIView?
    private weak var pageView: UIView?
    private weak var pageScrollView: UIScrollView?
    private var canvases: [ReflowInkSlot: ReflowInkCanvas] = [:]
    private var attached: Set<ReflowInkSlot> = []
    private var usage: [ReflowInkSlot] = []
    private var spares: [ReflowInkCanvas] = []
    private var drawings: [ReflowInkSlot: PKDrawing] = [:]
    private var filled: Set<ReflowInkSlot> = []
    private var absent: Set<ReflowInkSlot> = []
    private var loading: Set<ReflowInkSlot> = []
    private var dirty: Set<ReflowInkSlot> = []
    private var index: [String: Set<String>]?
    private var pendingIndexEdits: [ReflowInkSlot: Bool] = [:]
    private var keyStrings: [String: String] = [:]
    private var lastKey: (key: String, hash: String)?
    private var currentSlot: ReflowInkSlot?
    private var keepSet: Set<ReflowInkSlot> = []
    private weak var responderCanvas: ReflowInkCanvas?
    private var awaitingPromotion = false
    private var isSwitchingResponder = false
    private var isApplyingDrawing = false
    private var pickerStorage: PKToolPicker?
    private var saveTask: Task<Void, Never>?
    private var resignCheckTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    private var lifecycleTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var hoverActive = false
    private var hoverGraceUntil: TimeInterval = 0
    private var lastPencilTouchAt: TimeInterval = -.infinity
    private var hintContext: String?
    private var hintedContexts: Set<String> = []
    private var isInvalidated = false

    init(bookID: UUID, pencil: PencilSettings, inkStyle: UIUserInterfaceStyle) {
        self.bookID = bookID
        self.policy = Policy(pencil)
        self.inkStyle = inkStyle
        super.init()
        hoverRecognizer.addTarget(self, action: #selector(handleHover(_:)))
        hoverRecognizer.cancelsTouchesInView = false
        hoverRecognizer.delaysTouchesBegan = false
        hoverRecognizer.delaysTouchesEnded = false
        hoverRecognizer.delegate = self
        touchProbe.cancelsTouchesInView = false
        touchProbe.delaysTouchesBegan = false
        touchProbe.delaysTouchesEnded = false
        touchProbe.delegate = self
        hintView.overrideUserInterfaceStyle = inkStyle
        hintView.onDismiss = { [weak self] in self?.hideHint(animated: true) }
        loadIndex()
        observeLifecycle()
    }

    func install(in container: UIView, page: UIView, scrollView: UIScrollView) {
        self.container = container
        self.pageView = page
        self.pageScrollView = scrollView
        if hoverRecognizer.view !== container {
            container.addGestureRecognizer(hoverRecognizer)
        }
        if touchProbe.view !== container {
            container.addGestureRecognizer(touchProbe)
        }
        if hintView.superview !== container {
            container.addSubview(hintView)
        }
    }

    var drawingPolicy: PKCanvasViewDrawingPolicy {
        policy.pencilOnly ? .pencilOnly : .anyInput
    }

    var acceptsPencil: Bool {
        !isInvalidated && (isMarkupActive || policy.drawsAlways)
    }

    var isPaletteShowing: Bool {
        isMarkupActive && (pickerStorage?.isVisible ?? false)
    }

    var isRulerShowing: Bool {
        isMarkupActive && (pickerStorage?.isRulerActive ?? false)
    }

    var acceptsFingers: Bool {
        guard !isInvalidated, isMarkupActive else { return false }
        return (!policy.pencilOnly && isPaletteShowing) || isRulerShowing
    }

    var ownsFirstResponder: Bool {
        canvases.values.contains { $0.isFirstResponder }
    }

    private var pageOwnsFirstResponder: Bool {
        if ownsFirstResponder { return true }
        if pageView?.isFirstResponder == true { return true }
        return pageScrollView?.subviews.contains { $0.isFirstResponder } ?? false
    }

    private var isPencilHovering: Bool {
        hoverActive || ProcessInfo.processInfo.systemUptime < hoverGraceUntil
    }

    private var isPencilRecentlyUsed: Bool {
        ProcessInfo.processInfo.systemUptime - lastPencilTouchAt < Self.pencilGrace
    }

    private var currentCanvas: ReflowInkCanvas? {
        guard let currentSlot, attached.contains(currentSlot) else { return nil }
        return canvases[currentSlot]
    }

    func keyHash(for layoutKey: String) -> String {
        if let lastKey, lastKey.key == layoutKey { return lastKey.hash }
        let hash = ReflowInkFiles.hash(layoutKey)
        lastKey = (layoutKey, hash)
        keyStrings[hash] = layoutKey
        return hash
    }

    func canvasShouldReceive(_ event: UIEvent?) -> Bool {
        guard !isInvalidated, let event else { return false }
        switch event.type {
        case .hover:
            return acceptsPencil && policy.hoverPreview && isPencilHovering
        case .touches:
            switch Self.classify(event) {
            case .pencil:
                return acceptsPencil
            case .finger:
                return acceptsFingers
            case .unknown:
                return acceptsPencil && (isPencilHovering || isPencilRecentlyUsed)
            case .other:
                return false
            }
        default:
            return false
        }
    }

    private static func classify(_ event: UIEvent) -> ReflowInkTouchKind {
        guard let touches = event.allTouches, !touches.isEmpty else { return .unknown }
        var candidates = touches.filter { $0.phase == .began && $0.view == nil }
        if candidates.isEmpty {
            candidates = touches.filter { $0.phase == .began }
        }
        guard !candidates.isEmpty else { return .unknown }
        if candidates.contains(where: { $0.type == .pencil }) { return .pencil }
        if candidates.contains(where: { $0.type == .direct }) { return .finger }
        return .other
    }

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        let now = ProcessInfo.processInfo.systemUptime
        switch recognizer.state {
        case .began, .changed:
            if recognizer.zOffset > 0 {
                hoverActive = true
                hoverGraceUntil = now + Self.hoverGrace
            } else {
                hoverActive = false
                hoverGraceUntil = 0
            }
        case .ended, .cancelled, .failed:
            if hoverActive { hoverGraceUntil = now + Self.hoverGrace }
            hoverActive = false
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === touchProbe else { return true }
        if touch.type == .pencil { lastPencilTouchAt = ProcessInfo.processInfo.systemUptime }
        return false
    }

    func apply(pencil: PencilSettings, inkStyle style: UIUserInterfaceStyle) {
        let newPolicy = Policy(pencil)
        if newPolicy != policy {
            policy = newPolicy
            let drawingPolicy = drawingPolicy
            for canvas in allCanvases { canvas.drawingPolicy = drawingPolicy }
            if !newPolicy.hoverPreview {
                hoverActive = false
                hoverGraceUntil = 0
            }
        }
        if style != inkStyle {
            inkStyle = style
            for canvas in allCanvases { canvas.overrideUserInterfaceStyle = style }
            pickerStorage?.colorUserInterfaceStyle = style
            pickerStorage?.overrideUserInterfaceStyle = style
            hintView.overrideUserInterfaceStyle = style
        }
    }

    private var allCanvases: [ReflowInkCanvas] {
        Array(canvases.values) + spares
    }

    var toolPicker: PKToolPicker {
        if let pickerStorage { return pickerStorage }
        let picker = PKToolPicker()
        picker.stateAutosaveName = Self.pickerAutosaveName
        picker.showsDrawingPolicyControls = false
        picker.colorUserInterfaceStyle = inkStyle
        picker.overrideUserInterfaceStyle = inkStyle
        picker.addObserver(self)
        pickerStorage = picker
        let tool = picker.selectedToolItem.tool
        for canvas in allCanvases {
            picker.addObserver(canvas)
            if let tool { canvas.tool = tool }
        }
        return picker
    }

    func update(placements: [ReflowInkPlacement], current: ReflowInkSlot?, in scrollView: UIScrollView, prefetch: [ReflowInkSlot] = []) {
        guard !isInvalidated else { return }
        let currentChanged = current != currentSlot
        if currentChanged {
            flush()
            if isMarkupActive, current != nil { awaitingPromotion = true }
        }
        currentSlot = current

        var wanted: [ReflowInkSlot: ReflowInkPlacement] = [:]
        for placement in placements where shouldAttach(placement.slot, isCurrent: placement.slot == current) {
            wanted[placement.slot] = placement
        }
        for (slot, placement) in wanted {
            let canvas = canvases[slot] ?? obtainCanvas(for: slot)
            position(canvas, placement, in: scrollView)
            attached.insert(slot)
            markUsed(slot)
        }

        if isMarkupActive, awaitingPromotion, let canvas = currentCanvas, canvas.window != nil {
            promote(canvas)
        }

        let kept: ReflowInkSlot? = (current == nil && isMarkupActive) ? responderCanvas?.slot : nil
        for slot in attached where wanted[slot] == nil {
            if slot == kept {
                canvases[slot]?.isHidden = true
                continue
            }
            detach(slot)
        }

        keepSet = Set(placements.map(\.slot)).union(prefetch)
        if index != nil {
            for slot in prefetch where drawings[slot] == nil && mayExistOnDisk(slot) {
                load(slot)
            }
        }
        evictIfNeeded()
        trimDrawingCache()
        updateHint(for: current)
    }

    private func shouldAttach(_ slot: ReflowInkSlot, isCurrent: Bool) -> Bool {
        if isCurrent && (policy.drawsAlways || isMarkupActive) { return true }
        if canvases[slot]?.isFirstResponder == true { return true }
        if filled.contains(slot) || dirty.contains(slot) || loading.contains(slot) { return true }
        if drawings[slot] != nil { return false }
        return mayExistOnDisk(slot)
    }

    private func mayExistOnDisk(_ slot: ReflowInkSlot) -> Bool {
        if absent.contains(slot) { return false }
        guard let index else { return true }
        return index[slot.keyHash]?.contains(slot.fileName) ?? false
    }

    private func obtainCanvas(for slot: ReflowInkSlot) -> ReflowInkCanvas {
        let canvas = spares.popLast() ?? makeCanvas()
        canvas.slot = slot
        canvas.isHidden = false
        canvas.ownUndoManager.removeAllActions()
        canvases[slot] = canvas
        if let drawing = drawings[slot] {
            setDrawing(drawing, on: canvas)
        } else {
            setDrawing(PKDrawing(), on: canvas)
            if mayExistOnDisk(slot) { load(slot) }
        }
        return canvas
    }

    private func makeCanvas() -> ReflowInkCanvas {
        let canvas = ReflowInkCanvas(frame: .zero)
        canvas.ink = self
        canvas.delegate = self
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.alwaysBounceVertical = false
        canvas.alwaysBounceHorizontal = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.automaticallyAdjustsScrollIndicatorInsets = false
        canvas.scrollsToTop = false
        canvas.delaysContentTouches = false
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.drawingPolicy = drawingPolicy
        canvas.overrideUserInterfaceStyle = inkStyle
        canvas.isAccessibilityElement = false
        canvas.accessibilityElementsHidden = true
        let picker = toolPicker
        picker.addObserver(canvas)
        if let tool = picker.selectedToolItem.tool { canvas.tool = tool }
        canvas.isRulerActive = picker.isRulerActive
        return canvas
    }

    private func position(_ canvas: ReflowInkCanvas, _ placement: ReflowInkPlacement, in scrollView: UIScrollView) {
        if canvas.superview !== scrollView {
            scrollView.addSubview(canvas)
        } else {
            keepAboveContent(canvas, in: scrollView)
        }
        if canvas.isHidden { canvas.isHidden = false }
        if canvas.frame != placement.frame { canvas.frame = placement.frame }
        if canvas.contentSize != placement.contentSize { canvas.contentSize = placement.contentSize }
        if canvas.contentOffset != placement.contentOffset { canvas.contentOffset = placement.contentOffset }
    }

    private func keepAboveContent(_ canvas: ReflowInkCanvas, in scrollView: UIScrollView) {
        let subviews = scrollView.subviews
        guard let index = subviews.firstIndex(where: { $0 === canvas }), index < subviews.count - 1 else { return }
        let size = scrollView.bounds.size
        let covered = subviews[(index + 1)...].contains { view in
            !(view is ReflowInkCanvas) && !view.isHidden && view.bounds.width >= size.width * 0.5 && view.bounds.height >= size.height * 0.5
        }
        if covered { scrollView.bringSubviewToFront(canvas) }
    }

    private func detach(_ slot: ReflowInkSlot) {
        attached.remove(slot)
        if dirty.contains(slot) { flush() }
        guard let canvas = canvases[slot] else { return }
        if canvas.superview != nil { canvas.removeFromSuperview() }
    }

    private func markUsed(_ slot: ReflowInkSlot) {
        if let i = usage.firstIndex(of: slot) { usage.remove(at: i) }
        usage.append(slot)
    }

    private func evictIfNeeded() {
        while canvases.count > Self.maxCanvases {
            guard let victim = usage.first(where: { !attached.contains($0) && canvases[$0] !== responderCanvas }) else { break }
            evict(victim)
        }
    }

    private func evict(_ slot: ReflowInkSlot) {
        usage.removeAll { $0 == slot }
        guard let canvas = canvases.removeValue(forKey: slot) else { return }
        if dirty.contains(slot) { flush() }
        canvas.removeFromSuperview()
        canvas.ownUndoManager.removeAllActions()
        canvas.slot = nil
        setDrawing(PKDrawing(), on: canvas)
        if spares.count < Self.maxSpares {
            spares.append(canvas)
        } else {
            pickerStorage?.removeObserver(canvas)
            canvas.delegate = nil
            canvas.ink = nil
        }
    }

    private func trimDrawingCache() {
        guard drawings.count > Self.maxCachedDrawings else { return }
        let live = Set(canvases.keys)
        for slot in Array(drawings.keys) where drawings.count > Self.maxCachedDrawings {
            guard !live.contains(slot), !dirty.contains(slot), !keepSet.contains(slot), !loading.contains(slot) else { continue }
            drawings[slot] = nil
        }
    }

    private func setDrawing(_ drawing: PKDrawing, on canvas: ReflowInkCanvas) {
        isApplyingDrawing = true
        canvas.drawing = drawing
        isApplyingDrawing = false
    }

    private func load(_ slot: ReflowInkSlot) {
        guard !loading.contains(slot), !isInvalidated else { return }
        loading.insert(slot)
        let bookID = bookID
        Task { [weak self] in
            let drawing = await Self.readDrawing(bookID: bookID, slot: slot)
            self?.didLoad(drawing, for: slot)
        }
    }

    @concurrent nonisolated private static func readDrawing(bookID: UUID, slot: ReflowInkSlot) async -> PKDrawing? {
        await withCheckedContinuation { continuation in
            ReflowInkFiles.queue.async {
                continuation.resume(returning: ReflowInkFiles.read(bookID: bookID, slot: slot))
            }
        }
    }

    private func didLoad(_ loaded: PKDrawing?, for slot: ReflowInkSlot) {
        guard !isInvalidated else { return }
        loading.remove(slot)
        guard let loaded, !loaded.strokes.isEmpty else {
            if dirty.contains(slot) {
                flush()
            } else {
                absent.insert(slot)
            }
            return
        }
        absent.remove(slot)
        let result: PKDrawing
        let merged: Bool
        if dirty.contains(slot), let local = drawings[slot] {
            result = loaded.appending(local)
            merged = true
        } else {
            result = loaded
            merged = false
        }
        drawings[slot] = result
        filled.insert(slot)
        setIndex(slot, exists: true)
        if let canvas = canvases[slot] {
            setDrawing(result, on: canvas)
            if merged { canvas.ownUndoManager.removeAllActions() }
        } else if keepSet.contains(slot) {
            onNeedsSync?()
        }
        if merged { flush() }
    }

    private func loadIndex() {
        let bookID = bookID
        indexTask = Task { [weak self] in
            let scanned = await Self.scanIndex(bookID: bookID)
            guard let self, !Task.isCancelled, !self.isInvalidated else { return }
            var merged = scanned
            for (slot, exists) in self.pendingIndexEdits {
                if exists {
                    merged[slot.keyHash, default: []].insert(slot.fileName)
                } else {
                    merged[slot.keyHash]?.remove(slot.fileName)
                    if merged[slot.keyHash]?.isEmpty == true { merged[slot.keyHash] = nil }
                }
            }
            self.pendingIndexEdits.removeAll()
            self.index = merged
            self.hintContext = nil
            self.onNeedsSync?()
        }
    }

    @concurrent nonisolated private static func scanIndex(bookID: UUID) async -> [String: Set<String>] {
        await withCheckedContinuation { continuation in
            ReflowInkFiles.queue.async {
                continuation.resume(returning: ReflowInkFiles.scan(bookID: bookID))
            }
        }
    }

    private func setIndex(_ slot: ReflowInkSlot, exists: Bool) {
        guard var current = index else {
            pendingIndexEdits[slot] = exists
            return
        }
        if exists {
            current[slot.keyHash, default: []].insert(slot.fileName)
        } else {
            current[slot.keyHash]?.remove(slot.fileName)
            if current[slot.keyHash]?.isEmpty == true { current[slot.keyHash] = nil }
        }
        index = current
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isApplyingDrawing, !isInvalidated, let canvas = canvasView as? ReflowInkCanvas, let slot = canvas.slot else { return }
        let drawing = canvas.drawing
        let hasStrokes = !drawing.strokes.isEmpty
        if let existing = drawings[slot] {
            if existing == drawing { return }
        } else if !hasStrokes {
            return
        }
        drawings[slot] = drawing
        dirty.insert(slot)
        absent.remove(slot)
        if hasStrokes {
            filled.insert(slot)
        } else {
            filled.remove(slot)
        }
        setIndex(slot, exists: hasStrokes)
        scheduleSave()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard !isInvalidated, let canvas = canvasView as? ReflowInkCanvas else { return }
        onWillDraw?()
        if !isMarkupActive {
            isMarkupActive = true
            awaitingPromotion = false
            promote(canvas)
            onMarkupChange?(true, true)
        } else if responderCanvas !== canvas || !canvas.isFirstResponder {
            promote(canvas)
        }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        scheduleSave()
    }

    private func promote(_ canvas: ReflowInkCanvas) {
        guard !isInvalidated else { return }
        let previous = responderCanvas
        responderCanvas = canvas
        applyPaletteVisibility()
        isSwitchingResponder = true
        if !canvas.isFirstResponder {
            _ = canvas.becomeFirstResponder()
        }
        isSwitchingResponder = false
        if canvas.isFirstResponder { awaitingPromotion = false }
        if let previous, previous !== canvas {
            toolPicker.setVisible(false, forFirstResponder: previous)
        }
        onInteractionChange?()
    }

    private func applyPaletteVisibility() {
        let picker = toolPicker
        if let canvas = responderCanvas {
            picker.setVisible(isMarkupActive, forFirstResponder: canvas)
        }
        guard let pageView else { return }
        let state = pageView.pencilKitResponderState
        if isMarkupActive {
            if state.activeToolPicker !== picker { state.activeToolPicker = picker }
            state.toolPickerVisibility = .visible
        } else {
            state.toolPickerVisibility = nil
            state.activeToolPicker = nil
        }
    }

    func canvasDidResignFirstResponder(_ canvas: ReflowInkCanvas) {
        guard isMarkupActive, !isSwitchingResponder, !isInvalidated else { return }
        scheduleResponderCheck()
    }

    private func scheduleResponderCheck() {
        resignCheckTask?.cancel()
        resignCheckTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.isMarkupActive, !self.isInvalidated else { return }
            if self.pageOwnsFirstResponder || self.awaitingPromotion { return }
            self.deactivate(notifyHost: true)
        }
    }

    func setMarkupActive(_ active: Bool) {
        guard !isInvalidated else { return }
        if active {
            activate(notifyHost: false)
        } else if isMarkupActive {
            deactivate(notifyHost: false)
        }
    }

    private func activate(notifyHost: Bool) {
        if !isMarkupActive {
            isMarkupActive = true
            awaitingPromotion = true
            onMarkupChange?(true, notifyHost)
        }
        if let canvas = currentCanvas, canvas.window != nil {
            promote(canvas)
        } else {
            awaitingPromotion = true
            onNeedsSync?()
        }
    }

    private func deactivate(notifyHost: Bool) {
        guard isMarkupActive else { return }
        isMarkupActive = false
        awaitingPromotion = false
        resignCheckTask?.cancel()
        if let picker = pickerStorage {
            if picker.isRulerActive { picker.isRulerActive = false }
            for canvas in allCanvases { picker.setVisible(false, forFirstResponder: canvas) }
        }
        applyPaletteVisibility()
        isSwitchingResponder = true
        for canvas in allCanvases where canvas.isFirstResponder {
            _ = canvas.resignFirstResponder()
        }
        isSwitchingResponder = false
        responderCanvas = nil
        flush()
        onMarkupChange?(false, notifyHost)
    }

    private func syncToolToCanvases() {
        guard let picker = pickerStorage, let tool = picker.selectedToolItem.tool else { return }
        for canvas in allCanvases { canvas.tool = tool }
    }

    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        syncToolToCanvases()
    }

    func toolPickerVisibilityDidChange(_ toolPicker: PKToolPicker) {
        onInteractionChange?()
        if isMarkupActive, !toolPicker.isVisible, !isSwitchingResponder {
            scheduleResponderCheck()
        }
    }

    func toolPickerIsRulerActiveDidChange(_ toolPicker: PKToolPicker) {
        onInteractionChange?()
    }

    private func scheduleSave() {
        guard !isInvalidated else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func takeJobs(includingLoading: Bool) -> [ReflowInkWriteJob] {
        guard !dirty.isEmpty else { return [] }
        var jobs: [ReflowInkWriteJob] = []
        var deferred: Set<ReflowInkSlot> = []
        jobs.reserveCapacity(dirty.count)
        for slot in dirty {
            let pending = loading.contains(slot)
            if pending && !includingLoading {
                deferred.insert(slot)
                continue
            }
            jobs.append(ReflowInkWriteJob(slot: slot, drawing: drawings[slot] ?? PKDrawing(), layoutKey: keyStrings[slot.keyHash] ?? "", mergesDisk: pending))
        }
        dirty = deferred
        return jobs
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        let jobs = takeJobs(includingLoading: false)
        guard !jobs.isEmpty else { return }
        let bookID = bookID
        BackgroundPersistence.perform(on: ReflowInkFiles.queue) {
            ReflowInkFiles.perform(jobs, bookID: bookID)
        }
    }

    func flushPending(includingLoading: Bool = true) {
        saveTask?.cancel()
        saveTask = nil
        let jobs = takeJobs(includingLoading: includingLoading)
        guard !jobs.isEmpty else { return }
        let bookID = bookID
        BackgroundPersistence.perform(on: ReflowInkFiles.queue) {
            ReflowInkFiles.perform(jobs, bookID: bookID)
        }
    }

    private func observeLifecycle() {
        lifecycleTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didEnterBackgroundNotification) {
                guard let self else { return }
                self.flushPending(includingLoading: false)
            }
        }
    }

    private func updateHint(for current: ReflowInkSlot?) {
        guard let current else {
            hintContext = nil
            hideHint(animated: true)
            return
        }
        guard let index else { return }
        let context = "\(current.keyHash)#\(current.chapter)"
        guard context != hintContext else { return }
        hintContext = context
        let prefix = current.chapterPrefix
        let hasOtherLayouts = index.contains { key, names in
            key != current.keyHash && names.contains { $0.hasPrefix(prefix) }
        }
        if hasOtherLayouts {
            if !hintedContexts.contains(context) {
                hintedContexts.insert(context)
                showHint()
            }
        } else {
            hideHint(animated: true)
        }
    }

    private func showHint() {
        guard let container, !isInvalidated else { return }
        container.bringSubviewToFront(hintView)
        hintView.overrideUserInterfaceStyle = inkStyle
        layoutHint()
        hintView.isHidden = false
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        hintView.transform = reduceMotion ? .identity : CGAffineTransform(translationX: 0, y: 12).scaledBy(x: 0.96, y: 0.96)
        UIView.animate(withDuration: 0.32, delay: 0.15, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.hintView.alpha = 1
            self.hintView.transform = .identity
        }
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.hideHint(animated: true)
        }
    }

    func hideHint(animated: Bool) {
        hintTask?.cancel()
        hintTask = nil
        guard !hintView.isHidden else { return }
        let finish = { [weak self] in
            guard let self, self.hintView.alpha < 0.02 else { return }
            self.hintView.isHidden = true
            self.hintView.transform = .identity
        }
        guard animated else {
            hintView.alpha = 0
            finish()
            return
        }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.hintView.alpha = 0
        } completion: { _ in
            finish()
        }
    }

    func layoutHint() {
        guard let container else { return }
        let bounds = container.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }
        let safe = container.safeAreaInsets
        let maxWidth = min(460, bounds.width - safe.left - safe.right - 32)
        let size = hintView.fittingSize(maxWidth: maxWidth)
        let y = bounds.height - safe.bottom - size.height - 92
        let frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: max(safe.top + 16, y).rounded(), width: size.width, height: size.height)
        if hintView.transform == .identity {
            hintView.frame = frame
        } else {
            hintView.bounds = CGRect(origin: .zero, size: frame.size)
            hintView.center = CGPoint(x: frame.midX, y: frame.midY)
        }
    }

    func invalidate() {
        guard !isInvalidated else { return }
        flushPending()
        isInvalidated = true
        saveTask?.cancel()
        resignCheckTask?.cancel()
        hintTask?.cancel()
        lifecycleTask?.cancel()
        indexTask?.cancel()
        if let picker = pickerStorage {
            for canvas in allCanvases { picker.setVisible(false, forFirstResponder: canvas) }
        }
        if let pageView {
            pageView.pencilKitResponderState.toolPickerVisibility = nil
            pageView.pencilKitResponderState.activeToolPicker = nil
        }
        isSwitchingResponder = true
        for canvas in allCanvases where canvas.isFirstResponder {
            _ = canvas.resignFirstResponder()
        }
        isSwitchingResponder = false
        if let picker = pickerStorage {
            picker.removeObserver(self)
            for canvas in allCanvases { picker.removeObserver(canvas) }
        }
        for canvas in allCanvases {
            canvas.delegate = nil
            canvas.ink = nil
            canvas.ownUndoManager.removeAllActions()
            canvas.removeFromSuperview()
        }
        canvases.removeAll()
        spares.removeAll()
        attached.removeAll()
        usage.removeAll()
        drawings.removeAll()
        responderCanvas = nil
        isMarkupActive = false
        hoverRecognizer.view?.removeGestureRecognizer(hoverRecognizer)
        touchProbe.view?.removeGestureRecognizer(touchProbe)
        hintView.removeFromSuperview()
        onMarkupChange = nil
        onInteractionChange = nil
        onNeedsSync = nil
        onWillDraw = nil
    }
}

final class ReflowInkHintView: UIView {
    private let effectView = UIVisualEffectView(effect: UIGlassEffect())
    private let icon = UIImageView()
    private let label = UILabel()
    var onDismiss: (() -> Void)?

    private static let leading: CGFloat = 16
    private static let iconSize: CGFloat = 18
    private static let spacing: CGFloat = 8
    private static let trailing: CGFloat = 18
    private static let vertical: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        let text = String(localized: "Handwriting was made with other text settings")
        isAccessibilityElement = true
        accessibilityLabel = text
        accessibilityTraits = [.staticText]
        accessibilityHint = String(localized: "Dismisses the message")
        effectView.clipsToBounds = true
        effectView.isUserInteractionEnabled = false
        addSubview(effectView)
        icon.image = UIImage(systemName: "pencil.and.scribble")
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .footnote, scale: .medium)
        label.text = text
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        effectView.contentView.addSubview(icon)
        effectView.contentView.addSubview(label)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        addInteraction(UIPointerInteraction(delegate: nil))
        alpha = 0
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func fittingSize(maxWidth: CGFloat) -> CGSize {
        let chrome = Self.leading + Self.iconSize + Self.spacing + Self.trailing
        let textWidth = max(80, maxWidth - chrome)
        let text = label.sizeThatFits(CGSize(width: textWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: ceil(min(text.width, textWidth)) + chrome, height: max(40, ceil(text.height) + Self.vertical * 2))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        effectView.layer.cornerRadius = min(bounds.height / 2, 22)
        effectView.layer.cornerCurve = .continuous
        let h = bounds.height
        icon.frame = CGRect(x: Self.leading, y: ((h - Self.iconSize) / 2).rounded(), width: Self.iconSize, height: Self.iconSize)
        let x = Self.leading + Self.iconSize + Self.spacing
        label.frame = CGRect(x: x, y: Self.vertical, width: max(0, bounds.width - x - Self.trailing), height: max(0, h - Self.vertical * 2))
    }

    override func accessibilityActivate() -> Bool {
        onDismiss?()
        return true
    }

    @objc private func handleTap() {
        onDismiss?()
    }
}
