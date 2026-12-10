import Foundation

nonisolated enum DocsTXTParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.txt]

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentError.notFound }
        return BookMetadata()
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let data = try DocsFile.read(url)
        let detection = DocsTextEncoding.detect(data)
        let bytes = DocsTextEncoding.utf8Bytes(data, detection: detection)
        var meta = BookMetadata()
        meta.language = DocsLanguage.detect(String(decoding: bytes.prefix(12_000), as: UTF8.self))
        return .reflowable(DocsPlainText.makeDocument(utf8: bytes, metadata: meta))
    }
}

nonisolated enum DocsTXTKind: UInt8, Sendable {
    case paragraph = 0
    case part = 1
    case chapter = 2
    case scene = 3
}

nonisolated struct DocsTXTBlock: Sendable {
    var start: UInt32
    var end: UInt32
    var kind: DocsTXTKind
}

nonisolated struct DocsTXTChapter: Sendable {
    var firstBlock: Int
    var endBlock: Int
    var title: String?
}

nonisolated final class DocsPlainTextProvider: ResourceProvider, @unchecked Sendable {
    static let prefix = "txt/chapter-"
    let bytes: [UInt8]
    let blocks: [DocsTXTBlock]
    let chapters: [DocsTXTChapter]
    let language: String?
    let bookTitle: String?
    private let cache = NSCache<NSNumber, NSData>()

    init(bytes: [UInt8], blocks: [DocsTXTBlock], chapters: [DocsTXTChapter], language: String?, bookTitle: String?) {
        self.bytes = bytes
        self.blocks = blocks
        self.chapters = chapters
        self.language = language
        self.bookTitle = bookTitle
        cache.countLimit = 24
    }

    static func href(_ index: Int) -> String {
        String(format: "%@%04d.html", prefix, index + 1)
    }

    func data(at path: String) -> Data? {
        let n = ZipPath.normalize(path)
        guard n.hasPrefix(DocsPlainTextProvider.prefix), n.hasSuffix(".html") else { return nil }
        let numberPart = n.dropFirst(DocsPlainTextProvider.prefix.count).dropLast(5)
        guard let number = Int(numberPart), number >= 1, number <= chapters.count else { return nil }
        let key = NSNumber(value: number)
        if let hit = cache.object(forKey: key) { return hit as Data }
        let d = render(number - 1)
        cache.setObject(d as NSData, forKey: key)
        return d
    }

    func mimeType(at path: String) -> String { "text/html" }

    private func render(_ index: Int) -> Data {
        let ch = chapters[index]
        var out: [UInt8] = []
        var estimate = 512
        if ch.endBlock > ch.firstBlock {
            estimate += Int(blocks[ch.endBlock - 1].end) - Int(blocks[ch.firstBlock].start)
        }
        out.reserveCapacity(estimate + estimate / 8)
        let parts = DocsHTML.documentParts(title: ch.title ?? bookTitle, language: language)
        out.append(contentsOf: Array(parts.prefix.utf8))
        bytes.withUnsafeBufferPointer { p in
            for bi in ch.firstBlock..<ch.endBlock {
                DocsPlainText.renderBlock(blocks[bi], index: bi, p: p, into: &out)
            }
        }
        out.append(contentsOf: Array(parts.suffix.utf8))
        return Data(out)
    }
}

