import Foundation
import UIKit
import PDFKit
import ImageIO

nonisolated final class PDFReaderInkStampAnnotation: PDFAnnotation {
    private let pngData: Data

    init(bounds: CGRect, pngData: Data) {
        self.pngData = pngData
        super.init(bounds: bounds, forType: .stamp, withProperties: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}

nonisolated enum PDFReaderExporter {
    @concurrent static func export(source: URL, password: String?, title: String, annotations: [Annotation], drawings: [PDFReaderFlattenedDrawing]) async -> URL? {
        let fileManager = FileManager.default
        let directory = FileLocations.cache
        let destination = directory.appendingPathComponent("\(sanitize(title)) (annotated).pdf")
        let temporary = directory.appendingPathComponent("export-\(UUID().uuidString).pdf")
        defer { try? fileManager.removeItem(at: temporary) }

        var workingURL = source
        if !drawings.isEmpty, burnDrawings(source: source, password: password, drawings: drawings, to: temporary) {
            workingURL = temporary
        }
        guard !Task.isCancelled, let output = open(workingURL, password: password) else { return nil }
        if workingURL != source, let original = open(source, password: password) {
            transferAnnotations(from: original, to: output)
        }
        addAnnotations(annotations, to: output)
        guard !Task.isCancelled else { return nil }
        try? fileManager.removeItem(at: destination)
        var options: [PDFDocumentWriteOption: Any] = [:]
        if let password, !password.isEmpty {
            options[.userPasswordOption] = password
            options[.ownerPasswordOption] = password
        }
        guard output.write(to: destination, withOptions: options) else { return nil }
        return destination
    }

    static func sanitize(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let cleaned = title.components(separatedBy: forbidden).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = String(cleaned.prefix(120))
        return trimmed.isEmpty ? String(localized: "Document") : trimmed
    }

    static func open(_ url: URL, password: String?) -> PDFDocument? {
        guard let document = PDFDocument(url: url) else { return nil }
        if document.isLocked {
            guard let password, document.unlock(withPassword: password) else { return nil }
        }
        return document
    }

    static func burnDrawings(source: URL, password: String?, drawings: [PDFReaderFlattenedDrawing], to url: URL) -> Bool {
        guard let document = open(source, password: password) else { return false }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            for annotation in page.annotations { page.removeAnnotation(annotation) }
        }
        var added = false
        for drawing in drawings {
            guard drawing.pageIndex >= 0, drawing.pageIndex < document.pageCount, let page = document.page(at: drawing.pageIndex) else { continue }
            let box = page.bounds(for: .cropBox)
            let r = drawing.rect
            let rect = CGRect(x: box.minX + r.minX, y: box.maxY - r.maxY, width: r.width, height: r.height)
            guard rect.width > 0, rect.height > 0 else { continue }
            page.addAnnotation(PDFReaderInkStampAnnotation(bounds: rect, pngData: drawing.pngData))
            added = true
        }
        guard added else { return false }
        return document.write(to: url, withOptions: [.burnInAnnotationsOption: true])
    }

    static func transferAnnotations(from original: PDFDocument, to output: PDFDocument) {
        let count = min(original.pageCount, output.pageCount)
        for index in 0..<count {
            guard let source = original.page(at: index), let target = output.page(at: index) else { continue }
            let list = source.annotations
            guard !list.isEmpty else { continue }
            for annotation in list {
                if let goTo = annotation.action as? PDFActionGoTo, let mapped = remap(goTo.destination, from: original, to: output) {
                    annotation.action = PDFActionGoTo(destination: mapped)
                }
                if let destination = annotation.destination, let mapped = remap(destination, from: original, to: output) {
                    annotation.destination = mapped
                }
                source.removeAnnotation(annotation)
                target.addAnnotation(annotation)
            }
        }
    }

    private static func remap(_ destination: PDFDestination, from original: PDFDocument, to output: PDFDocument) -> PDFDestination? {
        guard let page = destination.page else { return nil }
        let index = original.index(for: page)
        guard index != NSNotFound, let mappedPage = output.page(at: index) else { return nil }
        let mapped = PDFDestination(page: mappedPage, at: destination.point)
        mapped.zoom = destination.zoom
        return mapped
    }

    static func addAnnotations(_ annotations: [Annotation], to document: PDFDocument) {
        for annotation in annotations {
            guard annotation.anchor.index >= 0, annotation.anchor.index < document.pageCount, let page = document.page(at: annotation.anchor.index) else { continue }
            let rects = PDFReaderAnnotationFactory.rects(for: annotation, on: page)
            guard !rects.isEmpty else { continue }
            let union = rects.reduce(CGRect.null) { $0.union($1) }
            let c = annotation.color.rgb
            let type: PDFAnnotationSubtype
            switch annotation.style {
            case .highlight: type = .highlight
            case .underline: type = .underline
            case .strikethrough: type = .strikeOut
            }
            let mark = PDFAnnotation(bounds: union, forType: type, withProperties: nil)
            mark.color = UIColor(red: c.red, green: c.green, blue: c.blue, alpha: annotation.style == .highlight ? 0.45 : 1)
            var quads: [NSValue] = []
            for rect in rects {
                let x0 = rect.minX - union.minX
                let x1 = rect.maxX - union.minX
                let y0 = rect.minY - union.minY
                let y1 = rect.maxY - union.minY
                quads.append(NSValue(cgPoint: CGPoint(x: x0, y: y1)))
                quads.append(NSValue(cgPoint: CGPoint(x: x1, y: y1)))
                quads.append(NSValue(cgPoint: CGPoint(x: x0, y: y0)))
                quads.append(NSValue(cgPoint: CGPoint(x: x1, y: y0)))
            }
            mark.quadrilateralPoints = quads
            mark.modificationDate = annotation.modifiedAt
            if annotation.hasNote { mark.contents = annotation.note }
            page.addAnnotation(mark)
            if annotation.hasNote, let first = rects.first {
                let icon = PDFReaderAnnotationFactory.noteIcon(near: first, in: page.bounds(for: .cropBox), color: UIColor(red: c.red, green: c.green, blue: c.blue, alpha: 1), contents: annotation.note)
                icon.modificationDate = annotation.modifiedAt
                page.addAnnotation(icon)
            }
        }
    }
}
