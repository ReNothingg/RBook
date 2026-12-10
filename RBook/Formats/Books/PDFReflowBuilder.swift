import Foundation
import PDFKit
import CoreGraphics
import CoreText

nonisolated enum PDFReflowBuilder {
    @concurrent static func makeDocumentAsync(from url: URL) async throws -> ReflowableDocument {
        try Task.checkCancellation()
        let document = try makeDocument(from: url)
        try Task.checkCancellation()
        return document
    }

    static func makeDocument(from url: URL) throws -> ReflowableDocument {
        try BooksExtraction.ensureReadable(url)
        guard let document = PDFDocument(url: url) else {
            throw DocumentError.corrupted(String(localized: "The PDF cannot be read."))
        }
        if document.isLocked && !document.unlock(withPassword: "") {
            throw DocumentError.encrypted
        }
        let count = document.pageCount
        guard count > 0 else {
            throw DocumentError.corrupted(String(localized: "The PDF has no pages."))
        }
        let metadata = BooksPDFMetadata.read(document, fileName: url.lastPathComponent, unlocked: true)
        let toc = outlineTOC(document)
        var titles = [String?](repeating: nil, count: count)
        let ordered = toc.sorted { $0.index == $1.index ? $0.id < $1.id : $0.index < $1.index }
        var cursor = 0
        var current: String?
        for page in 0..<count {
            while cursor < ordered.count && ordered[cursor].index <= page {
                current = ordered[cursor].title
                cursor += 1
            }
            titles[page] = current
        }
        let chapters = (0..<count).map { ReflowChapter(index: $0, href: "page-\($0).html", title: titles[$0], isLinear: true) }
        let provider = BooksPDFReflowProvider(document: document, pageCount: count, language: metadata.language)
        return ReflowableDocument(
            metadata: metadata,
            chapters: chapters,
            toc: toc,
            resources: provider,
            extraCSS: extraCSS,
            isRightToLeft: false,
            language: metadata.language
        )
    }

    static func outlineTOC(_ document: PDFDocument) -> [TOCEntry] {
        guard let root = document.outlineRoot else { return [] }
        let pageCount = document.pageCount
        var entries: [TOCEntry] = []
        func walk(_ node: PDFOutline, level: Int, depth: Int) {
            guard depth < 32, entries.count < 20_000 else { return }
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                let title = BooksText.collapse(child.label ?? "")
                var pageIndex: Int?
                if let page = child.destination?.page {
                    pageIndex = document.index(for: page)
                } else if let action = child.action as? PDFActionGoTo, let page = action.destination.page {
                    pageIndex = document.index(for: page)
                }
                var added = false
                if let pageIndex, pageIndex >= 0, pageIndex < pageCount, !title.isEmpty {
                    entries.append(TOCEntry(id: entries.count, title: title, level: level, index: pageIndex))
                    added = true
                }
                walk(child, level: added ? level + 1 : level, depth: depth + 1)
            }
        }
        walk(root, level: 0, depth: 0)
        return entries
    }

    static let extraCSS = """
    .pdf-page { margin: 0; padding: 0; }
    .pdf-page-image { margin: 0; padding: 0; text-align: center; text-indent: 0; }
    .pdf-page-image img { max-width: 100%; max-height: 96vh; height: auto; object-fit: contain; }
    .pdf-heading { text-indent: 0; line-height: 1.25; margin: 1em 0 0.6em; hyphens: manual; -webkit-hyphens: manual; }
    h2.pdf-heading { font-size: 1.4em; }
    h3.pdf-heading { font-size: 1.2em; }
    h4.pdf-heading { font-size: 1.05em; }
    .pdf-list-item { text-indent: 0; }
    """
}