nonisolated enum DocsPlainText {
    enum Mode {
        case lines
        case blank
        case indent
        case unwrap
    }

    struct Line {
        var start: UInt32
        var end: UInt32
    }

    static func makeDocument(utf8 input: [UInt8], metadata: BookMetadata) -> ReflowableDocument {
        let limit = Int(UInt32.max) - 1
        let bytes = input.count > limit ? Array(input.prefix(limit)) : input
        let analysis = bytes.withUnsafeBufferPointer { analyze($0) }
        let blocks = analysis.blocks
        let chapters = makeChapters(blocks: blocks, titles: analysis.titles)
        var toc: [TOCEntry] = []
        let hasParts = blocks.contains { $0.kind == .part }
        let hasHeadings = blocks.contains { $0.kind == .part || $0.kind == .chapter }
        var chapterOfBlock: [Int: Int] = [:]
        for (ci, ch) in chapters.enumerated() {
            for bi in ch.firstBlock..<ch.endBlock where blocks[bi].kind != .paragraph {
                chapterOfBlock[bi] = ci
            }
        }
        for (bi, b) in blocks.enumerated() {
            guard let ci = chapterOfBlock[bi] else { continue }
            let fragment: String? = chapters[ci].firstBlock == bi ? nil : "t\(bi)"
            switch b.kind {
            case .part:
                toc.append(TOCEntry(id: toc.count, title: analysis.titles[bi] ?? "", level: 0, index: ci, fragment: fragment))
            case .chapter:
                toc.append(TOCEntry(id: toc.count, title: analysis.titles[bi] ?? "", level: hasParts ? 1 : 0, index: ci, fragment: fragment))
            case .scene where !hasHeadings:
                let snippet = bytes.withUnsafeBufferPointer { p in sceneSnippet(after: bi, blocks: blocks, p: p) }
                toc.append(TOCEntry(id: toc.count, title: snippet, level: 0, index: ci, fragment: fragment))
            default:
                break
            }
        }
        let provider = DocsPlainTextProvider(bytes: bytes, blocks: blocks, chapters: chapters, language: metadata.language, bookTitle: metadata.title)
        let reflowChapters = chapters.enumerated().map { ReflowChapter(index: $0.offset, href: DocsPlainTextProvider.href($0.offset), title: $0.element.title) }
        let css = DocsHTML.baseCSS + "\nh1,h2{text-align:center}\n"
        return ReflowableDocument(metadata: metadata, chapters: reflowChapters, toc: toc, resources: provider, extraCSS: css, isRightToLeft: DocsLanguage.isRightToLeft(metadata.language), language: metadata.language)
    }

    static func makeChapters(blocks: [DocsTXTBlock], titles: [Int: String]) -> [DocsTXTChapter] {
        guard !blocks.isEmpty else { return [DocsTXTChapter(firstBlock: 0, endBlock: 0, title: nil)] }
        let maxBytes = 60_000
        let minContent = 2_000
        var starts: [Int] = [0]
        var size = 0
        var content = 0
        for bi in blocks.indices {
            let b = blocks[bi]
            let bsize = Int(b.end) - Int(b.start)
            if bi > 0 {
                let isHeading = b.kind == .part || b.kind == .chapter
                if isHeading && content >= minContent {
                    starts.append(bi)
                    size = 0
                    content = 0
                } else if size + bsize > maxBytes && content > 0 {
                    var cut = bi
                    while cut - 1 > starts[starts.count - 1] && blocks[cut - 1].kind != .paragraph { cut -= 1 }
                    starts.append(cut)
                    size = 0
                    content = 0
                    for k in cut..<bi {
                        size += Int(blocks[k].end) - Int(blocks[k].start)
                    }
                }
            }
            size += bsize
            if b.kind == .paragraph { content += bsize }
        }
        var chapters: [DocsTXTChapter] = []
        for (i, s) in starts.enumerated() {
            let e = i + 1 < starts.count ? starts[i + 1] : blocks.count
            var title: String?
            for bi in s..<e where blocks[bi].kind == .part || blocks[bi].kind == .chapter {
                title = titles[bi]
                break
            }
            chapters.append(DocsTXTChapter(firstBlock: s, endBlock: e, title: title))
        }
        return chapters
    }

    struct Analysis {
        var blocks: [DocsTXTBlock]
        var titles: [Int: String]
    }

    @inline(__always) static func isSpace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0C || b == 0x0B || b == 0x00
    }

    static func splitLines(_ p: UnsafeBufferPointer<UInt8>) -> [Line] {
        var lines: [Line] = []
        lines.reserveCapacity(p.count / 40 + 16)
        let n = p.count
        var i = 0
        var start = 0
        while i < n {
            let b = p[i]
            if b == 0x0A {
                lines.append(Line(start: UInt32(start), end: UInt32(i)))
                i += 1
                start = i
            } else if b == 0x0D {
                lines.append(Line(start: UInt32(start), end: UInt32(i)))
                i += 1
                if i < n && p[i] == 0x0A { i += 1 }
                start = i
            } else if b == 0xE2 && i + 2 < n && p[i + 1] == 0x80 && (p[i + 2] == 0xA8 || p[i + 2] == 0xA9) {
                lines.append(Line(start: UInt32(start), end: UInt32(i)))
                i += 3
                start = i
            } else {
                i += 1
            }
        }
        if start < n { lines.append(Line(start: UInt32(start), end: UInt32(n))) }
        return lines
    }

    @inline(__always) static func trimmed(_ l: Line, _ p: UnsafeBufferPointer<UInt8>) -> (s: Int, e: Int, indent: Int) {
        var s = Int(l.start)
        var e = Int(l.end)
        var indent = 0
        while s < e {
            let b = p[s]
            if isSpace(b) {
                indent += b == 0x09 ? 4 : 1
                s += 1
            } else if b == 0xC2 && s + 1 < e && p[s + 1] == 0xA0 {
                indent += 1
                s += 2
            } else if b == 0xE3 && s + 2 < e && p[s + 1] == 0x80 && p[s + 2] == 0x80 {
                indent += 2
                s += 3
            } else if b == 0xEF && s + 2 < e && p[s + 1] == 0xBB && p[s + 2] == 0xBF {
                s += 3
            } else {
                break
            }
        }
        while e > s {
            let b = p[e - 1]
            if isSpace(b) {
                e -= 1
            } else if b == 0xA0 && e - 2 >= s && p[e - 2] == 0xC2 {
                e -= 2
            } else {
                break
            }
        }
        return (s, e, indent)
    }

    @inline(__always) static func charCount(_ p: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int) -> Int {
        var c = 0
        var i = s
        while i < e {
            if p[i] & 0xC0 != 0x80 { c += 1 }
            i += 1
        }
        return c
    }

    static func analyze(_ p: UnsafeBufferPointer<UInt8>) -> Analysis {
        let lines = splitLines(p)
        let count = lines.count
        var blank = [Bool](repeating: false, count: count)
        var lengths = [UInt16](repeating: 0, count: count)
        var indents = [UInt8](repeating: 0, count: count)
        var histogram = [Int](repeating: 0, count: 257)
        var nonEmpty = 0, blankCount = 0, indented = 0
        for (i, l) in lines.enumerated() {
            let t = trimmed(l, p)
            if t.s >= t.e {
                blank[i] = true
                blankCount += 1
                continue
            }
            let len = charCount(p, t.s, t.e)
            lengths[i] = UInt16(min(len, 65_000))
            indents[i] = UInt8(min(t.indent, 255))
            nonEmpty += 1
            histogram[min(len, 256)] += 1
            if t.indent > 0 { indented += 1 }
        }
        var width = 0
        var hardWrapped = false
        if nonEmpty >= 8 {
            var acc = 0
            let target = nonEmpty * 9 / 10
            var p90 = 0
            for len in 0...256 {
                acc += histogram[len]
                if acc >= target {
                    p90 = len
                    break
                }
            }
            if p90 >= 35 && p90 <= 130 {
                var full = 0, over = 0
                for len in 0...256 {
                    if len >= p90 - max(12, p90 / 6) && len <= p90 + 3 { full += histogram[len] }
                    if len > p90 + 8 { over += histogram[len] }
                }
                if full * 100 >= nonEmpty * 40 && over * 100 <= nonEmpty * 6 {
                    hardWrapped = true
                    width = p90
                }
            }
        }
        let indentRatio = nonEmpty > 0 ? Double(indented) / Double(nonEmpty) : 0
        let blankRatio = nonEmpty > 0 ? Double(blankCount) / Double(nonEmpty) : 0
        let mode: Mode
        if hardWrapped {
            if indentRatio >= 0.03 && indentRatio <= 0.9 {
                mode = .indent
            } else if blankRatio >= 0.08 {
                mode = .blank
            } else {
                mode = .unwrap
            }
        } else {
            mode = .lines
        }
        let fileHasBlanks = blankRatio >= 0.15
        let shortLimit = hardWrapped ? max(20, width * 3 / 4) : 90

        func lineString(_ i: Int) -> String {
            let t = trimmed(lines[i], p)
            return String(decoding: UnsafeBufferPointer(rebasing: p[t.s..<t.e]), as: UTF8.self)
        }

        func endsParagraph(_ i: Int) -> Bool {
            let t = trimmed(lines[i], p)
            guard t.e > t.s else { return true }
            let last = p[t.e - 1]
            if last == 0x2E || last == 0x21 || last == 0x3F || last == 0x3A || last == 0x22 || last == 0x29 { return true }
            if t.e - 2 >= t.s && p[t.e - 2] == 0xC2 && last == 0xBB { return true }
            if t.e - 3 >= t.s && p[t.e - 3] == 0xE2 && p[t.e - 2] == 0x80 && (last == 0xA6 || last == 0x9D) { return true }
            return false
        }

        func startsWithDash(_ i: Int) -> Bool {
            let t = trimmed(lines[i], p)
            guard t.e > t.s else { return false }
            if p[t.s] == 0x2D { return true }
            if t.s + 2 < t.e && p[t.s] == 0xE2 && p[t.s + 1] == 0x80 && (p[t.s + 2] == 0x94 || p[t.s + 2] == 0x93) { return true }
            return false
        }

        func startsNewParagraph(_ i: Int) -> Bool {
            switch mode {
            case .lines:
                return true
            case .blank:
                return false
            case .indent:
                if indents[i] > 0 { return true }
                if i > 0 && Int(lengths[i - 1]) < width * 6 / 10 && endsParagraph(i - 1) { return true }
                return false
            case .unwrap:
                if i > 0 && Int(lengths[i - 1]) < width * 8 / 10 { return true }
                if startsWithDash(i) && i > 0 && endsParagraph(i - 1) { return true }
                return false
            }
        }

        func weakContext(_ i: Int) -> Bool {
            let prevBlank = i == 0 || blank[i - 1]
            let nextBlank = i + 1 >= count || blank[i + 1]
            switch mode {
            case .lines:
                return fileHasBlanks ? (prevBlank && nextBlank) : true
            case .blank:
                return prevBlank && nextBlank
            case .indent, .unwrap:
                if prevBlank && nextBlank { return true }
                let nextStarts = i + 1 >= count || blank[i + 1] || indents[i + 1] > 0
                return Int(lengths[i]) < max(12, width / 2) && nextStarts
            }
        }

        var blocks: [DocsTXTBlock] = []
        blocks.reserveCapacity(nonEmpty / 2 + 8)
        var titles: [Int: String] = [:]
        var paraStart = -1
        var paraEnd = -1

        func appendParagraph(_ s: UInt32, _ e: UInt32) {
            var start = Int(s)
            let end = Int(e)
            let target = 16_384
            while end - start > target * 2 {
                let lower = start + target / 2
                var cut = -1
                var k = start + target
                while k > lower {
                    if p[k] == 0x20 && (p[k - 1] == 0x2E || p[k - 1] == 0x21 || p[k - 1] == 0x3F || p[k - 1] == 0x3B) {
                        cut = k
                        break
                    }
                    k -= 1
                }
                if cut < 0 {
                    k = start + target
                    while k > lower {
                        if p[k] == 0x20 || p[k] == 0x0A || p[k] == 0x0D {
                            cut = k
                            break
                        }
                        k -= 1
                    }
                }
                if cut < 0 {
                    cut = start + target
                    while cut < end && (p[cut] & 0xC0) == 0x80 { cut += 1 }
                }
                blocks.append(DocsTXTBlock(start: UInt32(start), end: UInt32(cut), kind: .paragraph))
                start = cut
            }
            blocks.append(DocsTXTBlock(start: UInt32(start), end: UInt32(end), kind: .paragraph))
        }

        func flush() {
            if paraStart >= 0 {
                appendParagraph(lines[paraStart].start, lines[paraEnd].end)
                paraStart = -1
            }
        }

        var i = 0
        while i < count {
            if blank[i] {
                flush()
                i += 1
                continue
            }
            let begins = paraStart < 0 || startsNewParagraph(i)
            if begins {
                let len = Int(lengths[i])
                if len <= 80 && len <= max(shortLimit, 30) {
                    let text = lineString(i)
                    if let kind = DocsTXTHeadings.classify(text, weakContextOK: weakContext(i)) {
                        flush()
                        var endLine = i
                        var title = DocsHTML.collapseWhitespace(text)
                        if kind.strong {
                            var j = i + 1
                            var skippedBlank = false
                            while j < count && blank[j] && j - i <= 2 {
                                j += 1
                                skippedBlank = true
                            }
                            if j < count && !blank[j] && (skippedBlank || mode != .lines || fileHasBlanks) {
                                let afterBlank = j + 1 >= count || blank[j + 1]
                                let sub = lineString(j)
                                if afterBlank && DocsTXTHeadings.isSubtitle(sub) && DocsTXTHeadings.classify(sub, weakContextOK: true) == nil {
                                    endLine = j
                                    let sep = title.last.map { ".:!?".contains($0) } == true ? " " : ". "
                                    title += sep + DocsHTML.collapseWhitespace(sub)
                                }
                            }
                        }
                        let bi = blocks.count
                        blocks.append(DocsTXTBlock(start: lines[i].start, end: lines[endLine].end, kind: kind.kind))
                        if kind.kind != .scene { titles[bi] = DocsHTML.plainTitle(title, limit: 120) }
                        i = endLine + 1
                        continue
                    }
                }
                flush()
                paraStart = i
            }
            paraEnd = i
            i += 1
        }
        flush()
        return Analysis(blocks: blocks, titles: titles)
    }

    static func sceneSnippet(after index: Int, blocks: [DocsTXTBlock], p: UnsafeBufferPointer<UInt8>) -> String {
        var k = index + 1
        while k < blocks.count && blocks[k].kind != .paragraph { k += 1 }
        guard k < blocks.count else { return "* * *" }
        let b = blocks[k]
        let end = min(Int(b.end), Int(b.start) + 400)
        var text = String(decoding: UnsafeBufferPointer(rebasing: p[Int(b.start)..<end]), as: UTF8.self)
        text = DocsHTML.collapseWhitespace(text)
        let words = text.split(separator: " ").prefix(7)
        let joined = words.joined(separator: " ")
        return joined.isEmpty ? "* * *" : joined + "\u{2026}"
    }

    static func appendEscaped(_ p: UnsafeBufferPointer<UInt8>, _ s: Int, _ e: Int, into out: inout [UInt8]) {
        var i = s
        while i < e {
            let b = p[i]
            switch b {
            case 0x26: out.append(contentsOf: [0x26, 0x61, 0x6D, 0x70, 0x3B])
            case 0x3C: out.append(contentsOf: [0x26, 0x6C, 0x74, 0x3B])
            case 0x3E: out.append(contentsOf: [0x26, 0x67, 0x74, 0x3B])
            case 0x09, 0x0B, 0x0C: out.append(0x20)
            case 0x00...0x1F: break
            case 0x7F: break
            default: out.append(b)
            }
            i += 1
        }
    }

    static func renderBlock(_ b: DocsTXTBlock, index: Int, p: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        let s = Int(b.start), e = min(Int(b.end), p.count)
        guard s <= e else { return }
        var lineRanges: [(Int, Int)] = []
        var ls = s
        var i = s
        while i < e {
            let c = p[i]
            if c == 0x0A || c == 0x0D {
                lineRanges.append((ls, i))
                if c == 0x0D && i + 1 < e && p[i + 1] == 0x0A { i += 1 }
                ls = i + 1
            } else if c == 0xE2 && i + 2 < e && p[i + 1] == 0x80 && (p[i + 2] == 0xA8 || p[i + 2] == 0xA9) {
                lineRanges.append((ls, i))
                i += 2
                ls = i + 1
            }
            i += 1
        }
        if ls < e { lineRanges.append((ls, e)) }
        switch b.kind {
        case .paragraph:
            out.append(contentsOf: Array("<p>".utf8))
            var first = true
            var joinTight = false
            for (a, z) in lineRanges {
                let t = trimmed(Line(start: UInt32(a), end: UInt32(z)), p)
                guard t.e > t.s else { continue }
                var end = t.e
                if !first && !joinTight { out.append(0x20) }
                joinTight = false
                if end - t.s >= 2 && p[end - 1] == 0xAD && p[end - 2] == 0xC2 {
                    end -= 2
                    joinTight = true
                } else if end - t.s >= 2 && p[end - 1] == 0x2D && p[end - 2] != 0x2D && p[end - 2] != 0x20 {
                    joinTight = true
                }
                appendEscaped(p, t.s, end, into: &out)
                first = false
            }
            out.append(contentsOf: Array("</p>\n".utf8))
        case .part, .chapter:
            let tag = b.kind == .part ? "h1" : "h2"
            out.append(contentsOf: Array("<\(tag) id=\"t\(index)\">".utf8))
            var first = true
            for (a, z) in lineRanges {
                let t = trimmed(Line(start: UInt32(a), end: UInt32(z)), p)
                guard t.e > t.s else { continue }
                if !first { out.append(contentsOf: Array("<br/>".utf8)) }
                appendEscaped(p, t.s, t.e, into: &out)
                first = false
            }
            out.append(contentsOf: Array("</\(tag)>\n".utf8))
        case .scene:
            out.append(contentsOf: Array("<p class=\"rb-scene\" id=\"t\(index)\">".utf8))
            let t = trimmed(Line(start: UInt32(s), end: UInt32(e)), p)
            if t.e > t.s { appendEscaped(p, t.s, t.e, into: &out) }
            out.append(contentsOf: Array("</p>\n".utf8))
        }
    }
}

