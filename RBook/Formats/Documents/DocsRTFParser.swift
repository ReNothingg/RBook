import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

nonisolated enum DocsRTFParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.rtf]

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let data = try DocsFile.readPrefix(url, maxBytes: 256 * 1024)
        guard DocsRTFInfo.isRTF(data) else { throw DocumentError.corrupted("Not an RTF document") }
        return DocsRTFInfo.metadata(data)
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let data = try DocsFile.read(url)
        guard DocsRTFInfo.isRTF(data) else { throw DocumentError.corrupted("Not an RTF document") }
        var meta = DocsRTFInfo.metadata(data.prefix(512 * 1024))
        let (extracted, pictures) = DocsRTFPictures.extract(data)
        let prepared = DocsRTFInfo.balanced(extracted)
        var result: DocsAttributedResult?
        let timeout = min(90, 12 + Double(prepared.count) / 400_000)
        if let parsed = DocsRTFInfo.attributedString(prepared, timeout: timeout) {
            DocsRTFInfo.merge(parsed.attributes, into: &meta)
            let converter = DocsAttributedConverter(parsed.string)
            converter.pictures = pictures
            let converted = converter.convert()
            if converted.blocks.contains(where: { !$0.html.isEmpty }) { result = converted }
        }
        if result == nil {
            var fallback = DocsRTFFallback(bytes: [UInt8](prepared), pictures: pictures)
            result = fallback.convert()
        }
        guard let result else { throw DocumentError.corrupted("The RTF document could not be read.") }
        if meta.language == nil { meta.language = DocsLanguage.detect(blocks: result.blocks) }
        let headingLevels = result.blocks.compactMap { $0.heading?.level }
        let h1 = headingLevels.filter { $0 == 1 }.count
        let policy = DocsChapterPolicy(splitThreshold: 120_000, splitLevel: h1 > 1 ? 1 : 2, minChapterBytes: 2_000, maxChapterBytes: 150_000, splitAtPageBreaks: headingLevels.isEmpty)
        var sources = DocsBookAssembler.group(blocks: result.blocks, policy: policy)
        if sources.isEmpty { sources = [DocsChapterSource(title: meta.title, body: "", headings: [], leadingHeadingID: nil)] }
        let built = DocsBookAssembler.build(chapters: sources, hrefPrefix: "rtf/chapter-", bookTitle: meta.title, language: meta.language)
        var files = built.files
        for (k, v) in result.images { files[k] = v }
        let provider = DocsCompositeProvider(files: files)
        return .reflowable(ReflowableDocument(metadata: meta, chapters: built.chapters, toc: built.toc, resources: provider, extraCSS: DocsHTML.baseCSS, isRightToLeft: DocsLanguage.isRightToLeft(meta.language), language: meta.language))
    }
}

nonisolated final class DocsRTFParseBox: @unchecked Sendable {
    let semaphore = DispatchSemaphore(value: 0)
    var string: NSAttributedString?
    var attributes: [NSAttributedString.DocumentAttributeKey: Any] = [:]
}

