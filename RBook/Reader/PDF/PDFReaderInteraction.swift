import UIKit
import PDFKit
import PencilKit

struct PDFReaderPencilStroke {
    let page: PDFPage
    let pageIndex: Int
    let start: CGPoint
    let text: NSString
    var range: NSRange?
    var lastFeedback: CFTimeInterval = 0
}

struct PDFReaderMenuGroups {
    var leading: [UIMenuElement]
    var trailing: [UIMenuElement]
}

extension PDFReaderController: UIGestureRecognizerDelegate {
    func installGestures() {
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        pdfView.addGestureRecognizer(tap)
        tapRecognizer = tap

        let pencil = UIPanGestureRecognizer(target: self, action: #selector(handlePencilHighlight(_:)))
        pencil.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        pencil.maximumNumberOfTouches = 1
        pencil.delegate = self
        pdfView.addGestureRecognizer(pencil)
        pencilRecognizer = pencil

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover.delegate = self
        pdfView.addGestureRecognizer(hover)
        hoverRecognizer = hover

        let probe = PDFReaderPencilProbe(target: nil, action: nil)
        probe.delegate = self
        probe.onPencilTouch = { [weak self] touch in
            self?.handleProbePencilTouch(touch)
        }
        container.addGestureRecognizer(probe)
        pencilProbe = probe

        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(handleSwipe(_:)))
            swipe.direction = direction
            swipe.delegate = self
            swipe.isEnabled = false
            pdfView.addGestureRecognizer(swipe)
            swipeRecognizers.append(swipe)
        }

