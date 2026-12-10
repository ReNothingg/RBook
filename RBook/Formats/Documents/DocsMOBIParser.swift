import Foundation

nonisolated struct MOBIHeader {
    var start: Int
    var compression = 1
    var textLength = 0
    var recordCount = 0
    var encryption = 0
    var hasMOBI = false
    var headerLength = 0
    var mobiType = 0
    var encoding = 1252
    var version = 0
    var fullName: String?
    var locale = 0
    var firstImage: Int?
    var huffOffset: Int?
    var huffCount = 0
    var exthFlags = 0
    var extraFlags = 0
    var ncxIndex: Int?
    var fdstIndex: Int?
    var fdstCount = 0
    var fragmentIndex: Int?
    var skeletonIndex: Int?
    var exth: [Int: [Data]] = [:]

    var isKF8: Bool { version >= 8 }

    static let null = 0xFFFF_FFFF

    init(db: MOBIPalmDB, start: Int) {
        self.start = start
        let r0 = db.record(start)
        compression = MOBIBytes.u16(r0, 0)
        textLength = MOBIBytes.u32(r0, 4)
        recordCount = MOBIBytes.u16(r0, 8)
        encryption = MOBIBytes.u16(r0, 12)
        guard r0.count >= 24, MOBIBytes.ascii(r0, 16, 4) == "MOBI" else { return }
        hasMOBI = true
        headerLength = MOBIBytes.u32(r0, 20)
        mobiType = MOBIBytes.u32(r0, 24)
        encoding = MOBIBytes.u32(r0, 28)
        version = MOBIBytes.u32(r0, 36)
        let fnOffset = MOBIBytes.u32(r0, 84)
        let fnLength = MOBIBytes.u32(r0, 88)
        locale = MOBIBytes.u32(r0, 92)
        func rel(_ offset: Int) -> Int? {
            let v = MOBIBytes.u32(r0, offset)
            guard v != MOBIHeader.null, v != 0 else { return nil }
            let abs = v + start
            return abs < db.count ? abs : nil
        }
        let headerEnd = 16 + headerLength
        if headerEnd >= 112 { firstImage = rel(108) }
        if headerEnd >= 120 {
            huffOffset = rel(112)
            huffCount = MOBIBytes.u32(r0, 116)
        }
        if headerEnd >= 132 { exthFlags = MOBIBytes.u32(r0, 128) }
        if headerLength >= 0xE4 && (version >= 5 || isKF8) {
            extraFlags = MOBIBytes.u16(r0, 0xF2)
        }
        if headerEnd >= 0xF8 { ncxIndex = rel(0xF4) }
        if isKF8 {
            if headerEnd >= 0xC8 {
                fdstIndex = rel(0xC0)
                fdstCount = MOBIBytes.u32(r0, 0xC4)
            }
            if headerEnd >= 0xFC { fragmentIndex = rel(0xF8) }
            if headerEnd >= 0x100 { skeletonIndex = rel(0xFC) }
        }
        let codec: String.Encoding = encoding == 65001 ? .utf8 : .windowsCP1252
        if fnLength > 0, fnLength < 4096, fnOffset + fnLength <= r0.count {
            let d = MOBIBytes.slice(r0, fnOffset, fnLength)
            fullName = String(data: d, encoding: codec) ?? String(decoding: d, as: UTF8.self)
        }
        if exthFlags & 0x40 != 0 {
            let e = headerEnd
            if MOBIBytes.ascii(r0, e, 4) == "EXTH" {
                let count = MOBIBytes.u32(r0, e + 8)
                var p = e + 12
                for _ in 0..<min(count, 4096) {
                    let type = MOBIBytes.u32(r0, p)
                    let len = MOBIBytes.u32(r0, p + 4)
                    guard len >= 8, p + len <= r0.count else { break }
                    exth[type, default: []].append(MOBIBytes.slice(r0, p + 8, len - 8))
                    p += len
                }
            }
        }
    }

    var codec: String.Encoding { encoding == 65001 ? .utf8 : .windowsCP1252 }

    func string(_ type: Int) -> String? {
        guard let d = exth[type]?.first else { return nil }
        return DocsFile.nonEmpty(String(data: d, encoding: codec) ?? String(decoding: d, as: UTF8.self))
    }

    func strings(_ type: Int) -> [String] {
        (exth[type] ?? []).compactMap { DocsFile.nonEmpty(String(data: $0, encoding: codec) ?? String(decoding: $0, as: UTF8.self)) }
    }

    func int(_ type: Int) -> Int? {
        guard let d = exth[type]?.first, d.count >= 1, d.count <= 4 else { return nil }
        var v = 0
        for b in d { v = (v << 8) | Int(b) }
        return v
    }

    func decode(_ bytes: [UInt8]) -> String {
        if encoding == 65001 { return String(decoding: bytes, as: UTF8.self) }
        return String(decoding: DocsTextEncoding.transcodeSingleByte(Data(bytes), encoding: .windowsCP1252), as: UTF8.self)
    }
}

