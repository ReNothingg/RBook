import UIKit
import PDFKit

final class PDFReaderAnnotationLayer {
    private struct Rendered {
        var annotation: Annotation
        var pageIndex: Int
        var marks: [PDFAnnotation]
        var noteIcon: PDFAnnotation?
    }

    unowned let controller: PDFReaderController
    private var rendered: [UUID: Rendered] = [:]
    private var owners: [ObjectIdentifier: UUID] = [:]
    private var localAdditions: [UUID: CFTimeInterval] = [:]

    init(controller: PDFReaderController) {
        self.controller = controller
    }

    var currentAnnotations: [Annotation] {
        rendered.values.map(\.annotation).sorted { $0.progression < $1.progression }
    }

    func reload(_ annotations: [Annotation]) {
        for id in Array(rendered.keys) { remove(id) }
        for annotation in annotations { add(annotation) }
    }

    func update(_ annotations: [Annotation]) {
        var incoming: [UUID: Annotation] = [:]
        for annotation in annotations where incoming[annotation.id] == nil {
            incoming[annotation.id] = annotation
        }
        let now = CACurrentMediaTime()
        for id in Array(rendered.keys) where incoming[id] == nil {
            if let added = localAdditions[id], now - added < 2 { continue }
            remove(id)
            localAdditions.removeValue(forKey: id)
        }
        for annotation in annotations {
            if let existing = rendered[annotation.id] {
                localAdditions.removeValue(forKey: annotation.id)
                guard existing.annotation != annotation else { continue }
                remove(annotation.id)
            }
            add(annotation)
        }
    }

    func addLocal(_ annotation: Annotation) {
        localAdditions[annotation.id] = CACurrentMediaTime()
        if rendered[annotation.id] != nil { remove(annotation.id) }
        add(annotation)
    }

    private func add(_ annotation: Annotation) {
        guard let document = controller.document, annotation.anchor.index >= 0, annotation.anchor.index < document.pageCount, let page = document.page(at: annotation.anchor.index) else { return }
        let rects = PDFReaderAnnotationFactory.rects(for: annotation, on: page)
        guard !rects.isEmpty else { return }
        let color = controller.schemeStyle.highlightColor(annotation.color, style: annotation.style)
        var marks: [PDFAnnotation] = []
        for rect in rects {
            let mark = PDFReaderAnnotationFactory.markup(rect: rect, style: annotation.style, color: color)
            mark.userName = annotation.id.uuidString
            page.addAnnotation(mark)
            marks.append(mark)
            owners[ObjectIdentifier(mark)] = annotation.id
        }
        var icon: PDFAnnotation?
        if annotation.hasNote, let first = rects.first {
            let box = controller.originalBox(for: page, index: annotation.anchor.index)
            let note = PDFReaderAnnotationFactory.noteIcon(near: first, in: box, color: noteColor(annotation.color), contents: nil)
            note.userName = annotation.id.uuidString
            note.accessibilityLabel = String(localized: "Note")
            page.addAnnotation(note)
            owners[ObjectIdentifier(note)] = annotation.id
            icon = note
        }
        rendered[annotation.id] = Rendered(annotation: annotation, pageIndex: annotation.anchor.index, marks: marks, noteIcon: icon)
    }

    private func remove(_ id: UUID) {
        guard let entry = rendered.removeValue(forKey: id) else { return }
        for mark in entry.marks {
            owners.removeValue(forKey: ObjectIdentifier(mark))
            mark.page?.removeAnnotation(mark)
        }
        if let icon = entry.noteIcon {
            owners.removeValue(forKey: ObjectIdentifier(icon))
            icon.page?.removeAnnotation(icon)
        }
    }

    func annotationID(for annotation: PDFAnnotation) -> UUID? {
        owners[ObjectIdentifier(annotation)]
    }