nonisolated enum DocsRTFInfo {
    static func isRTF(_ data: Data) -> Bool {
        let head = data.prefix(16)
        guard let s = String(data: head, encoding: .ascii) ?? String(data: head, encoding: .isoLatin1) else { return false }
        return s.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{\\rtf")
    }

    static func codePage(_ bytes: [UInt8]) -> String.Encoding {
        let limit = min(bytes.count, 4096)
        let head = String(decoding: bytes[0..<limit], as: UTF8.self)
        if let r = head.range(of: "\\ansicpg") {
            let digits = head[r.upperBound...].prefix(while: { $0.isNumber })
            if let cp = UInt32(digits), cp > 0 {
                let cf = CFStringConvertWindowsCodepageToEncoding(cp)
                if cf != kCFStringEncodingInvalidId {
                    return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                }
            }
        }
        if head.hasPrefix("{\\rtf1\\mac") { return .macOSRoman }
        return .windowsCP1252
    }

    static func metadata(_ data: Data) -> BookMetadata {
        let bytes = [UInt8](data)
        var meta = BookMetadata()
        let encoding = codePage(bytes)
        guard let infoStart = find(Array("{\\info".utf8), in: bytes) else { return meta }
        guard let infoEnd = groupEnd(bytes, from: infoStart) else { return meta }
        var i = infoStart + 1
        var keywords: [String] = []
        while i < infoEnd {
            if bytes[i] == 0x7B {
                guard let end = groupEnd(bytes, from: i) else { break }
                var j = i + 1
                if j < end && bytes[j] == 0x5C {
                    j += 1
                    if j < end && bytes[j] == 0x2A {
                        j += 1
                        while j < end && (bytes[j] == 0x20 || bytes[j] == 0x0D || bytes[j] == 0x0A) { j += 1 }
                        guard j < end && bytes[j] == 0x5C else {
                            i = end + 1
                            continue
                        }
                        j += 1
                    }
                    let wordStart = j
                    while j < end && ((bytes[j] >= 0x61 && bytes[j] <= 0x7A) || (bytes[j] >= 0x41 && bytes[j] <= 0x5A)) { j += 1 }
                    let word = String(decoding: bytes[wordStart..<j], as: UTF8.self)
                    if j < end && bytes[j] == 0x20 { j += 1 }
                    let content = Array(bytes[j..<end])
                    switch word {
                    case "title": meta.title = DocsFile.nonEmpty(decodeText(content, encoding: encoding))
                    case "author": meta.authors = DocsFile.splitNames(decodeText(content, encoding: encoding))
                    case "subject":
                        if let s = DocsFile.nonEmpty(decodeText(content, encoding: encoding)) { keywords.insert(s, at: 0) }
                    case "keywords": keywords.append(contentsOf: DocsFile.splitKeywords(decodeText(content, encoding: encoding)))
                    case "doccomm": meta.summary = DocsFile.nonEmpty(decodeText(content, encoding: encoding))
                    case "company": meta.publisher = DocsFile.nonEmpty(decodeText(content, encoding: encoding))
                    case "creatim":
                        let s = String(decoding: content, as: UTF8.self)
                        if let r = s.range(of: "\\yr") {
                            let y = s[r.upperBound...].prefix(while: { $0.isNumber })
                            if y.count == 4 { meta.year = String(y) }
                        }
                    case "nofpages":
                        let digits = String(decoding: content, as: UTF8.self).prefix(while: { $0.isNumber })
                        if let n = Int(digits), n > 0 { meta.pageCount = n }
                    default:
                        break
                    }
                }
                i = end + 1
            } else {
                i += 1
            }
        }
        var unique: [String] = []
        for k in keywords where !unique.contains(k) { unique.append(k) }
        meta.genres = unique
        return meta
    }

    static func attributedString(_ data: Data, timeout: TimeInterval) -> (string: NSAttributedString, attributes: [NSAttributedString.DocumentAttributeKey: Any])? {
        let box = DocsRTFParseBox()
        let thread = Thread {
            var raw: NSDictionary?
            let parsed = try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: &raw)
            box.string = parsed
            box.attributes = (raw as? [NSAttributedString.DocumentAttributeKey: Any]) ?? [:]
            box.semaphore.signal()
        }
        thread.name = "RBook.RTFReader"
        thread.stackSize = 16 * 1024 * 1024
        thread.qualityOfService = .userInitiated
        thread.start()
        guard box.semaphore.wait(timeout: .now() + timeout) == .success, let string = box.string else { return nil }
        return (string, box.attributes)
    }

    static func merge(_ attributes: [NSAttributedString.DocumentAttributeKey: Any], into meta: inout BookMetadata) {
        func text(_ key: String) -> String? {
            DocsFile.nonEmpty(attributes[NSAttributedString.DocumentAttributeKey(rawValue: key)] as? String)
        }
        if meta.title == nil { meta.title = text("NSTitleDocumentAttribute") }
        if meta.authors.isEmpty, let a = text("NSAuthorDocumentAttribute") { meta.authors = DocsFile.splitNames(a) }
        if meta.summary == nil { meta.summary = text("NSCommentDocumentAttribute") }
        if meta.publisher == nil { meta.publisher = text("NSCompanyDocumentAttribute") }
        var genres = meta.genres
        if let s = text("NSSubjectDocumentAttribute"), !genres.contains(s) { genres.insert(s, at: 0) }
        if let k = attributes[NSAttributedString.DocumentAttributeKey(rawValue: "NSKeywordsDocumentAttribute")] as? [String] {
            for word in k {
                let t = word.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !genres.contains(t) { genres.append(t) }
            }
        }
        meta.genres = genres
        if meta.year == nil, let date = attributes[NSAttributedString.DocumentAttributeKey(rawValue: "NSCreationTimeDocumentAttribute")] as? Date {
            let y = Calendar(identifier: .gregorian).component(.year, from: date)
            if y > 1000 && y < 3000 { meta.year = String(y) }
        }
    }

    @inline(__always) static func isLetter(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A)
    }

    static func balanced(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        let n = bytes.count
        var out: [UInt8] = []
        out.reserveCapacity(n + 32)
        var depth = 0
        var i = 0
        while i < n {
            let b = bytes[i]
            if b == 0x5C {
                guard i + 1 < n else { break }
                let c = bytes[i + 1]
                if isLetter(c) {
                    var j = i + 1
                    while j < n && isLetter(bytes[j]) && j - i <= 32 { j += 1 }
                    let wordEnd = j
                    var negative = false
                    if j < n && bytes[j] == 0x2D {
                        negative = true
                        j += 1
                    }
                    let digitsStart = j
                    var param = 0
                    while j < n && bytes[j] >= 0x30 && bytes[j] <= 0x39 && j - digitsStart < 10 {
                        param = param * 10 + Int(bytes[j] - 0x30)
                        j += 1
                    }
                    let isBin = wordEnd - (i + 1) == 3 && bytes[i + 1] == 0x62 && bytes[i + 2] == 0x69 && bytes[i + 3] == 0x6E
                    if isBin && j > digitsStart && !negative && param > 0 {
                        var dataStart = j
                        if dataStart < n && bytes[dataStart] == 0x20 { dataStart += 1 }
                        guard dataStart + param <= n else { break }
                        out.append(contentsOf: bytes[i..<(dataStart + param)])
                        i = dataStart + param
                        continue
                    }
                    if j < n && bytes[j] == 0x20 { j += 1 }
                    out.append(contentsOf: bytes[i..<j])
                    i = j
                    continue
                }
                if c == 0x27 {
                    guard i + 3 < n else { break }
                    out.append(contentsOf: bytes[i..<(i + 4)])
                    i += 4
                    continue
                }
                if c != 0 {
                    out.append(b)
                    out.append(c)
                }
                i += 2
                continue
            }
            if b == 0x7B {
                let word = DocsRTFPictures.peekWord(bytes, i)
                if word == "colortbl" || word == "expandedcolortbl" {
                    i = skipColorTable(bytes, from: i)
                    continue
                }
                depth += 1
            } else if b == 0x7D {
                guard depth > 0 else {
                    i += 1
                    continue
                }
                depth -= 1
                out.append(b)
                if depth == 0 { return Data(out) }
                i += 1
                continue
            } else if b == 0 {
                i += 1
                continue
            }
            out.append(b)
            i += 1
        }
        if depth > 0 {
            out.append(0x20)
            out.append(contentsOf: [UInt8](repeating: 0x7D, count: depth))
        }
        return Data(out)
    }

    static func skipColorTable(_ bytes: [UInt8], from start: Int) -> Int {
        let n = bytes.count
        var j = start + 1
        while j < n && (bytes[j] == 0x20 || bytes[j] == 0x0D || bytes[j] == 0x0A || bytes[j] == 0x09) { j += 1 }
        if j + 1 < n && bytes[j] == 0x5C && bytes[j + 1] == 0x2A { j += 2 }
        while j < n && (bytes[j] == 0x20 || bytes[j] == 0x0D || bytes[j] == 0x0A || bytes[j] == 0x09) { j += 1 }
        if j < n && bytes[j] == 0x5C {
            j += 1
            while j < n && isLetter(bytes[j]) { j += 1 }
        }
        while j < n {
            let c = bytes[j]
            if c == 0x20 || c == 0x0D || c == 0x0A || c == 0x09 || c == 0x3B || (c >= 0x30 && c <= 0x39) || c == 0x2D {
                j += 1
                continue
            }
            if c == 0x7D { return j + 1 }
            guard c == 0x5C, j + 1 < n else { return j }
            let d = bytes[j + 1]
            if d == 0x7D { return j + 2 }
            guard isLetter(d) else { return j }
            var k = j + 1
            while k < n && isLetter(bytes[k]) && k - j <= 32 { k += 1 }
            let first = bytes[j + 1]
            let word = String(decoding: bytes[(j + 1)..<k], as: UTF8.self)
            guard first == 0x63 || word == "red" || word == "green" || word == "blue" else { return j }
            j = k
        }
        return n
    }

    static func find(_ needle: [UInt8], in bytes: [UInt8]) -> Int? {
        guard needle.count <= bytes.count else { return nil }
        var i = 0
        while i <= bytes.count - needle.count {
            if bytes[i] == needle[0] {
                var ok = true
                for k in 1..<needle.count where bytes[i + k] != needle[k] {
                    ok = false
                    break
                }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    static func groupEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var i = start
        while i < bytes.count {
            let b = bytes[i]
            if b == 0x5C {
                i += 2
                continue
            }
            if b == 0x7B { depth += 1 }
            if b == 0x7D {
                depth -= 1
                if depth == 0 { return i }
            }
            i += 1
        }
        return nil
    }

    static func decodeText(_ bytes: [UInt8], encoding: String.Encoding) -> String {
        var out = ""
        var pending: [UInt8] = []
        var skip = 0
        var uc = 1
        func flushPending() {
            if !pending.isEmpty {
                out += String(data: Data(pending), encoding: encoding) ?? String(decoding: pending, as: UTF8.self)
                pending = []
            }
        }
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            if b == 0x5C && i + 1 < n {
                let c = bytes[i + 1]
                if c == 0x27 && i + 3 < n {
                    let hex = String(decoding: bytes[(i + 2)...(i + 3)], as: UTF8.self)
                    if skip > 0 {
                        skip -= 1
                    } else if let v = UInt8(hex, radix: 16) {
                        pending.append(v)
                    }
                    i += 4
                    continue
                }
                if c == 0x5C || c == 0x7B || c == 0x7D {
                    flushPending()
                    if skip > 0 { skip -= 1 } else { out.unicodeScalars.append(Unicode.Scalar(c)) }
                    i += 2
                    continue
                }
                if c == 0x7E {
                    flushPending()
                    out += "\u{00A0}"
                    i += 2
                    continue
                }
                var j = i + 1
                while j < n && ((bytes[j] >= 0x61 && bytes[j] <= 0x7A) || (bytes[j] >= 0x41 && bytes[j] <= 0x5A)) { j += 1 }
                let word = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                var numStart = j
                if j < n && bytes[j] == 0x2D { j += 1 }
                while j < n && bytes[j] >= 0x30 && bytes[j] <= 0x39 { j += 1 }
                let param = Int(String(decoding: bytes[numStart..<j], as: UTF8.self))
                numStart = j
                if j < n && bytes[j] == 0x20 { j += 1 }
                if word == "u", var v = param {
                    flushPending()
                    if v < 0 { v += 65536 }
                    if let scalar = Unicode.Scalar(UInt32(v)) { out.unicodeScalars.append(scalar) }
                    skip = uc
                } else if word == "uc", let p = param {
                    uc = p
                } else if word == "par" || word == "line" {
                    flushPending()
                    out += " "
                } else if word == "tab" {
                    flushPending()
                    out += " "
                } else if word == "emdash" {
                    flushPending()
                    out += "\u{2014}"
                } else if word == "endash" {
                    flushPending()
                    out += "\u{2013}"
                } else if word == "lquote" { flushPending(); out += "\u{2018}" }
                else if word == "rquote" { flushPending(); out += "\u{2019}" }
                else if word == "ldblquote" { flushPending(); out += "\u{201C}" }
                else if word == "rdblquote" { flushPending(); out += "\u{201D}" }
                i = max(j, i + 2)
                continue
            }
            if b == 0x7B || b == 0x7D || b == 0x0D || b == 0x0A {
                i += 1
                continue
            }
            if skip > 0 {
                skip -= 1
                i += 1
                continue
            }
            pending.append(b)
            i += 1
        }
        flushPending()
        return out
    }
}