nonisolated enum DocsMOBIParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.mobi, .azw3]

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let data = try DocsFile.read(url)
        let book = try MOBIBook(data: data)
        return book.metadata(includeCover: true)
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let data = try DocsFile.read(url)
        let book = try MOBIBook(data: data)
        return .reflowable(try book.document())
    }
}

nonisolated final class MOBIBook {
    let db: MOBIPalmDB
    let primary: MOBIHeader
    let kf8: MOBIHeader?
    let isPalmDOC: Bool

    init(data: Data) throws {
        if data.count >= 4, MOBIBytes.ascii(data, 0, 3) == "TPZ" {
            throw DocumentError.unsupportedFormat("Topaz")
        }
        db = try MOBIPalmDB(data: data)
        let ident = db.type + db.creator
        guard ident == "BOOKMOBI" || ident == "TEXtREAd" || db.creator == "MOBI" || ident == "TEXtTlDc" else {
            throw DocumentError.unsupportedFormat(ident.trimmingCharacters(in: .controlCharacters))
        }
        let first = MOBIHeader(db: db, start: 0)
        primary = first
        isPalmDOC = !first.hasMOBI
        if first.hasMOBI && first.encryption != 0 { throw DocumentError.encrypted }
        if first.hasMOBI && MOBIBytes.ascii(db.recordPrefix(1, 4), 0, 4) == "%MOP" { throw DocumentError.unsupportedFormat("Kindle Print Replica") }
        if first.isKF8 {
            kf8 = first
        } else if let boundary = first.int(121), boundary > 0, boundary < db.count {
            let h = MOBIHeader(db: db, start: boundary)
            kf8 = (h.hasMOBI && h.isKF8 && h.encryption == 0) ? h : nil
        } else {
            kf8 = nil
        }
    }

    var resourceBase: Int? {
        if let k = kf8, k.start == 0 { return k.firstImage }
        return primary.firstImage ?? kf8?.firstImage
    }

    func metadata(includeCover: Bool) -> BookMetadata {
        var meta = BookMetadata()
        if isPalmDOC {
            meta.title = DocsFile.nonEmpty(db.name.replacingOccurrences(of: "_", with: " "))
            return meta
        }
        let h = kf8 ?? primary
        let src = [h, primary]
        func first(_ type: Int) -> String? {
            for s in src { if let v = s.string(type) { return v } }
            return nil
        }
        meta.title = first(503) ?? DocsFile.nonEmpty(primary.fullName) ?? DocsFile.nonEmpty(db.name.replacingOccurrences(of: "_", with: " "))
        var authors: [String] = []
        for a in (h.strings(100).isEmpty ? primary.strings(100) : h.strings(100)) {
            for part in a.components(separatedBy: CharacterSet(charactersIn: ";&")) {
                let t = part.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty && !authors.contains(t) { authors.append(t) }
            }
        }
        meta.authors = authors
        meta.publisher = first(101)
        if let d = first(103) {
            let text = d.contains("<") ? HTMLTextExtractor.plainText(fromHTML: "<body>" + d) : HTMLTextExtractor.decodeEntities(d)
            meta.summary = DocsFile.nonEmpty(text)
        }
        meta.identifier = first(104)
        var genres: [String] = []
        for s in (h.strings(105).isEmpty ? primary.strings(105) : h.strings(105)) {
            for part in s.components(separatedBy: ";") {
                let t = part.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty && !genres.contains(t) { genres.append(t) }
            }
        }
        meta.genres = genres
        meta.year = DocsFile.year(from: first(106))
        meta.language = first(524) ?? MOBIBook.language(fromLocale: primary.locale)
        if includeCover { meta.coverImageData = coverData() }
        return meta
    }

    static func language(fromLocale locale: Int) -> String? {
        let map: [Int: String] = [
            1: "ar", 2: "bg", 3: "ca", 4: "zh", 5: "cs", 6: "da", 7: "de", 8: "el", 9: "en", 10: "es", 11: "fi", 12: "fr",
            13: "he", 14: "hu", 15: "is", 16: "it", 17: "ja", 18: "ko", 19: "nl", 20: "no", 21: "pl", 22: "pt", 24: "ro",
            25: "ru", 26: "hr", 27: "sk", 28: "sq", 29: "sv", 30: "th", 31: "tr", 32: "ur", 33: "id", 34: "uk", 35: "be",
            36: "sl", 37: "et", 38: "lv", 39: "lt", 41: "fa", 42: "vi", 43: "hy", 44: "az", 45: "eu", 54: "af", 55: "ka",
            57: "hi", 62: "ms", 63: "kk", 65: "sw", 67: "uz", 68: "tt", 69: "bn", 70: "pa", 71: "gu", 73: "ta", 74: "te",
            75: "kn", 76: "ml", 77: "as", 78: "mr", 79: "sa"
        ]
        return map[locale & 0xFF]
    }

    func isImageRecord(_ i: Int) -> Bool {
        DocsImageType.detect(db.recordPrefix(i, 64)) != nil
    }

    func coverData() -> Data? {
        var candidates: [Int] = []
        guard let base = resourceBase else { return nil }
        for h in [kf8, primary].compactMap({ $0 }) {
            if let c = h.int(201), c != MOBIHeader.null { candidates.append(base + c) }
        }
        if let uri = (kf8 ?? primary).string(129), let r = uri.range(of: "kindle:embed:") {
            let code = uri[r.upperBound...].prefix(while: { $0.isLetter || $0.isNumber })
            if let n = MOBIBytes.fromBase32(code), n > 0 { candidates.append(base + n - 1) }
        }
        for h in [kf8, primary].compactMap({ $0 }) {
            if let t = h.int(202), t != MOBIHeader.null { candidates.append(base + t) }
        }
        for c in candidates where c > 0 && c < db.count {
            let d = db.record(c)
            if let t = DocsImageType.detect(d), t.ext != "svg" { return d }
        }
        if base < db.count {
            let d = db.record(base)
            if let t = DocsImageType.detect(d), t.ext != "svg", d.count > 2048 { return d }
        }
        return nil
    }

    func textBytes(_ h: MOBIHeader) throws -> [UInt8] {
        var out: [UInt8] = []
        let available = max(0, db.count - h.start - 1)
        let expected = h.textLength > 0 ? h.textLength : min(h.recordCount, available) * 4096
        out.reserveCapacity(min(expected, min(h.recordCount, available) * 8192, 64 * 1024 * 1024) + 4096)
        let outputLimit = max(h.textLength, min(h.recordCount, available) * 4096) + 1024 * 1024
        var huff: MOBIHuffReader?
        if h.compression == 17480 {
            guard let offset = h.huffOffset, h.huffCount > 0 else { throw DocumentError.corrupted("Missing HUFF/CDIC records.") }
            var records: [Data] = []
            for i in 0..<min(h.huffCount, 512) where offset + i < db.count {
                records.append(db.record(offset + i))
            }
            huff = try MOBIHuffReader(records: records)
        } else if h.compression != 1 && h.compression != 2 {
            throw DocumentError.unsupportedFormat("Mobipocket compression \(h.compression)")
        }
        let flags = h.hasMOBI ? h.extraFlags : 0
        let count = min(h.recordCount, db.count - h.start - 1)
        guard count > 0 else { return [] }
        for i in 1...count {
            let rec = db.recordBytes(h.start + i)
            if rec.isEmpty { continue }
            let body = MOBIDecompress.stripTrailing(rec, flags: flags)
            switch h.compression {
            case 1: out.append(contentsOf: body)
            case 2: MOBIDecompress.palmDOC(body, into: &out)
            default:
                if let huff { try huff.unpack(body, into: &out, limit: outputLimit) }
            }
            if out.count > outputLimit { break }
        }
        if h.textLength > 0 && out.count > h.textLength { out.removeSubrange(h.textLength...) }
        return out
    }

    func document() throws -> ReflowableDocument {
        var meta = metadata(includeCover: false)
        if isPalmDOC {
            let raw = try textBytes(primary)
            let data = Data(raw)
            let detection = DocsTextEncoding.detect(data)
            let utf8 = DocsTextEncoding.utf8Bytes(data, detection: detection)
            if meta.language == nil { meta.language = DocsLanguage.detect(String(decoding: utf8.prefix(12_000), as: UTF8.self)) }
            return DocsPlainText.makeDocument(utf8: utf8, metadata: meta)
        }
        let rtl = ((kf8 ?? primary).string(527) ?? primary.string(527))?.lowercased() == "rtl"
        if let k = kf8 {
            if let doc = try? KF8Builder(book: self, header: k).build(metadata: meta, rtl: rtl), !doc.chapters.isEmpty {
                return doc
            }
            if k.start == 0 {
                let raw = try textBytes(k)
                return rawFallback(raw, header: k, meta: meta)
            }
        }
        meta.language = meta.language ?? MOBIBook.language(fromLocale: primary.locale)
        return try MOBI6Builder(book: self, header: primary).build(metadata: meta, rtl: rtl)
    }

    func rawFallback(_ raw: [UInt8], header: MOBIHeader, meta: BookMetadata) -> ReflowableDocument {
        let html = header.decode(raw)
        var text = HTMLTextExtractor.plainText(fromHTML: "<body>" + html)
        if text.isEmpty { text = html }
        return DocsPlainText.makeDocument(utf8: Array(text.utf8), metadata: meta)
    }

    func imagePath(resourceIndex n: Int, prefix: String = "images/") -> String? {
        guard let base = resourceBase, n >= 1 else { return nil }
        let rec = base + n - 1
        guard rec < db.count else { return nil }
        let head = db.recordPrefix(rec, 64)
        if let t = DocsImageType.detect(head) { return String(format: "%@%05d.%@", prefix, n, t.ext) }
        if MOBIBytes.ascii(head, 0, 4) == "FONT" { return String(format: "fonts/%05d.font", n) }
        return nil
    }
}