    private func noteColor(_ color: HighlightColor) -> UIColor {
        let c = color.rgb
        return controller.schemeStyle.documentColor(UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1))
    }

    func refreshColors() {
        for entry in rendered.values {
            let color = controller.schemeStyle.highlightColor(entry.annotation.color, style: entry.annotation.style)
            for mark in entry.marks { mark.color = color }
            entry.noteIcon?.color = noteColor(entry.annotation.color)
        }
    }

    func annotationID(at point: CGPoint, on page: PDFPage) -> UUID? {
        guard let index = controller.pageIndex(of: page) else { return nil }
        var best: (UUID, CGFloat)?
        for (id, entry) in rendered where entry.pageIndex == index {
            if let icon = entry.noteIcon, icon.bounds.insetBy(dx: -6, dy: -6).contains(point) { return id }
            for mark in entry.marks where mark.bounds.insetBy(dx: -1, dy: -2).contains(point) {
                let area = mark.bounds.width * mark.bounds.height
                if best == nil || area < best!.1 { best = (id, area) }
            }
        }
        return best?.0
    }

    func sourceRect(for id: UUID) -> CGRect? {
        guard let entry = rendered[id], let page = controller.document?.page(at: entry.pageIndex) else { return nil }
        var union = entry.marks.reduce(CGRect.null) { $0.union($1.bounds) }
        if let icon = entry.noteIcon { union = union.union(icon.bounds) }
        guard !union.isNull else { return nil }
        let inView = controller.pdfView.convert(union, from: page)
        return controller.container.convert(inView, from: controller.pdfView)
    }

    func rects(for id: UUID) -> [CGRect] {
        rendered[id]?.marks.map(\.bounds) ?? []
    }

    func flash(_ id: UUID) {
        guard rendered[id] != nil else { return }
        controller.flashTask?.cancel()
        controller.flashTask = Task { [weak self, weak controller] in
            for _ in 0..<3 {
                guard let self, let controller, !controller.isClosed, let current = self.rendered[id] else { return }
                let c = current.annotation.color.rgb
                let strong = controller.schemeStyle.documentColor(UIColor(red: c.red, green: c.green, blue: c.blue, alpha: current.annotation.style == .highlight ? 0.85 : 1))
                for mark in current.marks { mark.color = strong }
                try? await Task.sleep(for: .milliseconds(170))
                self.restoreColor(of: id, controller: controller)
                if Task.isCancelled { return }
                try? await Task.sleep(for: .milliseconds(170))
                if Task.isCancelled { return }
            }
        }
    }

    private func restoreColor(of id: UUID, controller: PDFReaderController) {
        guard let entry = rendered[id] else { return }
        let normal = controller.schemeStyle.highlightColor(entry.annotation.color, style: entry.annotation.style)
        for mark in entry.marks { mark.color = normal }
    }

    static func isInteractive(_ annotation: PDFAnnotation) -> Bool {
        let type = annotation.type ?? ""
        if type == "Link" || type == "Widget" { return true }
        return annotation.url != nil || annotation.action != nil
    }
}

nonisolated enum PDFReaderAnnotationFactory {
    static func rects(for annotation: Annotation, on page: PDFPage) -> [CGRect] {
        var rects = (annotation.anchor.rects ?? []).filter { !$0.isNull && $0.width.isFinite && $0.height.isFinite && $0.width > 0.5 && $0.height > 0.5 }
        if rects.isEmpty, annotation.anchor.end > annotation.anchor.start, annotation.anchor.start >= 0 {
            let length = page.numberOfCharacters
            let start = min(annotation.anchor.start, length)
            let end = min(annotation.anchor.end, length)
            if end > start, let selection = page.selection(for: NSRange(location: start, length: end - start)) {
                rects = selection.selectionsByLine().compactMap { line in
                    let r = line.bounds(for: page)
                    return r.isNull || r.width <= 0.5 || r.height <= 0.5 ? nil : r
                }
            }
        }
        return rects
    }

    static func markup(rect: CGRect, style: AnnotationStyle, color: UIColor) -> PDFAnnotation {
        let type: PDFAnnotationSubtype
        switch style {
        case .highlight: type = .highlight
        case .underline: type = .underline
        case .strikethrough: type = .strikeOut
        }
        let mark = PDFAnnotation(bounds: rect, forType: type, withProperties: nil)
        mark.color = color
        mark.quadrilateralPoints = [
            NSValue(cgPoint: CGPoint(x: 0, y: rect.height)),
            NSValue(cgPoint: CGPoint(x: rect.width, y: rect.height)),
            NSValue(cgPoint: .zero),
            NSValue(cgPoint: CGPoint(x: rect.width, y: 0))
        ]
        if style != .highlight {
            let border = PDFBorder()
            border.lineWidth = max(1, min(2.5, rect.height * 0.08))
            mark.border = border
        }
        return mark
    }

    static func noteIcon(near rect: CGRect, in box: CGRect, color: UIColor, contents: String?) -> PDFAnnotation {
        let size: CGFloat = 16
        var x = rect.maxX + 3
        if x + size > box.maxX - 2 { x = max(box.minX + 2, rect.minX - size - 3) }
        if x + size > box.maxX { x = box.maxX - size }
        let y = min(max(rect.maxY - size, box.minY), box.maxY - size)
        let icon = PDFAnnotation(bounds: CGRect(x: x, y: y, width: size, height: size), forType: .text, withProperties: nil)
        icon.iconType = .note
        icon.color = color
        icon.contents = contents
        return icon
    }
}