nonisolated struct DocsAttributedResult {
    var blocks: [DocsBlock]
    var images: [String: Data]
}

nonisolated final class DocsAttributedConverter {
    private let attributed: NSAttributedString
    private let ns: NSString
    private var images: [String: Data] = [:]
    private var imageCounter = 0
    private var ids = DocsIDAllocator()
    var pictures: [Data] = []

    init(_ attributed: NSAttributedString) {
        self.attributed = attributed
        self.ns = attributed.string as NSString
    }

    struct FontInfo {
        var bold: Bool
        var italic: Bool
        var mono: Bool
        var size: CGFloat
    }

    struct Para {
        var contents: NSRange
        var size: CGFloat
        var allBold: Bool
        var textLength: Int
        var listDepth: Int
        var ordered: Bool
        var markerFormat: String
        var alignment: NSTextAlignment
        var headIndent: CGFloat
        var breakBefore: Bool
        var breakAfter: Bool
        var endsWithPunctuation: Bool
        var cell: TableCellRef?
    }

    struct TableCellRef {
        var table: ObjectIdentifier
        var row: Int
        var column: Int
        var rowSpan: Int
        var columnSpan: Int
    }

    struct TableCell {
        var row: Int
        var column: Int
        var rowSpan: Int
        var columnSpan: Int
        var html: String
    }

    func isBoldHeadingCandidate(_ p: Para) -> Bool {
        p.allBold && p.listDepth == 0 && p.textLength >= 1 && p.textLength <= 80 && !p.endsWithPunctuation
    }

    static func fontInfo(_ value: Any?) -> FontInfo? {
        #if canImport(UIKit)
        guard let font = value as? UIFont else { return nil }
        let traits = font.fontDescriptor.symbolicTraits
        let name = font.fontName.lowercased()
        return FontInfo(
            bold: traits.contains(.traitBold) || name.contains("bold") || name.contains("black") || name.contains("heavy"),
            italic: traits.contains(.traitItalic) || name.contains("italic") || name.contains("oblique"),
            mono: traits.contains(.traitMonoSpace) || name.contains("courier") || name.contains("mono") || name.contains("menlo"),
            size: font.pointSize)
        #elseif canImport(AppKit)
        guard let font = value as? NSFont else { return nil }
        let traits = font.fontDescriptor.symbolicTraits
        let name = font.fontName.lowercased()
        return FontInfo(
            bold: traits.contains(.bold) || name.contains("bold") || name.contains("black") || name.contains("heavy"),
            italic: traits.contains(.italic) || name.contains("italic") || name.contains("oblique"),
            mono: traits.contains(.monoSpace) || name.contains("courier") || name.contains("mono") || name.contains("menlo"),
            size: font.pointSize)
        #else
        return nil
        #endif
    }

    func paragraphs() -> [Para] {
        var out: [Para] = []
        let length = ns.length
        var location = 0
        while location < length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            if end <= location { break }
            var range = NSRange(location: start, length: contentsEnd - start)
            var sizeWeights: [CGFloat: Int] = [:]
            var boldChars = 0, totalChars = 0
            var listDepth = 0
            var ordered = false
            var markerFormat = ""
            var alignment = NSTextAlignment.natural
            var headIndent: CGFloat = 0
            let fullText = ns.substring(with: NSRange(location: start, length: end - start))
            var breakBefore = false
            var breakAfter = false
            if let ff = fullText.firstIndex(of: "\u{0C}") {
                if fullText[..<ff].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    breakBefore = true
                } else {
                    breakAfter = true
                }
            }
            var cell: TableCellRef?
            if start < length, let style = attributed.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle,
               let block = style.textBlocks.first(where: { $0 is NSTextTableBlock }) as? NSTextTableBlock {
                cell = TableCellRef(table: ObjectIdentifier(block.table), row: max(0, block.startingRow), column: max(0, block.startingColumn), rowSpan: max(1, block.rowSpan), columnSpan: max(1, block.columnSpan))
            }
            var endsWithPunctuation = false
            if let last = fullText.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{0C}\u{FFFC}"))).last {
                endsWithPunctuation = ".,;:!?\u{2026}".contains(last)
            }
            if range.length > 0 {
                if let style = attributed.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
                    alignment = style.alignment
                    headIndent = style.headIndent
                    if !style.textLists.isEmpty {
                        listDepth = style.textLists.count
                        let fmt = style.textLists[style.textLists.count - 1].markerFormat.rawValue
                        markerFormat = fmt
                        ordered = fmt.contains("decimal") || fmt.contains("alpha") || fmt.contains("roman") || fmt.contains("latin") || fmt.contains("octal") || fmt.contains("hexadecimal")
                        let text = ns.substring(with: range)
                        if let r = text.range(of: "^\\t?[^\\t]{0,16}\\t", options: .regularExpression) {
                            let skip = (String(text[r]) as NSString).length
                            range = NSRange(location: range.location + skip, length: max(0, range.length - skip))
                        }
                    }
                }
                attributed.enumerateAttributes(in: range, options: []) { attrs, r, _ in
                    let s = ns.substring(with: r)
                    let visible = s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && $0 != "\u{FFFC}" }.count
                    totalChars += visible
                    if let f = DocsAttributedConverter.fontInfo(attrs[.font]) {
                        let key = (f.size * 2).rounded() / 2
                        sizeWeights[key, default: 0] += visible
                        if f.bold { boldChars += visible }
                    }
                }
            }
            let size = sizeWeights.max { $0.value < $1.value }?.key ?? 0
            out.append(Para(contents: range, size: size, allBold: totalChars > 0 && boldChars == totalChars, textLength: totalChars, listDepth: listDepth, ordered: ordered, markerFormat: markerFormat, alignment: alignment, headIndent: headIndent, breakBefore: breakBefore, breakAfter: breakAfter, endsWithPunctuation: endsWithPunctuation, cell: cell))
            location = end
        }
        return out
    }

    func convert() -> DocsAttributedResult {
        let paras = paragraphs()
        var weights: [CGFloat: Int] = [:]
        for p in paras where p.size > 0 { weights[p.size, default: 0] += p.textLength }
        let body = weights.max { $0.value < $1.value }?.key ?? 12
        var headingSizes = Set<CGFloat>()
        for p in paras where p.listDepth == 0 && p.cell == nil && p.textLength > 0 && p.textLength <= 200 && p.size >= body * 1.18 {
            headingSizes.insert(p.size)
        }
        let sortedSizes = headingSizes.sorted(by: >)
        var levelForSize: [CGFloat: Int] = [:]
        for (i, s) in sortedSizes.enumerated() { levelForSize[s] = min(i + 1, 4) }
        var boldHeadings = false
        if levelForSize.isEmpty {
            var candidates = 0
            var textParagraphs = 0
            for p in paras where p.listDepth == 0 && p.textLength > 0 && p.cell == nil {
                textParagraphs += 1
                if isBoldHeadingCandidate(p) { candidates += 1 }
            }
            boldHeadings = candidates >= 2 && candidates * 100 <= textParagraphs * 25
        }
        var blocks: [DocsBlock] = []
        var list = DocsListStack()
        var pendingBreak = false
        func append(_ block: DocsBlock) {
            var b = block
            if pendingBreak {
                b.breakBefore = true
                pendingBreak = false
            }
            blocks.append(b)
        }
        func flushList() {
            if let html = list.flush() { append(DocsBlock(html: html)) }
        }
        var currentTable: ObjectIdentifier?
        var tableCells: [TableCell] = []
        func flushTable() {
            guard currentTable != nil else { return }
            currentTable = nil
            let cells = tableCells
            tableCells = []
            guard cells.contains(where: { !$0.html.isEmpty }) else { return }
            var html = "<table class=\"rb-table\"><tbody>"
            let rows = Dictionary(grouping: cells, by: { $0.row }).sorted { $0.key < $1.key }
            for (_, rowCells) in rows {
                html += "<tr>"
                for c in rowCells.sorted(by: { $0.column < $1.column }) {
                    var attrs = ""
                    if c.columnSpan > 1 { attrs += " colspan=\"\(c.columnSpan)\"" }
                    if c.rowSpan > 1 { attrs += " rowspan=\"\(c.rowSpan)\"" }
                    html += "<td\(attrs)>\(c.html)</td>"
                }
                html += "</tr>"
            }
            html += "</tbody></table>"
            append(DocsBlock(html: html))
        }
        for p in paras {
            if p.breakBefore { pendingBreak = true }
            defer {
                if p.breakAfter { pendingBreak = true }
            }
            let inline = renderInline(p.contents)
            if let cell = p.cell {
                flushList()
                if currentTable != cell.table {
                    flushTable()
                    currentTable = cell.table
                }
                let content = inline.visible ? "<p\(DocsAttributedConverter.alignClass(p.alignment))>\(inline.html)</p>" : ""
                if let i = tableCells.firstIndex(where: { $0.row == cell.row && $0.column == cell.column }) {
                    tableCells[i].html += content
                } else {
                    tableCells.append(TableCell(row: cell.row, column: cell.column, rowSpan: cell.rowSpan, columnSpan: cell.columnSpan, html: content))
                }
                continue
            }
            flushTable()
            if p.listDepth > 0 {
                let type = DocsAttributedConverter.olType(p.markerFormat)
                list.addItem(depth: p.listDepth, ordered: p.ordered, type: type, content: inline.html)
                continue
            }
            flushList()
            guard inline.visible else { continue }
            let cls = DocsAttributedConverter.alignClass(p.alignment)
            let sizeLevel = p.textLength <= 200 ? levelForSize[p.size] : nil
            let boldLevel: Int? = boldHeadings && isBoldHeadingCandidate(p) ? 2 : nil
            if let level = sizeLevel ?? boldLevel {
                let title = DocsHTML.plainTitle(inline.text)
                let id = ids.unique("h-\(blocks.count + 1)")
                let html = "<h\(level) id=\"\(id)\"\(cls)>\(DocsHTML.stripBold(inline.html))</h\(level)>"
                append(DocsBlock(html: html, heading: DocsHeading(level: level, title: title.isEmpty ? "\u{2014}" : title, id: id)))
            } else {
                append(DocsBlock(html: "<p\(cls)>\(inline.html)</p>"))
            }
        }
        flushList()
        flushTable()
        return DocsAttributedResult(blocks: blocks, images: images)
    }

    static func alignClass(_ a: NSTextAlignment) -> String {
        switch a {
        case .center: return " class=\"rb-center\""
        case .right: return " class=\"rb-right\""
        case .justified: return " class=\"rb-justify\""
        default: return ""
        }
    }

    static func olType(_ format: String) -> String? {
        if format.contains("lower-alpha") || format.contains("lower-latin") { return "a" }
        if format.contains("upper-alpha") || format.contains("upper-latin") { return "A" }
        if format.contains("lower-roman") { return "i" }
        if format.contains("upper-roman") { return "I" }
        return nil
    }

    struct InlineResult {
        var html: String
        var text: String
        var visible: Bool
    }

    func renderInline(_ range: NSRange) -> InlineResult {
        var writer = DocsInlineWriter()
        guard range.length > 0 else { return InlineResult(html: "", text: "", visible: false) }
        let superKey = NSAttributedString.Key("NSSuperScript")
        attributed.enumerateAttributes(in: range, options: []) { attrs, r, _ in
            var format: DocsRunFormat = []
            if let f = DocsAttributedConverter.fontInfo(attrs[.font]) {
                if f.bold { format.insert(.bold) }
                if f.italic { format.insert(.italic) }
                if f.mono { format.insert(.code) }
            }
            if let u = attrs[.underlineStyle] as? Int, u != 0 { format.insert(.underline) }
            if let s = attrs[.strikethroughStyle] as? Int, s != 0 { format.insert(.strike) }
            if let sup = attrs[superKey] as? Int, sup != 0 {
                format.insert(sup > 0 ? .superscript : .subscript_)
            } else if let offset = attrs[.baselineOffset] as? CGFloat, abs(offset) > 0.5 {
                format.insert(offset > 0 ? .superscript : .subscript_)
            } else if let offset = attrs[.baselineOffset] as? NSNumber, abs(offset.doubleValue) > 0.5 {
                format.insert(offset.doubleValue > 0 ? .superscript : .subscript_)
            }
            var link: String?
            if let url = attrs[.link] as? URL {
                link = url.absoluteString
            } else if let s = attrs[.link] as? String {
                link = s
            }
            if let l = link, l.lowercased().hasPrefix("javascript:") { link = nil }
            if format.contains(.underline) && link != nil { format.remove(.underline) }
            if let attachment = attrs[.attachment] as? NSTextAttachment {
                if let path = storeImage(attachment) {
                    writer.appendRaw("<img src=\"\(path)\" alt=\"\"/>", format: [], link: link)
                }
                return
            }
            var s = ns.substring(with: r)
            s = s.replacingOccurrences(of: "\u{FFFC}", with: "")
            s = s.replacingOccurrences(of: "\u{0C}", with: "")
            s = s.replacingOccurrences(of: "\t", with: " ")
            let pieces = s.components(separatedBy: CharacterSet(charactersIn: "\u{2028}\u{0B}"))
            for (i, piece) in pieces.enumerated() {
                if i > 0 { writer.appendRaw("<br/>", format: format, link: link, visible: false) }
                appendWithPictures(piece, writer: &writer, format: format, link: link)
            }
        }
        let html = writer.finish()
        return InlineResult(html: html, text: writer.plainText, visible: writer.hasVisibleContent)
    }

    func appendWithPictures(_ text: String, writer: inout DocsInlineWriter, format: DocsRunFormat, link: String?) {
        DocsRTFPictures.append(text, writer: &writer, format: format, link: link, pictures: pictures, images: &images)
    }

    func storeImage(_ attachment: NSTextAttachment) -> String? {
        var data: Data? = attachment.contents ?? attachment.fileWrapper?.regularFileContents
        if data == nil || DocsImageType.detect(data!) == nil {
            data = DocsAttributedConverter.pngData(attachment) ?? data
        }
        guard let d = data, let type = DocsImageType.detect(d) else { return nil }
        imageCounter += 1
        let path = "images/rtf-\(imageCounter).\(type.ext)"
        images[path] = d
        return "../" + path
    }

    static func pngData(_ attachment: NSTextAttachment) -> Data? {
        #if canImport(UIKit)
        if let image = attachment.image { return image.pngData() }
        if let d = attachment.contents ?? attachment.fileWrapper?.regularFileContents, let image = UIImage(data: d) { return image.pngData() }
        return nil
        #elseif canImport(AppKit)
        var image = attachment.image
        if image == nil, let d = attachment.contents ?? attachment.fileWrapper?.regularFileContents { image = NSImage(data: d) }
        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
        #else
        return nil
        #endif
    }
}