nonisolated final class MOBIResourceProvider: ResourceProvider, @unchecked Sendable {
    let db: MOBIPalmDB
    let resourceBase: Int?
    let files: [String: Data]
    let types: [String: String]
    private let cache = NSCache<NSString, NSData>()

    init(db: MOBIPalmDB, resourceBase: Int?, files: [String: Data], types: [String: String] = [:]) {
        self.db = db
        self.resourceBase = resourceBase
        var normalized: [String: Data] = [:]
        for (k, v) in files { normalized[ZipPath.normalize(k)] = v }
        self.files = normalized
        self.types = types
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    private func resourceNumber(_ path: String) -> Int? {
        let name = (path as NSString).lastPathComponent
        let digits = name.prefix(while: { $0.isNumber })
        return Int(digits)
    }

    func data(at path: String) -> Data? {
        let n = ZipPath.normalize(path)
        if let d = files[n] { return d }
        guard let base = resourceBase, let num = resourceNumber(n), num >= 1 else { return nil }
        let rec = base + num - 1
        guard rec < db.count else { return nil }
        if let hit = cache.object(forKey: n as NSString) { return hit as Data }
        var d = db.record(rec)
        guard !d.isEmpty else { return nil }
        if n.hasPrefix("fonts/") {
            guard let font = MOBIFont.decode(d) else { return nil }
            d = font
        }
        cache.setObject(d as NSData, forKey: n as NSString, cost: d.count)
        return d
    }

    func mimeType(at path: String) -> String {
        let n = ZipPath.normalize(path)
        if let t = types[n] { return t }
        if n.hasPrefix("fonts/"), let d = data(at: n) {
            if d.count >= 4, MOBIBytes.ascii(d, 0, 4) == "OTTO" { return "font/otf" }
            if d.count >= 4, MOBIBytes.ascii(d, 0, 4) == "wOFF" { return "font/woff" }
            return "font/ttf"
        }
        return MimeTypes.mimeType(forPath: n)
    }
}

nonisolated enum MOBIFont {
    static func decode(_ d: Data) -> Data? {
        guard d.count >= 24, MOBIBytes.ascii(d, 0, 4) == "FONT" else { return nil }
        let declared = MOBIBytes.u32(d, 4)
        let usize = declared > 0 && declared <= 32 * 1024 * 1024 ? declared : 0
        let flags = MOBIBytes.u32(d, 8)
        let dstart = MOBIBytes.u32(d, 12)
        let xorLen = MOBIBytes.u32(d, 16)
        let xorStart = MOBIBytes.u32(d, 20)
        guard dstart < d.count else { return nil }
        var font = [UInt8](d[(d.startIndex + dstart)...])
        if flags & 0x2 != 0, xorLen > 0, xorStart + xorLen <= d.count {
            let key = [UInt8](d[(d.startIndex + xorStart)..<(d.startIndex + xorStart + xorLen)])
            let n = min(1040, font.count)
            for i in 0..<n { font[i] ^= key[i % key.count] }
        }
        if flags & 0x1 != 0 {
            guard font.count > 2 else { return nil }
            let deflated = Data(font[2...])
            guard let inflated = try? ZipArchive.inflate(deflated, expectedSize: usize), !inflated.isEmpty, inflated.count <= 64 * 1024 * 1024 else { return nil }
            return inflated
        }
        return Data(font)
    }
}

nonisolated struct MOBI6Builder {
    let book: MOBIBook
    let header: MOBIHeader

    static let pageBreakSentinel = "\u{1}RBPB\u{1}"

    func fileposRefs(_ raw: [UInt8]) -> [Int] {
        var out = Set<Int>()
        let needle: [UInt8] = Array("filepos=".utf8)
        let n = raw.count, m = needle.count
        guard n > m else { return [] }
        var i = 0
        while i <= n - m {
            if raw[i] == 0x66 || raw[i] == 0x46 {
                var match = true
                for k in 0..<m where (raw[i + k] | 0x20) != (needle[k] | 0x20) {
                    match = false
                    break
                }
                if match {
                    var j = i + m
                    if j < n && (raw[j] == 0x22 || raw[j] == 0x27) { j += 1 }
                    var v = 0
                    var digits = 0
                    while j < n && raw[j] >= 0x30 && raw[j] <= 0x39 && digits < 10 {
                        v = v * 10 + Int(raw[j] - 0x30)
                        j += 1
                        digits += 1
                    }
                    if digits > 0 { out.insert(v) }
                    i = j
                    continue
                }
            }
            i += 1
        }
        return out.sorted()
    }

    func insertAnchors(_ raw: [UInt8], positions: [Int]) -> [UInt8] {
        guard !positions.isEmpty else { return raw }
        var out: [UInt8] = []
        out.reserveCapacity(raw.count + positions.count * 32)
        var pos = 0
        let n = raw.count
        func find(_ byte: UInt8, from start: Int) -> Int {
            var k = start
            let limit = min(n, start + 1_048_576)
            while k < limit {
                if raw[k] == byte { return k }
                k += 1
            }
            return -1
        }
        for p in positions where p > 0 {
            var end = min(p, n)
            if end < n {
                let l = find(0x3C, from: end)
                let r = find(0x3E, from: end)
                if r >= 0 && (r < l || l == end || l < 0) {
                    end = r + 1
                }
            }
            if end < pos { end = pos }
            out.append(contentsOf: raw[pos..<end])
            out.append(contentsOf: Array("<a id=\"filepos\(p)\"></a>".utf8))
            pos = end
        }
        if pos < n { out.append(contentsOf: raw[pos..<n]) }
        return out
    }

    func ncxEntries() -> [(pos: Int, label: String, level: Int)] {
        guard let idx = header.ncxIndex else { return [] }
        let (entries, cncx) = MOBIIndex.read(book.db, index: idx)
        var out: [(Int, String, Int)] = []
        for e in entries {
            guard let pos = e.tags[1]?.first else { continue }
            var label = ""
            if let off = e.tags[3]?.first, let bytes = cncx[off] { label = header.decode(bytes) }
            let level = e.tags[4]?.first ?? 0
            let clean = DocsHTML.plainTitle(HTMLTextExtractor.decodeEntities(label))
            if !clean.isEmpty { out.append((pos, clean, level)) }
        }
        return out
    }

    func build(metadata: BookMetadata, rtl: Bool) throws -> ReflowableDocument {
        let raw = try book.textBytes(header)
        guard !raw.isEmpty else { throw DocumentError.corrupted("The book contains no text.") }
        let ncx = ncxEntries()
        var positions = Set(fileposRefs(raw))
        for e in ncx { positions.insert(e.pos) }
        let anchored = insertAnchors(raw, positions: positions.sorted())
        let html = header.decode(anchored)
        var guideTOC: Int?
        if let headEnd = html.range(of: "<body", options: .caseInsensitive) {
            let head = String(html[..<headEnd.lowerBound])
            var scanner = DocsMarkupScanner(head)
            while let t = scanner.next() {
                if case .tag(let tag, _) = t, tag.name == "reference", (tag.attr("type") ?? "").lowercased() == "toc",
                   let fp = tag.attr("filepos").flatMap({ Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))) }) {
                    guideTOC = fp
                }
            }
        }
        var body = html
        if let b = DocsMarkup.extractElementContent(html, tag: "body") { body = b.content }
        var headingCounter = 0
        let converted = DocsMarkup.rewrite(Array(body.utf8)) { tag in
            if tag.name == "mbp:pagebreak" { return tag.isEnd ? .unwrap : .replace(MOBI6Builder.pageBreakSentinel) }
            if tag.name.hasPrefix("mbp:") || tag.name == "font" || tag.name == "guide" || tag.name == "reference" { return .unwrap }
            switch tag.name {
            case "script", "style", "head", "object", "embed", "iframe":
                return .remove
            case "html", "body", "meta", "link", "title", "basefont":
                return .unwrap
            default:
                break
            }
            if tag.isEnd { return .keep }
            var attrs: [(name: String, value: String?)] = []
            for a in tag.attributes {
                let n = a.name.lowercased()
                switch n {
                case "filepos":
                    if tag.name == "a", let v = a.value, let p = Int(v.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))) {
                        attrs.append(("href", "#filepos\(p)"))
                    }
                case "recindex", "hirecindex", "lowrecindex":
                    if tag.name == "img", !attrs.contains(where: { $0.name == "src" }), let v = a.value, let num = Int(v), let path = book.imagePath(resourceIndex: num) {
                        attrs.append(("src", path))
                    }
                case "href":
                    if let v = a.value, !v.lowercased().hasPrefix("javascript:") { attrs.append(("href", v)) }
                case "id", "alt", "title", "align", "colspan", "rowspan", "start", "type", "value", "dir", "lang", "src":
                    attrs.append((n, a.value))
                case "name":
                    if tag.name == "a", let v = a.value, !tag.hasAttr("id") { attrs.append(("id", v)) }
                default:
                    break
                }
            }
            if tag.name == "img" && !attrs.contains(where: { $0.name == "src" }) { return .remove }
            if ["h1", "h2", "h3"].contains(tag.name) && !attrs.contains(where: { $0.name == "id" }) {
                headingCounter += 1
                attrs.append(("id", "rb-h\(headingCounter)"))
            }
            tag.attributes = attrs
            return .modified
        }
        var chunks = converted.components(separatedBy: MOBI6Builder.pageBreakSentinel)
        chunks = mergeAndSplit(chunks)
        var sources: [DocsChapterSource] = []
        for chunk in chunks {
            let headings = DocsHTMLParser.headings(in: chunk, levels: ["h1": 1, "h2": 2, "h3": 3])
            sources.append(DocsChapterSource(title: headings.first?.title, body: chunk, headings: headings, leadingHeadingID: DocsHTMLParser.leadingHeadingID(chunk)))
        }
        var idMap: [String: Int] = [:]
        for (i, s) in sources.enumerated() {
            for id in DocsBookAssembler.collectIDs(s.body) where idMap[id] == nil { idMap[id] = i }
        }
        var toc: [TOCEntry] = []
        if !ncx.isEmpty {
            let minLevel = ncx.map { $0.level }.min() ?? 0
            for e in ncx {
                guard let ci = idMap["filepos\(e.pos)"] else { continue }
                toc.append(TOCEntry(id: toc.count, title: e.label, level: max(0, e.level - minLevel), index: ci, fragment: "filepos\(e.pos)"))
            }
        }
        if toc.isEmpty, let tp = guideTOC, let ci = idMap["filepos\(tp)"] {
            toc = tocFromGuidePage(sources[ci].body, anchor: "filepos\(tp)", idMap: idMap)
        }
        var sourcesForBuild = sources
        if !toc.isEmpty {
            for i in sourcesForBuild.indices {
                sourcesForBuild[i].headings = []
                if let entry = toc.first(where: { $0.index == i }) { sourcesForBuild[i].title = entry.title }
            }
        }
        let built = DocsBookAssembler.build(chapters: sourcesForBuild, hrefPrefix: "part", bookTitle: metadata.title, language: metadata.language)
        let finalTOC = toc.isEmpty ? built.toc : toc
        let provider = MOBIResourceProvider(db: book.db, resourceBase: book.resourceBase, files: built.files)
        let css = DocsHTML.baseCSS + "\np[height]{margin-top:0}\nblockquote{margin-inline:1.5em}\n"
        return ReflowableDocument(metadata: metadata, chapters: built.chapters, toc: finalTOC, resources: provider, extraCSS: css, isRightToLeft: rtl, language: metadata.language)
    }

    func tocFromGuidePage(_ body: String, anchor: String, idMap: [String: Int]) -> [TOCEntry] {
        guard let r = body.range(of: "id=\"\(anchor)\"") else { return [] }
        let tail = String(body[r.upperBound...])
        var scanner = DocsMarkupScanner(tail)
        var out: [TOCEntry] = []
        var seen = Set<String>()
        var current: String?
        var text = ""
        var looseText = 0
        scan: while let token = scanner.next() {
            switch token {
            case .tag(let t, _):
                if t.name == "a" && !t.isEnd, let href = t.attr("href"), href.hasPrefix("#filepos") {
                    current = String(href.dropFirst())
                    text = ""
                } else if t.name == "a" && t.isEnd, let c = current {
                    let title = DocsHTML.plainTitle(HTMLTextExtractor.decodeEntities(text))
                    if !title.isEmpty, let ci = idMap[c], !seen.contains(c) {
                        seen.insert(c)
                        out.append(TOCEntry(id: out.count, title: title, level: 0, index: ci, fragment: c))
                        looseText = 0
                    }
                    current = nil
                } else if !t.isEnd, ["h1", "h2", "h3"].contains(t.name), out.count >= 2 {
                    break scan
                }
            case .text(let r):
                if current != nil {
                    text += scanner.string(r)
                } else {
                    looseText += DocsHTML.collapseWhitespace(scanner.string(r)).count
                    if looseText > 400 && !out.isEmpty { break scan }
                }
            default:
                break
            }
        }
        return out.count >= 2 ? out : []
    }

    static func visibleWeight(_ s: String) -> Int {
        let b = Array(s.utf8)
        var i = 0
        var count = 0
        while i < b.count {
            if b[i] == 0x3C {
                if i + 3 < b.count {
                    let a = b[i + 1] | 0x20, c = b[i + 2] | 0x20, d = b[i + 3] | 0x20
                    if (a == 0x69 && c == 0x6D && d == 0x67) || (a == 0x73 && c == 0x76 && d == 0x67) { count += 1500 }
                }
                while i < b.count && b[i] != 0x3E { i += 1 }
                i += 1
                continue
            }
            if b[i] > 0x20 { count += 1 }
            i += 1
        }
        return count
    }

    func mergeAndSplit(_ chunks: [String]) -> [String] {
        var merged: [String] = []
        var pending = ""
        var weight = 0
        for c in chunks {
            pending += c
            weight += MOBI6Builder.visibleWeight(c)
            if weight >= 1500 || pending.utf8.count > 60_000 {
                merged.append(pending)
                pending = ""
                weight = 0
            }
        }
        if !pending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if merged.isEmpty {
                merged.append(pending)
            } else {
                merged[merged.count - 1] += pending
            }
        }
        if merged.isEmpty { merged = [""] }
        var out: [String] = []
        for m in merged {
            if m.utf8.count > 150_000 {
                out.append(contentsOf: DocsHTMLSplitter.split(m, options: .init(splitAtHeadings: false, headingLevels: [], minChunkBytes: 0, maxChunkBytes: 150_000)))
            } else {
                out.append(m)
            }
        }
        return out
    }
}