extension PDFReaderController {
    func refreshHighlights() {
        var list = searchSelections
        if let speechSelection { list.append(speechSelection) }
        if let hoverPreview { list.append(hoverPreview) }
        if let pencilPreview { list.append(pencilPreview) }
        pdfView.highlightedSelections = list.isEmpty ? nil : list
    }

    func annotationsDidChange(_ annotations: [Annotation]) {
        guard document != nil else { return }
        annotationLayer.update(annotations)
    }

    func reveal(_ annotation: Annotation) {
        guard let document, annotation.anchor.index >= 0, annotation.anchor.index < document.pageCount, let page = document.page(at: annotation.anchor.index) else { return }
        let index = annotation.anchor.index
        var rects = annotationLayer.rects(for: annotation.id)
        if rects.isEmpty { rects = PDFReaderAnnotationFactory.rects(for: annotation, on: page) }
        let union = rects.reduce(CGRect.null) { $0.union($1) }
        if layout.isPaged || union.isNull {
            navigate(to: makeLocator(index: index, offset: 0), animated: false)
        } else {
            let box = originalBox(for: page, index: index)
            let offset = box.height > 0 ? Double((box.maxY - union.maxY) / box.height) : 0
            let visible = (observedScrollView?.bounds.height ?? pdfView.bounds.height)
            scroll(to: page, index: index, offset: offset, animated: false, topMargin: max(24, visible * 0.25))
        }
        annotationLayer.flash(annotation.id)
    }

    func search(_ query: String) async -> [ReaderSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        guard !trimmed.isEmpty, document != nil else {
            clearSearch()
            return []
        }
        let worker = searchWorker
        let token = worker.nextSearchToken()
        let task = Task { await worker.search(trimmed, token: token, maxResults: 2000) }
        searchTask = task
        let matches = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        guard !Task.isCancelled, worker.isCurrentSearch(token) else { return [] }
        var byPage: [Int: [(id: Int, range: NSRange)]] = [:]
        var results: [ReaderSearchResult] = []
        results.reserveCapacity(matches.count)
        for (i, match) in matches.enumerated() {
            byPage[match.pageIndex, default: []].append((i, NSRange(location: match.location, length: match.length)))
            results.append(ReaderSearchResult(
                id: i,
                locator: makeLocator(index: match.pageIndex, offset: match.offset, textOffset: match.location),
                matchIndex: i,
                snippetBefore: match.snippetBefore,
                match: match.match,
                snippetAfter: match.snippetAfter,
                sectionTitle: chapterTitle(forPage: match.pageIndex),
                pageLabel: pageNumbering.label(forIndex: match.pageIndex) ?? String(match.pageIndex + 1)))
        }
        searchMatchesByPage = byPage
        searchResults = results
        return results
    }

    func show(_ result: ReaderSearchResult) {
        guard let document else { return }
        let pageIndex = result.locator.index
        guard let page = document.page(at: pageIndex) else { return }
        var entries = searchMatchesByPage[pageIndex] ?? []
        if !entries.contains(where: { $0.id == result.id }), let offset = result.locator.textOffset {
            entries.append((result.id, NSRange(location: offset, length: (result.match as NSString).length)))
        }
        let others = searchColor(current: false)
        let currentColor = searchColor(current: true)
        var selections: [PDFSelection] = []
        var current: PDFSelection?
        let characterCount = page.numberOfCharacters
        for entry in entries {
            guard entry.range.location != NSNotFound, entry.range.length > 0, entry.range.location + entry.range.length <= characterCount, let selection = page.selection(for: entry.range) else { continue }
            if entry.id == result.id {
                selection.color = currentColor
                current = selection
            } else {
                selection.color = others
                selections.append(selection)
            }
        }
        if let current { selections.append(current) }
        searchSelections = selections
        currentSearchSelection = current
        refreshHighlights()
        if let current {
            ensureVisible(current, on: page, animated: false)
            if layout.isPaged, pdfView.currentPage != page { pdfView.go(to: page) }
        } else {
            navigate(to: result.locator, animated: false)
        }
    }