nonisolated enum DocsRTFPictures {
    static let markerStart: Character = "\u{E000}"
    static let markerEnd: Character = "\u{E001}"

    static func extract(_ data: Data) -> (Data, [Data]) {
        let bytes = [UInt8](data)
        guard DocsRTFInfo.find(Array("\\pict".utf8), in: bytes) != nil else { return (data, []) }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var pictures: [Data] = []
        var i = 0
        let n = bytes.count
        while i < n {
            let b = bytes[i]
            if b == 0x7B {
                let word = peekWord(bytes, i)
                if word == "shppict" || word == "pict" || word == "nonshppict" {
                    guard let end = DocsRTFInfo.groupEnd(bytes, from: i) else {
                        out.append(contentsOf: bytes[i...])
                        break
                    }
                    if word != "nonshppict", let picture = picture(bytes, from: i, to: end) {
                        pictures.append(picture)
                        out.append(contentsOf: Array("{\\uc1\\u57344?\(pictures.count)\\u57345?}".utf8))
                    }
                    i = end + 1
                    continue
                }
            }
            if b == 0x5C && i + 1 < n {
                out.append(b)
                out.append(bytes[i + 1])
                i += 2
                continue
            }
            out.append(b)
            i += 1
        }
        return (Data(out), pictures)
    }

    static func append(_ text: String, writer: inout DocsInlineWriter, format: DocsRunFormat, link: String?, pictures: [Data], images: inout [String: Data]) {
        guard text.contains(markerStart) else {
            writer.appendText(text, format: format, link: link)
            return
        }
        var rest = Substring(text)
        while let start = rest.firstIndex(of: markerStart) {
            writer.appendText(String(rest[..<start]), format: format, link: link)
            let after = rest[rest.index(after: start)...]
            guard let end = after.firstIndex(of: markerEnd) else {
                rest = after
                continue
            }
            if let n = Int(after[..<end]), let img = imageHTML(number: n, pictures: pictures, images: &images) {
                writer.appendRaw(img, format: [], link: link)
            }
            rest = after[after.index(after: end)...]
        }
        writer.appendText(String(rest).replacingOccurrences(of: String(markerEnd), with: ""), format: format, link: link)
    }

    static func imageHTML(number n: Int, pictures: [Data], images: inout [String: Data]) -> String? {
        guard n >= 1, n <= pictures.count, let type = DocsImageType.detect(pictures[n - 1]) else { return nil }
        let path = "images/rtf-pict-\(n).\(type.ext)"
        images[path] = pictures[n - 1]
        return "<img src=\"../\(path)\" alt=\"\"/>"
    }

    static func peekWord(_ bytes: [UInt8], _ start: Int) -> String {
        var j = start + 1
        let n = bytes.count
        while j < n && (bytes[j] == 0x20 || bytes[j] == 0x0D || bytes[j] == 0x0A) { j += 1 }
        guard j < n, bytes[j] == 0x5C else { return "" }
        j += 1
        if j < n && bytes[j] == 0x2A {
            j += 1
            while j < n && (bytes[j] == 0x20 || bytes[j] == 0x0D || bytes[j] == 0x0A) { j += 1 }
            guard j < n, bytes[j] == 0x5C else { return "" }
            j += 1
        }
        let s = j
        while j < n && ((bytes[j] >= 0x61 && bytes[j] <= 0x7A) || (bytes[j] >= 0x41 && bytes[j] <= 0x5A)) && j - s < 32 { j += 1 }
        return String(decoding: bytes[s..<j], as: UTF8.self)
    }

    static func picture(_ bytes: [UInt8], from start: Int, to end: Int) -> Data? {
        guard let rel = DocsRTFInfo.find(Array("\\pict".utf8), in: Array(bytes[start...end])) else { return nil }
        var i = start + rel + 5
        var depth = 0
        var hex: [UInt8] = []
        var binary: [UInt8] = []
        var isBlip = false
        while i < end {
            let b = bytes[i]
            if b == 0x7B {
                depth += 1
                i += 1
                continue
            }
            if b == 0x7D {
                if depth == 0 { break }
                depth -= 1
                i += 1
                continue
            }
            if b == 0x5C {
                var j = i + 1
                let ws = j
                while j < end && ((bytes[j] >= 0x61 && bytes[j] <= 0x7A) || (bytes[j] >= 0x41 && bytes[j] <= 0x5A)) { j += 1 }
                let word = String(decoding: bytes[ws..<j], as: UTF8.self)
                let ns = j
                if j < end && bytes[j] == 0x2D { j += 1 }
                while j < end && bytes[j] >= 0x30 && bytes[j] <= 0x39 { j += 1 }
                let param = Int(String(decoding: bytes[ns..<j], as: UTF8.self)) ?? 0
                if j < end && bytes[j] == 0x20 { j += 1 }
                if word == "pngblip" || word == "jpegblip" { isBlip = true }
                if word == "bin" && param > 0 && depth == 0 {
                    let stop = min(end, j + param)
                    binary.append(contentsOf: bytes[j..<stop])
                    i = stop
                    continue
                }
                i = max(j, i + 2)
                continue
            }
            if depth == 0 {
                if (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46) { hex.append(b) }
            }
            i += 1
        }
        guard isBlip else { return nil }
        var data: Data
        if !binary.isEmpty {
            data = Data(binary)
        } else {
            var out = [UInt8]()
            out.reserveCapacity(hex.count / 2)
            var k = 0
            func v(_ c: UInt8) -> UInt8 {
                if c <= 0x39 { return c - 0x30 }
                if c >= 0x61 { return c - 0x61 + 10 }
                return c - 0x41 + 10
            }
            while k + 1 < hex.count {
                out.append(v(hex[k]) << 4 | v(hex[k + 1]))
                k += 2
            }
            data = Data(out)
        }
        guard let t = DocsImageType.detect(data), t.ext == "png" || t.ext == "jpg" else { return nil }
        return data
    }
}