nonisolated final class BooksPDFReflowProvider: ResourceProvider, @unchecked Sendable {
    private let document: PDFDocument
    private let pageCount: Int
    private let language: String?
    private let lock = NSLock()
    private let cache = NSCache<NSString, NSData>()
    private var bodySize: CGFloat?
    private var bodySizeComputed = false

    init(document: PDFDocument, pageCount: Int, language: String?) {
        self.document = document
        self.pageCount = pageCount
        self.language = language
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    private func parse(_ path: String) -> (index: Int, ext: String)? {
        let name = (ZipPath.normalize(path) as NSString).lastPathComponent.lowercased()
        guard name.hasPrefix("page-") else { return nil }
        let rest = String(name.dropFirst(5)) as NSString
        let ext = rest.pathExtension
        guard let index = Int(rest.deletingPathExtension), index >= 0, index < pageCount else { return nil }
        return (index, ext)
    }

    func data(at path: String) -> Data? {
        guard let (index, ext) = parse(path), ext == "html" || ext == "jpg" else { return nil }
        let key = "\(index).\(ext)" as NSString
        if let cached = cache.object(forKey: key) { return cached as Data }
        let produced: Data?
        if ext == "html" {
            produced = html(for: index)
        } else {
            produced = image(for: index)
        }
        if let produced { cache.setObject(produced as NSData, forKey: key, cost: produced.count) }
        return produced
    }

    func mimeType(at path: String) -> String {
        guard let (_, ext) = parse(path) else { return MimeTypes.mimeType(forPath: path) }
        return ext == "jpg" ? "image/jpeg" : "text/html"
    }

    private func html(for index: Int) -> Data? {
        lock.lock()
        if !bodySizeComputed {
            bodySize = BooksPDFTextReconstructor.documentBodySize(document, pageCount: pageCount)
            bodySizeComputed = true
        }
        let blocks: [BooksPDFBlock]
        if let page = document.page(at: index) {
            blocks = BooksPDFTextReconstructor.blocks(for: page, documentBodySize: bodySize)
        } else {
            blocks = []
        }
        lock.unlock()
        let pageLabel = String(localized: "Page \(index + 1)")
        var body = "<section class=\"pdf-page\" id=\"pdf-page-\(index + 1)\" data-page=\"\(index + 1)\">"
        if blocks.isEmpty {
            body += "<figure class=\"pdf-page-image\"><img src=\"page-\(index).jpg\" alt=\"\(BooksText.escape(pageLabel))\"/></figure>"
        } else {
            for block in blocks {
                let text = BooksText.escape(block.text)
                switch block.kind {
                case .heading(let level):
                    body += "<h\(level) class=\"pdf-heading\">\(text)</h\(level)>"
                case .paragraph:
                    body += "<p>\(text)</p>"
                case .listItem:
                    body += "<p class=\"pdf-list-item\">\(text)</p>"
                }
            }
        }
        body += "</section>"
        return Data(BooksText.htmlDocument(title: pageLabel, language: language, body: body).utf8)
    }

    private func image(for index: Int) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard let page = document.page(at: index),
              let image = BooksPDFRender.render(page: page, fitting: CGSize(width: 1600, height: 2200)) else { return nil }
        return ImageDownscaler.jpegData(from: image, quality: 0.82)
    }
}

nonisolated enum BooksPDFBlockKind: Sendable, Equatable {
    case heading(Int)
    case paragraph
    case listItem
}

nonisolated struct BooksPDFBlock: Sendable {
    var kind: BooksPDFBlockKind
    var text: String
}

nonisolated struct BooksPDFLine: Sendable {
    var text: String
    var rect: CGRect
    var fontSize: CGFloat
    var bold: Bool
}