    private func searchColor(current: Bool) -> UIColor {
        let base = current ? HighlightColor.orange.rgb : HighlightColor.yellow.rgb
        return schemeStyle.documentColor(UIColor(red: base.red, green: base.green, blue: base.blue, alpha: current ? 0.6 : 0.32))
    }

    private var speechColor: UIColor {
        schemeStyle.documentColor(UIColor(red: 0.25, green: 0.72, blue: 0.84, alpha: 0.32))
    }

    func recolorTransientSelections() {
        let others = searchColor(current: false)
        let current = searchColor(current: true)
        for selection in searchSelections {
            selection.color = selection === currentSearchSelection ? current : others
        }
        speechSelection?.color = speechColor
        clearHoverPreview()
        refreshHighlights()
    }

    func clearSearch() {
        searchTask?.cancel()
        _ = searchWorker.nextSearchToken()
        searchResults = []
        searchMatchesByPage = [:]
        currentSearchSelection = nil
        if !searchSelections.isEmpty {
            searchSelections = []
            refreshHighlights()
        }
    }

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment] {
        guard let document, pageCount > 0, maxCount > 0 else { return [] }
        let startIndex: Int
        let textOffset: Int
        if let locator {
            startIndex = max(0, min(pageCount - 1, locator.index))
            textOffset = locator.textOffset ?? firstCharacterOffset(in: document, page: startIndex, fraction: locator.offset)
        } else {
            let probe = probeLocation()
            startIndex = probe.index
            textOffset = firstCharacterOffset(in: document, page: probe.index, fraction: probe.offset)
        }
        let sentences = await searchWorker.sentences(fromPage: startIndex, textOffset: textOffset, maxCount: maxCount)
        return sentences.map { sentence in
            SpeechSegment(
                id: sentence.pageIndex * 100_000 + sentence.ordinal,
                text: sentence.text,
                locator: makeLocator(index: sentence.pageIndex, offset: sentence.offset, textOffset: sentence.start),
                anchor: TextAnchor(index: sentence.pageIndex, start: sentence.start, end: sentence.end),
                language: sentence.language)
        }
    }

    private func firstCharacterOffset(in document: PDFDocument, page index: Int, fraction: Double) -> Int {
        guard fraction > 0.001, let page = document.page(at: index) else { return 0 }
        let box = originalBox(for: page, index: index)
        let y = box.maxY - CGFloat(fraction) * box.height
        guard let selection = page.selection(from: CGPoint(x: box.minX, y: y), to: CGPoint(x: box.maxX, y: box.minY)) else { return 0 }
        let range = selection.range(at: 0, on: page)
        return range.location == NSNotFound ? 0 : range.location
    }

    func highlightSpeech(_ segment: SpeechSegment?) {
        guard let segment, let anchor = segment.anchor, let document, anchor.index >= 0, anchor.index < document.pageCount, anchor.end > anchor.start, let page = document.page(at: anchor.index) else {
            if speechSelection != nil {
                speechSelection = nil
                refreshHighlights()
            }
            return
        }
        let length = page.numberOfCharacters
        let start = min(anchor.start, length)
        let end = min(anchor.end, length)
        guard end > start, let selection = page.selection(for: NSRange(location: start, length: end - start)) else {
            speechSelection = nil
            refreshHighlights()
            navigate(to: segment.locator, animated: true)
            return
        }
        selection.color = speechColor
        speechSelection = selection
        refreshHighlights()
        ensureVisible(selection, on: page, animated: true)
    }

    func thumbnail(forPage index: Int, maxSize: CGSize) async -> UIImage? {
        guard index >= 0, index < pageCount, maxSize.width >= 1, maxSize.height >= 1 else { return nil }
        let key = "\(index)-\(Int(maxSize.width))x\(Int(maxSize.height))" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let box = await renderWorker.thumbnail(at: index, maxSize: maxSize) else { return nil }
        let image = box.value
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
        thumbnailCache.setObject(image, forKey: key, cost: cost)
        return image
    }

    func exportAnnotatedCopy() async -> URL? {
        guard document != nil else { return nil }
        markup.flushDrawings()
        let drawings = await markup.flattenedDrawings()
        let annotations = host?.annotations ?? annotationLayer.currentAnnotations
        let title = book.title.isEmpty ? Book.titleFromFileName(book.fileName) : book.title
        return await PDFReaderExporter.export(source: url, password: password, title: title, annotations: annotations, drawings: drawings)
    }
}