        feedback = UICanvasFeedbackGenerator(view: pdfView)
    }

    var pencilHighlightEnabled: Bool {
        appearance.pencil.pencilHighlightsText && !markup.isActive
    }

    var hasTextSelection: Bool {
        guard let text = pdfView.currentSelection?.string else { return false }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func applyTouchPolicies() {
        pencilRecognizer?.isEnabled = pencilHighlightEnabled && !isClosed
        let reservePencil = !isClosed && (markup.reservesPencil || pencilHighlightEnabled)
        let twoFingerScroll = !isClosed && markup.fingersDraw
        for recognizer in PDFReaderViewTree.gestureRecognizers(in: pdfView) {
            if recognizer === pencilRecognizer || recognizer === hoverRecognizer || recognizer === pencilProbe { continue }
            if recognizer is UIHoverGestureRecognizer { continue }
            touchTypePolicy.setPencilExcluded(reservePencil, for: recognizer)
        }
        let minimumTouches = twoFingerScroll ? 2 : 1
        for scrollView in PDFReaderViewTree.allScrollViews(in: pdfView) {
            if scrollView.panGestureRecognizer.minimumNumberOfTouches != minimumTouches {
                scrollView.panGestureRecognizer.minimumNumberOfTouches = minimumTouches
            }
            if scrollView.bouncesZoom { scrollView.bouncesZoom = false }
            applyPageControllerZoomLimits(to: scrollView)
        }
    }

    func scheduleTouchPolicyRefresh() {
        guard !touchPolicyRefreshScheduled, !isClosed else { return }
        touchPolicyRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.touchPolicyRefreshScheduled = false
            guard !self.isClosed else { return }
            self.applyTouchPolicies()
        }
    }

    func handleProbePencilTouch(_ touch: UITouch) {
        guard isConfigured, document != nil, !isClosed else { return }
        let routed = PDFReaderViewTree.isInsideCanvas(touch.view)
        var couldDraw = false
        if markup.isImmediate && !routed {
            couldDraw = pdfView.page(for: touch.location(in: pdfView), nearest: false) != nil
        }
        pencilTracker.pencilTouchBegan(routedToCanvas: routed, couldDraw: couldDraw)
        if couldDraw {
            applyTouchPolicies()
        } else if markup.reservesPencil || pencilHighlightEnabled {
            scheduleTouchPolicyRefresh()
        }
    }

    func refreshGestureDependencies() {
        guard let tap = tapRecognizer else { return }
        for recognizer in PDFReaderViewTree.gestureRecognizers(in: pdfView) {
            if recognizer.name == "com.apple.PDFKit.DoubleTap", !zoomDoubleTaps.contains(recognizer) {
                zoomDoubleTaps.add(recognizer)
                recognizer.removeTarget(nil, action: nil)
                recognizer.addTarget(self, action: #selector(handleZoomDoubleTap(_:)))
            }
            guard recognizer !== tap, let other = recognizer as? UITapGestureRecognizer, other.numberOfTapsRequired >= 2 else { continue }
            if linkedDoubleTaps.contains(other) { continue }
            linkedDoubleTaps.add(other)
            tap.require(toFail: other)
        }
        applyTouchPolicies()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === tapRecognizer || gestureRecognizer === hoverRecognizer || gestureRecognizer === pencilProbe { return true }
        if swipeRecognizers.contains(where: { $0 === gestureRecognizer }) { return true }
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tapRecognizer {
            tapTouchType = touch.type
            tapHadSelection = hasTextSelection
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === pencilRecognizer {
            return pencilHighlightEnabled && isConfigured && document != nil
        }
        if swipeRecognizers.contains(where: { $0 === gestureRecognizer }) {
            return layout.isPaged && layout.twoUp && isAtAutoScale && !markup.capturesReadingGestures
        }
        return true
    }

    @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, isConfigured, document != nil else { return }
        if tapTouchType == .pencil && markup.reservesPencil { return }
        if markup.fingersDraw { return }
        if tapHadSelection {
            tapHadSelection = false
            pdfView.clearSelection()
            markup.reclaimFocusAfterTap()
            return
        }
        let point = recognizer.location(in: pdfView)
        if let page = pdfView.page(for: point, nearest: false) {
            let pagePoint = pdfView.convert(point, to: page)
            if let id = annotationLayer.annotationID(at: pagePoint, on: page) {
                reportAnnotationSelection(id)
                return
            }
            if let annotation = page.annotation(at: pagePoint), PDFReaderAnnotationLayer.isInteractive(annotation) {
                return
            }
        }
        markup.reclaimFocusAfterTap()
        host?.readerDidTap(at: container.convert(point, from: pdfView), in: container.bounds.size)
    }

    @objc func handleZoomDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        toggleZoom(at: recognizer.location(in: pdfView))
    }

    func toggleZoom(at point: CGPoint) {
        guard isConfigured, document != nil, !markup.capturesReadingGestures, let auto = lastAutoScale else { return }
        guard let page = pdfView.page(for: point, nearest: true) else { return }
        let pagePoint = pdfView.convert(point, to: page)
        let zoomIn = isAtAutoScale
        pdfView.scaleFactor = zoomIn ? min(auto * 2, pdfView.maxScaleFactor) : auto
        pdfView.layoutIfNeeded()
        guard let scrollView = observedScrollView else { return }
        let moved = pdfView.convert(pagePoint, from: page)
        var offset = scrollView.contentOffset
        offset.x += moved.x - point.x
        offset.y += moved.y - point.y
        if !zoomIn, let x = centeredContentOffsetX(in: scrollView) { offset.x = x }
        let inset = scrollView.adjustedContentInset
        let maxX = max(-inset.left, scrollView.contentSize.width + inset.right - scrollView.bounds.width)
        let maxY = max(-inset.top, scrollView.contentSize.height + inset.bottom - scrollView.bounds.height)
        offset.x = min(max(offset.x, -inset.left), maxX)
        offset.y = min(max(offset.y, -inset.top), maxY)
        scrollView.setContentOffset(offset, animated: false)
        setNeedsStatusUpdate()
    }

    @objc func handleSwipe(_ recognizer: UISwipeGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let rtl = appearance.fixed.textDirection == .rightToLeft
        let forward = (recognizer.direction == .left) != rtl
        if forward { nextPage(animated: true) } else { previousPage(animated: true) }
    }

    @objc func handlePencilHighlight(_ recognizer: UIPanGestureRecognizer) {
        let point = recognizer.location(in: pdfView)
        switch recognizer.state {
        case .began:
            clearHoverPreview()
            if hasTextSelection { pdfView.clearSelection() }
            guard let page = pdfView.page(for: point, nearest: true), let index = pageIndex(of: page) else {
                pencilStroke = nil
                return
            }
            let text = (page.string ?? "") as NSString
            guard text.length > 0 else {
                pencilStroke = nil
                return
            }
            feedback?.prepare()
            pencilStroke = PDFReaderPencilStroke(page: page, pageIndex: index, start: pdfView.convert(point, to: page), text: text, range: nil)
            updatePencilStroke(to: point)
        case .changed:
            updatePencilStroke(to: point)
        case .ended:
            commitPencilStroke(at: point)
        default:
            clearPencilPreview()
        }
    }

    private func updatePencilStroke(to point: CGPoint) {
        guard var stroke = pencilStroke else { return }
        let pagePoint = pdfView.convert(point, to: stroke.page)
        let range = wordAlignedRange(on: stroke.page, text: stroke.text, from: stroke.start, to: pagePoint)
        guard range != stroke.range else { return }
        stroke.range = range
        if range != nil {
            let now = CACurrentMediaTime()
            if now - stroke.lastFeedback > 0.05 {
                stroke.lastFeedback = now
                feedback?.alignmentOccurred(at: point)
            }
        }
        pencilStroke = stroke
        if let range, let selection = stroke.page.selection(for: range) {
            let color = appearance.pencil.defaultHighlightColor.rgb
            selection.color = schemeStyle.documentColor(UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0.45))
            pencilPreview = selection
        } else {
            pencilPreview = nil
        }
        refreshHighlights()
    }

    private func commitPencilStroke(at point: CGPoint) {
        defer { clearPencilPreview() }
        guard let stroke = pencilStroke, let range = stroke.range, let selection = stroke.page.selection(for: range), let textSelection = makeTextSelection(from: selection) else { return }
        let annotation = Annotation(anchor: textSelection.anchor, text: textSelection.text, color: appearance.pencil.defaultHighlightColor, style: .highlight, progression: textSelection.progression)
        annotationLayer.addLocal(annotation)
        host?.readerDidCreateAnnotation(annotation)
        feedback?.pathCompleted(at: point)
    }

    func clearPencilPreview() {
        pencilStroke = nil
        if pencilPreview != nil {
            pencilPreview = nil
            refreshHighlights()
        }
    }

    func wordAlignedRange(on page: PDFPage, text: NSString, from start: CGPoint, to end: CGPoint) -> NSRange? {
        guard let raw = page.selection(from: start, to: end) else { return nil }
        var lower = Int.max
        var upper = Int.min
        let count = raw.numberOfTextRanges(on: page)
        for i in 0..<count {
            let r = raw.range(at: i, on: page)
            guard r.location != NSNotFound, r.length > 0 else { continue }
            lower = min(lower, r.location)
            upper = max(upper, r.location + r.length)
        }
        let length = text.length
        guard lower != Int.max, upper > lower, length > 0 else { return nil }
        lower = max(0, min(lower, length - 1))
        upper = max(lower + 1, min(upper, length))
        if PDFReaderText.isWordCharacter(text.character(at: lower)) {
            var steps = 0
            while lower > 0, steps < 64, PDFReaderText.isWordCharacter(text.character(at: lower - 1)) {
                lower -= 1
                steps += 1
            }
        }
        if PDFReaderText.isWordCharacter(text.character(at: upper - 1)) {
            var steps = 0
            while upper < length, steps < 64, PDFReaderText.isWordCharacter(text.character(at: upper)) {
                upper += 1
                steps += 1
            }
        }
        let spaces = CharacterSet.whitespacesAndNewlines
        func isSpace(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return spaces.contains(scalar)
        }
        while lower < upper, isSpace(text.character(at: lower)) { lower += 1 }
        while upper > lower, isSpace(text.character(at: upper - 1)) { upper -= 1 }
        guard upper > lower else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    @objc func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        switch recognizer.state {
        case .began, .changed:
            pencilTracker.hoverMoved(isPencilSample: recognizer.zOffset > 0, location: recognizer.location(in: nil))
        default:
            pencilTracker.hoverEnded()
        }
        guard appearance.pencil.hoverPreview, pencilHighlightEnabled, pencilStroke == nil, isConfigured, !hasTextSelection else {
            clearHoverPreview()
            return
        }
        switch recognizer.state {
        case .began, .changed:
            guard recognizer.zOffset > 0 else {
                clearHoverPreview()
                return
            }
            let point = recognizer.location(in: pdfView)
            guard let page = pdfView.page(for: point, nearest: false), let index = pageIndex(of: page) else {
                clearHoverPreview()
                return
            }
            let pagePoint = pdfView.convert(point, to: page)
            guard let word = page.selectionForWord(at: pagePoint), let text = word.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                clearHoverPreview()
                return
            }
            let range = word.range(at: 0, on: page)
            if index == hoverPageIndex && range == hoverWord { return }
            hoverPageIndex = index
            hoverWord = range
            let color = appearance.pencil.defaultHighlightColor.rgb
            word.color = schemeStyle.documentColor(UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 0.22))
            hoverPreview = word
            refreshHighlights()
        default:
            clearHoverPreview()
        }
    }

    func clearHoverPreview() {
        hoverWord = nil
        hoverPageIndex = -1
        if hoverPreview != nil {
            hoverPreview = nil
            refreshHighlights()
        }
    }

    func makeTextSelection(from selection: PDFSelection) -> TextSelection? {
        guard let raw = selection.string else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let page = selection.pages.first, let index = pageIndex(of: page) else { return nil }
        var start = Int.max
        var end = 0
        for i in 0..<selection.numberOfTextRanges(on: page) {
            let r = selection.range(at: i, on: page)
            guard r.location != NSNotFound else { continue }
            start = min(start, r.location)
            end = max(end, r.location + r.length)
        }
        if start == Int.max {
            start = 0
            end = 0
        }
        var rects: [CGRect] = []
        for line in selection.selectionsByLine() where line.pages.first === page {
            let r = line.bounds(for: page)
            if !r.isNull, r.width > 0.5, r.height > 0.5 { rects.append(r) }
        }
        if rects.isEmpty {
            let r = selection.bounds(for: page)
            if !r.isNull, r.width > 0, r.height > 0 { rects = [r] }
        }
        let union = rects.reduce(CGRect.null) { $0.union($1) }
        let box = originalBox(for: page, index: index)
        var offset = 0.0
        if box.height > 0, !union.isNull { offset = Double((box.maxY - union.maxY) / box.height) }
        let locator = makeLocator(index: index, offset: offset, textOffset: start)
        var rectInView: CGRect?
        if !union.isNull {
            rectInView = container.convert(pdfView.convert(union, from: page), from: pdfView)
        }
        return TextSelection(text: text, anchor: TextAnchor(index: index, start: start, end: max(start, end), rects: rects), progression: locator.progression, rectInView: rectInView)
    }

    func selectionMenuGroups() -> PDFReaderMenuGroups? {
        guard hasTextSelection, !markup.capturesReadingGestures else { return nil }
        let defaultColor = appearance.pencil.defaultHighlightColor
        let highlight = UIAction(title: String(localized: "Highlight"), image: UIImage(systemName: "highlighter")) { [weak self] _ in
            self?.performTextAction(.highlight(defaultColor, .highlight))
        }
        let copy = UIAction(title: String(localized: "PDF Selection Copy", defaultValue: "Copy"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            self?.pdfView.copy(nil)
        }
        var colorItems: [UIMenuElement] = HighlightColor.allCases.map { color in
            UIAction(title: color.title, image: Self.swatch(for: color), state: color == defaultColor ? .on : .off) { [weak self] _ in
                self?.performTextAction(.highlight(color, .highlight))
            }
        }
        let styles = UIMenu(title: "", options: .displayInline, children: [
            UIAction(title: String(localized: "Underline"), image: UIImage(systemName: "underline")) { [weak self] _ in
                self?.performTextAction(.highlight(defaultColor, .underline))
            },
            UIAction(title: String(localized: "Strikethrough"), image: UIImage(systemName: "strikethrough")) { [weak self] _ in
                self?.performTextAction(.highlight(defaultColor, .strikethrough))
            }
        ])
        colorItems.append(styles)
        let colors = UIMenu(title: String(localized: "Highlight Style"), image: UIImage(systemName: "paintpalette"), children: colorItems)
        let note = UIAction(title: String(localized: "Add Note"), image: UIImage(systemName: "note.text.badge.plus")) { [weak self] _ in
            self?.performTextAction(.addNote)
        }
        let translate = UIAction(title: String(localized: "Translate"), image: UIImage(systemName: "translate")) { [weak self] _ in
            self?.performTextAction(.translate)
        }
        let lookUp = UIAction(title: String(localized: "Look Up"), image: UIImage(systemName: "character.book.closed")) { [weak self] _ in
            self?.performTextAction(.define)
        }
        let web = UIAction(title: String(localized: "Search Web"), image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            self?.performTextAction(.webSearch)
        }
        let speak = UIAction(title: String(localized: "Speak"), image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
            self?.performTextAction(.speak)
        }
        let share = UIAction(title: String(localized: "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.performTextAction(.share)
        }
        return PDFReaderMenuGroups(leading: [highlight, copy, note], trailing: [colors, translate, lookUp, web, speak, share])
    }

    static func swatch(for color: HighlightColor) -> UIImage {
        let size = CGSize(width: 18, height: 18)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            color.uiColor.setFill()
            UIBezierPath(ovalIn: rect).fill()
            UIColor.black.withAlphaComponent(0.15).setStroke()
            let path = UIBezierPath(ovalIn: rect)
            path.lineWidth = 1
            path.stroke()
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    func performTextAction(_ action: TextAction) {
        guard let selection = pdfView.currentSelection, let textSelection = makeTextSelection(from: selection) else { return }
        host?.readerDidRequest(action, for: textSelection)
        switch action {
        case .highlight, .addNote:
            pdfView.clearSelection()
        default:
            break
        }
    }

    func prepareForPencilStroke() {
        if hasTextSelection { pdfView.clearSelection() }
        clearPencilPreview()
        clearHoverPreview()
    }

    func setMarkupActive(_ active: Bool, focusing canvas: PKCanvasView? = nil) {
        guard document != nil, isConfigured, !isClosed else {
            if active {
                engine?.setMarkupState(false)
                host?.readerMarkupStateDidChange(isActive: false)
            }
            return
        }
        if active { prepareForPencilStroke() }
        guard markup.setActive(active, focusing: canvas) else {
            if active && markup.isActive { markup.showToolPicker(focus: canvas) }
            return
        }
        applyTouchPolicies()
        engine?.setMarkupState(active)
        host?.readerMarkupStateDidChange(isActive: active)
    }
}