nonisolated enum BooksPDFTextReconstructor {
    static let fontKey = NSAttributedString.Key("NSFont")
    static let terminalPunctuation: Set<Character> = [".", "!", "?", ":", ";", "…", "»", "\"", "”", "’", ")", "]", "。", "！", "？"]

    static func lines(for page: PDFPage) -> [BooksPDFLine] {
        let box = page.bounds(for: .cropBox)
        let rotation = ((page.rotation % 360) + 360) % 360
        if let attributed = page.attributedString, attributed.length > 0 {
            let ns = attributed.string as NSString
            var result: [BooksPDFLine] = []
            ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, range, _, _ in
                guard range.length > 0 else { return }
                let raw = ns.substring(with: range)
                let text = cleanLine(raw)
                guard !text.isEmpty else { return }
                let rect = lineRect(page: page, range: range, box: box, rotation: rotation)
                let (size, bold) = fontInfo(attributed, range: range)
                result.append(BooksPDFLine(text: text, rect: rect, fontSize: size, bold: bold))
            }
            return result
        }
        guard let string = page.string, !string.isEmpty else { return [] }
        return string.components(separatedBy: .newlines).compactMap { raw in
            let text = cleanLine(raw)
            return text.isEmpty ? nil : BooksPDFLine(text: text, rect: .null, fontSize: 0, bold: false)
        }
    }

    static func cleanLine(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0xFB00: out += "ff"
            case 0xFB01: out += "fi"
            case 0xFB02: out += "fl"
            case 0xFB03: out += "ffi"
            case 0xFB04: out += "ffl"
            case 0xFB05, 0xFB06: out += "st"
            case 0x00A0, 0x2007, 0x202F: out += " "
            case 0x0009: out += " "
            case 0..<0x20, 0x7F, 0xFFFE, 0xFFFF:
                continue
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func lineRect(page: PDFPage, range: NSRange, box: CGRect, rotation: Int) -> CGRect {
        guard let selection = page.selection(for: range) else { return .null }
        let r = selection.bounds(for: page)
        guard !r.isNull, r.minX.isFinite, r.minY.isFinite, r.width.isFinite, r.height.isFinite, r.width > 0 || r.height > 0 else { return .null }
        return displayRect(r, box: box, rotation: rotation)
    }

    private static func displayRect(_ r: CGRect, box: CGRect, rotation: Int) -> CGRect {
        func map(_ p: CGPoint) -> CGPoint {
            switch rotation {
            case 90: return CGPoint(x: p.y - box.minY, y: box.maxX - p.x)
            case 180: return CGPoint(x: box.maxX - p.x, y: box.maxY - p.y)
            case 270: return CGPoint(x: box.maxY - p.y, y: p.x - box.minX)
            default: return CGPoint(x: p.x - box.minX, y: p.y - box.minY)
            }
        }
        let a = map(CGPoint(x: r.minX, y: r.minY))
        let b = map(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private static func fontInfo(_ attributed: NSAttributedString, range: NSRange) -> (CGFloat, Bool) {
        var weights: [Int: Int] = [:]
        var boldCount = 0
        var total = 0
        attributed.enumerateAttribute(fontKey, in: range, options: []) { value, r, _ in
            guard let value else { return }
            let object = value as AnyObject
            guard CFGetTypeID(object) == CTFontGetTypeID() else { return }
            let font = unsafeDowncast(object, to: CTFont.self)
            let size = CTFontGetSize(font)
            guard size.isFinite, size > 0 else { return }
            let key = Int((size * 2).rounded())
            weights[key, default: 0] += r.length
            total += r.length
            let traits = CTFontGetSymbolicTraits(font)
            let name = (CTFontCopyPostScriptName(font) as String).lowercased()
            if traits.contains(.traitBold) || name.contains("bold") || name.contains("black") || name.contains("heavy") || name.contains("semibold") {
                boldCount += r.length
            }
        }
        guard let dominant = weights.max(by: { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }) else { return (0, false) }
        return (CGFloat(dominant.key) / 2, total > 0 && boldCount * 10 >= total * 8)
    }

    static func fontSizeWeights(for page: PDFPage) -> [CGFloat: Int] {
        guard let attributed = page.attributedString, attributed.length > 0 else { return [:] }
        var weights: [CGFloat: Int] = [:]
        attributed.enumerateAttribute(fontKey, in: NSRange(location: 0, length: attributed.length), options: []) { value, r, _ in
            guard let value else { return }
            let object = value as AnyObject
            guard CFGetTypeID(object) == CTFontGetTypeID() else { return }
            let size = CTFontGetSize(unsafeDowncast(object, to: CTFont.self))
            guard size.isFinite, size > 0 else { return }
            weights[(size * 2).rounded() / 2, default: 0] += r.length
        }
        return weights
    }

    static func documentBodySize(_ document: PDFDocument, pageCount: Int) -> CGFloat? {
        guard pageCount > 0 else { return nil }
        let samples = min(pageCount, 9)
        var total: [CGFloat: Int] = [:]
        var visited = Set<Int>()
        for i in 0..<samples {
            let index = samples == 1 ? 0 : Int((Double(i) / Double(samples - 1) * Double(pageCount - 1)).rounded())
            guard visited.insert(index).inserted, let page = document.page(at: index) else { continue }
            for (size, count) in fontSizeWeights(for: page) { total[size, default: 0] += count }
        }
        guard let best = total.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }), best.value >= 200 else { return nil }
        return best.key
    }

    static func blocks(for page: PDFPage, documentBodySize: CGFloat? = nil) -> [BooksPDFBlock] {
        var lines = lines(for: page)
        guard !lines.isEmpty else { return [] }
        if let first = lines.first, isPageNumber(first.text) { lines.removeFirst() }
        if let last = lines.last, isPageNumber(last.text) { lines.removeLast() }
        guard !lines.isEmpty else { return [] }

        let geometryCount = lines.filter { !$0.rect.isNull }.count
        let hasGeometry = geometryCount > 0 && geometryCount * 5 >= lines.count * 4
        var sizeWeights: [CGFloat: Int] = [:]
        for line in lines where line.fontSize > 0 { sizeWeights[line.fontSize, default: 0] += line.text.count }
        let pageBodySize = sizeWeights.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? 0
        let bodySize = documentBodySize ?? pageBodySize
        let bodyLines = lines.filter { bodySize == 0 || abs($0.fontSize - bodySize) < 0.75 }
        let bodyBold = !bodyLines.isEmpty && bodyLines.filter(\.bold).count * 2 > bodyLines.count

        var leftMargin: CGFloat = 0
        var rightMargin: CGFloat = 0
        var lineStep: CGFloat = max(bodySize, 10) * 1.2
        if hasGeometry {
            let measured = bodyLines.filter { !$0.rect.isNull }
            let lefts = measured.map(\.rect.minX).sorted()
            let rights = measured.map(\.rect.maxX).sorted()
            leftMargin = percentile(lefts, 0.1) ?? 0
            rightMargin = percentile(rights, 0.9) ?? 0
            var steps: [CGFloat] = []
            for i in 1..<max(lines.count, 1) {
                let a = lines[i - 1]
                let b = lines[i]
                guard !a.rect.isNull, !b.rect.isNull, abs(a.fontSize - b.fontSize) < 0.75 else { continue }
                let step = a.rect.minY - b.rect.minY
                let size = max(a.fontSize, 4)
                if step > size * 0.5 && step < size * 3 { steps.append(step) }
            }
            if let median = percentile(steps.sorted(), 0.5) { lineStep = median }
        }
        let averageLength = bodyLines.isEmpty ? 0 : bodyLines.map(\.text.count).reduce(0, +) / bodyLines.count
        let columnWidth = rightMargin - leftMargin

        func headingLevel(_ line: BooksPDFLine, previous: BooksPDFLine?, next: BooksPDFLine?) -> Int? {
            guard bodySize > 0, line.fontSize > 0, line.text.count <= 160 else { return nil }
            let ratio = line.fontSize / bodySize
            if ratio >= 1.6 { return 2 }
            if ratio >= 1.3 { return 3 }
            if ratio >= 1.15 && line.text.count <= 120 { return 4 }
            if line.bold && !bodyBold && hasGeometry && !line.rect.isNull && line.text.count <= 80, let last = line.text.last, !terminalPunctuation.contains(last) || last == ":" {
                let gapBefore = previous.flatMap { $0.rect.isNull ? nil : $0.rect.minY - line.rect.minY } ?? .greatestFiniteMagnitude
                let gapAfter = next.flatMap { $0.rect.isNull ? nil : line.rect.minY - $0.rect.minY } ?? .greatestFiniteMagnitude
                if gapBefore > lineStep * 1.3 && gapAfter > lineStep * 1.1 && (next?.bold ?? false) == false { return 4 }
            }
            return nil
        }

        func endsSentence(_ text: String) -> Bool {
            guard let last = text.last else { return false }
            return terminalPunctuation.contains(last)
        }

        func shouldBreak(_ prev: BooksPDFLine, _ cur: BooksPDFLine) -> Bool {
            if isListMarker(cur.text) { return true }
            if let f = cur.text.first, f == "—" || f == "–", endsSentence(prev.text) { return true }
            let size = max(bodySize, max(prev.fontSize, 6))
            if prev.fontSize > 0, cur.fontSize > 0, abs(cur.fontSize - prev.fontSize) > max(1.0, size * 0.12) { return true }
            guard hasGeometry, !prev.rect.isNull, !cur.rect.isNull else {
                return endsSentence(prev.text) && averageLength > 0 && prev.text.count * 10 < averageLength * 7
            }
            let step = prev.rect.minY - cur.rect.minY
            if step < -size * 0.5 { return endsSentence(prev.text) }
            if step > lineStep * 1.5 + 0.5 { return true }
            let indent = cur.rect.minX - leftMargin
            let prevIndent = prev.rect.minX - leftMargin
            if indent > size * 0.9 && columnWidth > 0 && indent < columnWidth * 0.5 && prevIndent < size * 0.5 { return true }
            if columnWidth > 0, prev.rect.maxX < rightMargin - max(size * 2.5, columnWidth * 0.12), endsSentence(prev.text) { return true }
            return false
        }

        var blocks: [BooksPDFBlock] = []
        var currentKind: BooksPDFBlockKind?
        var currentText = ""
        var previous: BooksPDFLine?

        func flush() {
            if let kind = currentKind {
                let text = BooksText.collapse(currentText)
                if !text.isEmpty { blocks.append(BooksPDFBlock(kind: kind, text: text)) }
            }
            currentKind = nil
            currentText = ""
        }

        for (i, line) in lines.enumerated() {
            let next = i + 1 < lines.count ? lines[i + 1] : nil
            if let level = headingLevel(line, previous: previous, next: next) {
                if case .heading(let currentLevel) = currentKind, currentLevel == level, let prev = previous,
                   !hasGeometry || prev.rect.isNull || line.rect.isNull || (prev.rect.minY - line.rect.minY) < lineStep * 2.2 {
                    currentText = join(currentText, line.text)
                } else {
                    flush()
                    currentKind = .heading(level)
                    currentText = line.text
                }
                previous = line
                continue
            }
            var continuesText = currentKind != nil
            if case .heading = currentKind { continuesText = false }
            if continuesText, let prev = previous, !shouldBreak(prev, line) {
                currentText = join(currentText, line.text)
            } else {
                flush()
                currentKind = isListMarker(line.text) ? .listItem : .paragraph
                currentText = line.text
            }
            previous = line
        }
        flush()
        return blocks
    }

    static func join(_ left: String, _ right: String) -> String {
        var a = left
        while let last = a.last, last == " " { a.removeLast() }
        let b = right.drop { $0 == " " }
        guard let last = a.last, let first = b.first else { return a + b }
        if last == "\u{00AD}" {
            a.removeLast()
            return a + b
        }
        if last == "-" || last == "\u{2010}" {
            let beforeIndex = a.index(before: a.endIndex)
            if beforeIndex > a.startIndex {
                let before = a[a.index(before: beforeIndex)]
                if before.isLetter && first.isLowercase {
                    a.removeLast()
                    return a + b
                }
                if before.isLetter && first.isLetter {
                    return a + b
                }
            }
        }
        if isCJK(last) && isCJK(first) { return a + b }
        return a + " " + b
    }

    private static func isCJK(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x3000...0x30FF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xAC00...0xD7AF).contains(v) || (0xFF00...0xFFEF).contains(v)
    }

    static func isPageNumber(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 24 else { return false }
        if t.range(of: "^[\\s\\-–—|·•]*(page|p\\.|стр\\.?|страница|seite|página|page n°)?\\s*\\d{1,4}(\\s*(/|of|из|von|de)\\s*\\d{1,4})?[\\s\\-–—|·•]*$", options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return t.range(of: "^[\\s\\-–—]*[ivxlcdm]{1,7}[\\s\\-–—]*$", options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func isListMarker(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        if "•◦▪▫●○■□➢►*·".contains(first) && text.count > 2 { return true }
        return text.range(of: "^(\\d{1,3}|[a-zA-Z])[.)]\\s+\\S", options: .regularExpression) != nil
    }

    private static func percentile(_ sorted: [CGFloat], _ p: Double) -> CGFloat? {
        guard !sorted.isEmpty else { return nil }
        let index = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[index]
    }
}