nonisolated enum DocsTXTHeadings {
    struct Result: Equatable {
        var kind: DocsTXTKind
        var strong: Bool
    }

    static let partWords: [String] = ["часть", "книга", "том", "part", "book", "volume", "частина"]
    static let chapterWords: [String] = ["глава", "chapter", "розділ", "раздел", "section", "действие", "акт", "act", "сцена", "scene", "явление", "letter", "письмо"]
    static let standaloneWords: [String] = [
        "пролог", "эпилог", "prologue", "epilogue", "предисловие", "послесловие", "введение", "заключение", "вступление",
        "от автора", "от переводчика", "foreword", "preface", "introduction", "afterword", "interlude", "интерлюдия",
        "приложение", "appendix", "примечания", "notes", "благодарности", "acknowledgments", "acknowledgements", "эпиграф", "postscript", "постскриптум"
    ]
    static let numberStems: [String] = [
        "перв", "втор", "трет", "четв", "пят", "шест", "седьм", "восьм", "девят", "десят", "одиннадц", "двенадц",
        "тринадц", "четырнадц", "пятнадц", "шестнадц", "семнадц", "восемнадц", "девятнадц", "двадцат", "тридцат",
        "сорок", "пятидесят", "шестидесят", "семидесят", "восьмидесят", "девяност", "сот", "последн", "заключит",
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thir", "fif",
        "twen", "fort", "first", "second", "third", "last", "final", "single", "hundred"
    ]

    static func isRoman(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.count <= 8 else { return false }
        for ch in s where !"IVXLCDMХІСМ".contains(ch) { return false }
        return true
    }

    static func isRomanLower(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.count <= 8 else { return false }
        for ch in s where !"ivxlcdm".contains(ch) { return false }
        return true
    }

    static func isNumberToken(_ raw: Substring) -> Bool {
        var token = raw
        while let last = token.last, ".:,)-—–".contains(last) { token = token.dropLast() }
        guard !token.isEmpty else { return false }
        if token.allSatisfy({ $0.isASCII && $0.isNumber }) { return token.count <= 4 }
        if isRoman(token) || isRomanLower(token) { return true }
        let lower = token.lowercased()
        for stem in numberStems where lower.hasPrefix(stem) { return true }
        if lower.hasSuffix("teen") || lower.hasSuffix("th") { return lower.count <= 12 }
        return false
    }

    static func isScene(_ text: String) -> Bool {
        var symbols = 0
        var onlyStars = true
        for ch in text {
            if ch == " " || ch == "\t" || ch == "\u{00A0}" { continue }
            if "*•·~-—–=#_+◊♦❖⁂§".contains(ch) {
                symbols += 1
                if !"*⁂◊♦❖".contains(ch) { onlyStars = false }
            } else {
                return false
            }
        }
        if onlyStars { return symbols >= 1 }
        return symbols >= 3
    }

    static func classify(_ raw: String, weakContextOK: Bool) -> Result? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 80 else { return nil }
        if isScene(text) { return Result(kind: .scene, strong: false) }
        let lower = text.lowercased()
        let tokens = lower.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\u{00A0}" })
        guard let firstToken = tokens.first else { return nil }
        let head = firstToken.trimmingCharacters(in: CharacterSet(charactersIn: ".:,"))
        if text.count <= 70 && tokens.count >= 2 && isNumberToken(tokens[1]) && (partWords.contains(head) || chapterWords.contains(head)) {
            let numberToken = tokens[1]
            let isNumeric = numberToken.first.map { $0.isNumber || "ivxlcdmхісм".contains($0) } ?? false
            let punctuated = numberToken.last.map { ".:,)".contains($0) } ?? false
            let nextIsDash = tokens.count > 2 && (tokens[2].hasPrefix("—") || tokens[2].hasPrefix("-") || tokens[2].hasPrefix("–"))
            if isNumeric || tokens.count <= 3 || punctuated || nextIsDash {
                return Result(kind: partWords.contains(head) ? .part : .chapter, strong: true)
            }
        }
        if tokens.count == 2, isNumberToken(tokens[0]) {
            let w = tokens[1].trimmingCharacters(in: CharacterSet(charactersIn: ".:,"))
            if partWords.contains(w) { return Result(kind: .part, strong: true) }
            if chapterWords.contains(w) { return Result(kind: .chapter, strong: true) }
        }
        if text.count <= 50 {
            let stripped = lower.trimmingCharacters(in: CharacterSet(charactersIn: ".:!— -"))
            for w in standaloneWords where stripped == w || stripped.hasPrefix(w + ".") || stripped.hasPrefix(w + ":") || stripped.hasPrefix(w + " ") {
                if stripped == w || text.count <= 40 { return Result(kind: .chapter, strong: true) }
            }
        }
        if weakContextOK {
            var core = Substring(text)
            while let last = core.last, last == "." { core = core.dropLast() }
            if isRoman(core) && !core.isEmpty { return Result(kind: .chapter, strong: true) }
            if core.count <= 3, !core.isEmpty, core.allSatisfy({ $0.isASCII && $0.isNumber }), let v = Int(core), v > 0, v < 500 {
                return Result(kind: .chapter, strong: true)
            }
            if text.count <= 60 && isAllCapsHeading(text) { return Result(kind: .chapter, strong: false) }
        }
        return nil
    }

    static func isAllCapsHeading(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        if "—–-\"«„'(".contains(first) { return false }
        if let last = text.last, ",;".contains(last) { return false }
        var letters = 0
        for ch in text {
            if ch.isLetter {
                if ch.isLowercase { return false }
                if ch.isUppercase { letters += 1 }
            }
        }
        return letters >= 3
    }

    static func isSubtitle(_ raw: String) -> Bool {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 70 else { return false }
        if let last = text.last, ".,;".contains(last), !text.hasSuffix("...") { return false }
        guard let first = text.first else { return false }
        if first.isLetter { return first.isUppercase }
        return "«\"„'".contains(first)
    }
}