nonisolated struct DocsRTFFallback {
    struct State {
        var skip = false
        var format: DocsRunFormat = []
        var font = -1
        var size = 24
        var uc = 1
        var inFontTable = false
        var fieldInstruction = false
        var fieldResult = false
    }

    let bytes: [UInt8]
    let pictures: [Data]
    var images: [String: Data] = [:]
    var fonts: [Int: String.Encoding] = [:]
    var defaultEncoding: String.Encoding = .windowsCP1252
    var stack: [State] = []
    var state = State()
    var writer = DocsInlineWriter()
    var pendingBytes: [UInt8] = []
    var skipCount = 0
    var alignment = ""
    var paragraphs: [(html: String, text: String, size: Int, chars: Int, align: String, breakBefore: Bool)] = []
    var sizeWeights: [Int: Int] = [:]
    var pageBreakPending = false
    var fieldLink: String?
    var fieldInstructionText = ""
    var pictureDigits: String?

    static let skippedDestinations: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "listtable", "listoverridetable", "rsidtbl", "generator",
        "header", "headerl", "headerr", "headerf", "footer", "footerl", "footerr", "footerf", "footnote", "annotation",
        "object", "themedata", "colorschememapping", "latentstyles", "datastore", "xmlnstbl", "mmathPr", "pgdsctbl",
        "listtext", "pntext", "pntxta", "pntxtb", "nonshppict", "shp", "shpinst", "sp", "sn", "sv", "bkmkstart", "bkmkend",
        "atnid", "atnauthor", "comment", "revtbl", "filetbl", "template", "userprops", "docvar", "xmlopen", "xmlclose",
        "fldtype", "formfield", "datafield", "background", "expandedcolortbl", "passwordhash", "wgrffmtfilter"
    ]

    init(bytes: [UInt8], pictures: [Data]) {
        self.bytes = bytes
        self.pictures = pictures
        defaultEncoding = DocsRTFInfo.codePage(bytes)
    }

    static func encoding(charset: Int) -> String.Encoding? {
        let codepage: UInt32
        switch charset {
        case 0, 1: return nil
        case 77: return .macOSRoman
        case 128: codepage = 932
        case 129: codepage = 949
        case 134: codepage = 936
        case 136: codepage = 950
        case 161: codepage = 1253
        case 162: codepage = 1254
        case 163: codepage = 1258
        case 177: codepage = 1255
        case 178: codepage = 1256
        case 186: codepage = 1257
        case 204: codepage = 1251
        case 222: codepage = 874
        case 238: codepage = 1250
        default: return nil
        }
        let cf = CFStringConvertWindowsCodepageToEncoding(codepage)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    mutating func flushBytes() {
        guard !pendingBytes.isEmpty else { return }
        let encoding = (state.font >= 0 ? fonts[state.font] : nil) ?? defaultEncoding
        let data = Data(pendingBytes)
        pendingBytes = []
        let text = DocsTextEncoding.isSingleByte(encoding) ? DocsTextEncoding.decode(data, encoding: encoding) : (String(data: data, encoding: encoding) ?? String(decoding: data, as: UTF8.self))
        emit(text)
    }

    mutating func emit(_ text: String) {
        guard !text.isEmpty else { return }
        if state.fieldInstruction {
            fieldInstructionText += text
            return
        }
        let link = state.fieldResult ? fieldLink : nil
        var rest = Substring(text)
        while !rest.isEmpty {
            if let captured = pictureDigits {
                guard let end = rest.firstIndex(of: DocsRTFPictures.markerEnd) else {
                    pictureDigits = captured + rest
                    return
                }
                let digits = captured + rest[..<end]
                pictureDigits = nil
                if let n = Int(digits.trimmingCharacters(in: .whitespaces)), let img = DocsRTFPictures.imageHTML(number: n, pictures: pictures, images: &images) {
                    writer.appendRaw(img, format: [], link: link)
                }
                rest = rest[rest.index(after: end)...]
            } else if let start = rest.firstIndex(of: DocsRTFPictures.markerStart) {
                appendPlain(String(rest[..<start]), link: link)
                pictureDigits = ""
                rest = rest[rest.index(after: start)...]
            } else {
                appendPlain(String(rest), link: link)
                break
            }
        }
    }

    mutating func appendPlain(_ text: String, link: String?) {
        guard !text.isEmpty else { return }
        var visible = 0
        for ch in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(ch) { visible += 1 }
        sizeWeights[state.size, default: 0] += visible
        writer.appendText(text.replacingOccurrences(of: String(DocsRTFPictures.markerEnd), with: ""), format: state.format, link: link)
    }

    mutating func endParagraph() {
        flushBytes()
        let html = writer.finish()
        if writer.hasVisibleContent {
            let chars = sizeWeights.values.reduce(0, +)
            let size = sizeWeights.max { $0.value < $1.value }?.key ?? state.size
            paragraphs.append((html, writer.plainText, size, chars, alignment, pageBreakPending))
            pageBreakPending = false
        }
        writer = DocsInlineWriter()
        sizeWeights = [:]
    }

    mutating func control(_ word: String, _ param: Int?) {
        if state.inFontTable {
            if word == "f", let p = param { state.font = p }
            if word == "fcharset", let p = param, state.font >= 0, let enc = DocsRTFFallback.encoding(charset: p) { fonts[state.font] = enc }
            return
        }
        switch word {
        case "par", "sect", "row":
            endParagraph()
        case "cell":
            endParagraph()
        case "page":
            endParagraph()
            pageBreakPending = true
        case "line":
            flushBytes()
            writer.appendRaw("<br/>", format: state.format, visible: false)
        case "tab":
            flushBytes()
            emit(" ")
        case "pard":
            alignment = ""
        case "qc": alignment = " class=\"rb-center\""
        case "qr": alignment = " class=\"rb-right\""
        case "qj": alignment = " class=\"rb-justify\""
        case "ql": alignment = ""
        case "plain":
            flushBytes()
            state.format = []
            state.size = 24
        case "b", "i", "strike", "striked", "scaps":
            flushBytes()
            let f: DocsRunFormat = word == "b" ? .bold : word == "i" ? .italic : word == "scaps" ? .smallCaps : .strike
            if param == 0 { state.format.remove(f) } else { state.format.insert(f) }
        case "ul", "uld", "uldb", "ulw", "ulwave", "uldash", "ulth":
            flushBytes()
            if param == 0 { state.format.remove(.underline) } else { state.format.insert(.underline) }
        case "ulnone":
            flushBytes()
            state.format.remove(.underline)
        case "super":
            flushBytes()
            state.format.insert(.superscript)
            state.format.remove(.subscript_)
        case "sub":
            flushBytes()
            state.format.insert(.subscript_)
            state.format.remove(.superscript)
        case "nosupersub":
            flushBytes()
            state.format.remove([.superscript, .subscript_])
        case "fs":
            flushBytes()
            if let p = param, p > 0 { state.size = p }
        case "f":
            flushBytes()
            if let p = param { state.font = p }
        case "uc":
            if let p = param { state.uc = max(0, min(p, 8)) }
        case "u":
            flushBytes()
            if var v = param {
                if v < 0 { v += 65536 }
                if let scalar = Unicode.Scalar(UInt32(max(0, v))) { emit(String(Character(scalar))) }
            }
            skipCount = state.uc
        case "emdash": flushBytes(); emit("\u{2014}")
        case "endash": flushBytes(); emit("\u{2013}")
        case "lquote": flushBytes(); emit("\u{2018}")
        case "rquote": flushBytes(); emit("\u{2019}")
        case "ldblquote": flushBytes(); emit("\u{201C}")
        case "rdblquote": flushBytes(); emit("\u{201D}")
        case "bullet": flushBytes(); emit("\u{2022}")
        case "enspace": flushBytes(); emit("\u{2002}")
        case "emspace": flushBytes(); emit("\u{2003}")
        default:
            break
        }
    }

    mutating func convert() -> DocsAttributedResult {
        let n = bytes.count
        var i = 0
        var groupStart = false
        var starred = false
        while i < n {
            let b = bytes[i]
            if b == 0x7B {
                flushBytes()
                stack.append(state)
                if stack.count > 512 { stack.removeFirst() }
                groupStart = true
                starred = false
                i += 1
                continue
            }
            if b == 0x7D {
                flushBytes()
                let wasInstruction = state.fieldInstruction
                if let previous = stack.popLast() {
                    state = previous
                }
                if wasInstruction && !state.fieldInstruction {
                    fieldLink = DocsDOCXConverter.hyperlinkTarget(fromInstruction: fieldInstructionText)
                    fieldInstructionText = ""
                }
                groupStart = false
                i += 1
                continue
            }
            if b == 0x5C {
                guard i + 1 < n else { break }
                let c = bytes[i + 1]
                if DocsRTFInfo.isLetter(c) {
                    var j = i + 1
                    while j < n && DocsRTFInfo.isLetter(bytes[j]) && j - i <= 32 { j += 1 }
                    let word = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                    var negative = false
                    if j < n && bytes[j] == 0x2D {
                        negative = true
                        j += 1
                    }
                    let digitsStart = j
                    var value = 0
                    while j < n && bytes[j] >= 0x30 && bytes[j] <= 0x39 && j - digitsStart < 10 {
                        value = value * 10 + Int(bytes[j] - 0x30)
                        j += 1
                    }
                    let param: Int? = j > digitsStart ? (negative ? -value : value) : nil
                    if j < n && bytes[j] == 0x20 { j += 1 }
                    i = j
                    if word == "bin", let p = param, p > 0 {
                        i = min(n, i + p)
                        groupStart = false
                        continue
                    }
                    if groupStart {
                        groupStart = false
                        if word != "fldinst" && (starred || DocsRTFFallback.skippedDestinations.contains(word)) {
                            if word == "fonttbl" {
                                state.inFontTable = true
                                state.skip = true
                            } else {
                                state.skip = true
                            }
                            continue
                        }
                        if word == "fldinst" {
                            state.fieldInstruction = true
                            fieldInstructionText = ""
                            continue
                        }
                        if word == "fldrslt" {
                            state.fieldResult = true
                            continue
                        }
                    }
                    if state.skip && !state.inFontTable { continue }
                    if skipCount > 0 && word != "u" {
                        skipCount -= 1
                        continue
                    }
                    control(word, param)
                    continue
                }
                if c == 0x2A {
                    if groupStart {
                        starred = true
                    } else {
                        state.skip = true
                    }
                    i += 2
                    continue
                }
                groupStart = false
                if c == 0x27 {
                    guard i + 3 < n else { break }
                    let hex = String(decoding: bytes[(i + 2)...(i + 3)], as: UTF8.self)
                    i += 4
                    if state.skip { continue }
                    if skipCount > 0 {
                        skipCount -= 1
                        continue
                    }
                    if let v = UInt8(hex, radix: 16) { pendingBytes.append(v) }
                    continue
                }
                i += 2
                if state.skip { continue }
                switch c {
                case 0x5C, 0x7B, 0x7D:
                    if skipCount > 0 {
                        skipCount -= 1
                    } else {
                        flushBytes()
                        emit(String(UnicodeScalar(c)))
                    }
                case 0x7E:
                    flushBytes()
                    emit("\u{00A0}")
                case 0x2D:
                    flushBytes()
                    emit("\u{00AD}")
                case 0x5F:
                    flushBytes()
                    emit("\u{2011}")
                case 0x0A, 0x0D:
                    endParagraph()
                default:
                    break
                }
                continue
            }
            groupStart = false
            i += 1
            if b == 0x0D || b == 0x0A || b == 0 { continue }
            if state.skip { continue }
            if skipCount > 0 {
                skipCount -= 1
                continue
            }
            if b == 0x09 {
                flushBytes()
                emit(" ")
                continue
            }
            pendingBytes.append(b)
        }
        endParagraph()
        var samples: [DocsSizeSample] = []
        for p in paragraphs { samples.append(DocsSizeSample(size: Double(p.size), chars: p.chars, candidate: true)) }
        let levels = DocsSizeHeadings.levels(samples)
        var ids = DocsIDAllocator()
        var blocks: [DocsBlock] = []
        for p in paragraphs {
            if p.chars <= 200, let level = levels[Double(p.size)] {
                let id = ids.unique("h-\(blocks.count + 1)")
                let title = DocsHTML.plainTitle(p.text)
                blocks.append(DocsBlock(html: "<h\(level) id=\"\(id)\"\(p.align)>\(DocsHTML.stripBold(p.html))</h\(level)>", heading: DocsHeading(level: level, title: title.isEmpty ? "\u{2014}" : title, id: id), breakBefore: p.breakBefore))
            } else {
                blocks.append(DocsBlock(html: "<p\(p.align)>\(p.html)</p>", breakBefore: p.breakBefore))
            }
        }
        return DocsAttributedResult(blocks: blocks, images: images)
    }
}
