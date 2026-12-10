import Foundation

nonisolated struct DocsRelationship {
    var id: String
    var type: String
    var target: String
    var external: Bool
}

nonisolated enum DocsPackage {
    static func openZip(_ url: URL) throws -> ZipArchive {
        let data = try DocsFile.read(url)
        if DocsFile.isCompoundFile(data) { throw DocumentError.encrypted }
        guard ZipArchive.isZip(data), isSafeZip(data) else { throw DocumentError.corrupted("The document is not a valid ZIP package.") }
        return try ZipArchive(data: data)
    }

    static func isSafeZip(_ data: Data) -> Bool {
        let count = data.count
        guard count >= 22 else { return false }
        var eocd = -1
        var pos = count - 22
        let minPos = max(0, count - 65557)
        while pos >= minPos {
            if readUInt32(data, pos) == 0x06054b50 {
                eocd = pos
                break
            }
            pos -= 1
        }
        guard eocd >= 0 else { return false }
        let entries = readUInt16(data, eocd + 10)
        let cdSize = readUInt32(data, eocd + 12)
        let cdOffset = readUInt32(data, eocd + 16)
        if entries == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF {
            let locator = eocd - 20
            guard locator >= 0, readUInt32(data, locator) == 0x07064b50 else { return true }
            let z64 = readUInt64(data, locator + 8)
            guard z64 < UInt64(count) else { return false }
            let z = Int(z64)
            guard z + 56 <= count, readUInt32(data, z) == 0x06064b50 else { return true }
            let size64 = readUInt64(data, z + 40)
            let offset64 = readUInt64(data, z + 48)
            guard size64 <= UInt64(count), offset64 <= UInt64(count) else { return false }
        }
        return true
    }

    static let maxEntrySize: UInt64 = 256 * 1024 * 1024

    static func data(_ zip: ZipArchive, _ path: String) -> Data? {
        let total = UInt64(zip.data.count)
        guard let entry = zip.entry(at: path), !entry.isDirectory, entry.uncompressedSize <= maxEntrySize,
              entry.compressedSize <= total, entry.localHeaderOffset < total else { return nil }
        if entry.method == 8 && entry.compressedSize > 0 && entry.uncompressedSize / max(entry.compressedSize, 1) > 1200 { return nil }
        return try? zip.extract(entry)
    }

    static func xml(_ zip: ZipArchive, _ path: String) -> DocsXMLElement? {
        guard let data = data(zip, path) else { return nil }
        return DocsXMLTreeBuilder.parse(data)
    }

    static func relsPath(for part: String) -> String {
        let dir = ZipPath.directory(of: part)
        let name = (part as NSString).lastPathComponent
        return dir.isEmpty ? "_rels/\(name).rels" : "\(dir)/_rels/\(name).rels"
    }

    static func relationships(_ zip: ZipArchive, for part: String) -> [String: DocsRelationship] {
        let path = part.isEmpty ? "_rels/.rels" : relsPath(for: part)
        guard let root = xml(zip, path) else { return [:] }
        var out: [String: DocsRelationship] = [:]
        for r in root.all("Relationship") {
            guard let id = r.attr("Id"), let target = r.attr("Target") else { continue }
            let external = (r.attr("TargetMode") ?? "").lowercased() == "external"
            let resolved: String
            if external {
                resolved = target
            } else if target.hasPrefix("/") {
                resolved = ZipPath.normalize(target)
            } else {
                resolved = ZipPath.resolve(target, against: part.isEmpty ? "x" : part)
            }
            out[id] = DocsRelationship(id: id, type: r.attr("Type") ?? "", target: resolved, external: external)
        }
        return out
    }

    static func target(_ rels: [String: DocsRelationship], typeSuffix: String) -> String? {
        rels.values.first { $0.type.hasSuffix(typeSuffix) && !$0.external }?.target
    }
}

nonisolated enum DocsDOCXParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.docx]

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let zip = try DocsPackage.openZip(url)
        return metadata(zip, includeCover: true)
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let zip = try DocsPackage.openZip(url)
        if zip.contains("EncryptedPackage") { throw DocumentError.encrypted }
        var meta = metadata(zip, includeCover: false)
        let converter = DocsDOCXConverter(zip: zip)
        let result = try converter.convert()
        if meta.language == nil { meta.language = DocsLanguage.detect(blocks: result.blocks) ?? result.language }
        let hasSplitHeadings = result.blocks.contains { ($0.heading?.level ?? 99) <= 1 }
        let h1Count = result.blocks.filter { $0.heading?.level == 1 }.count
        let policy = DocsChapterPolicy(splitThreshold: 100_000, splitLevel: h1Count > 1 ? 1 : 2, minChapterBytes: 2_000, maxChapterBytes: 150_000, splitAtPageBreaks: !hasSplitHeadings)
        var sources = DocsBookAssembler.group(blocks: result.blocks, policy: policy)
        if sources.isEmpty { sources = [DocsChapterSource(title: meta.title, body: "", headings: [], leadingHeadingID: nil)] }
        if let notes = result.notes { sources.append(notes) }
        let built = DocsBookAssembler.build(chapters: sources, hrefPrefix: "rbook-chapter-", bookTitle: meta.title, language: meta.language)
        let provider = DocsCompositeProvider(files: built.files, fallback: DocsZipProvider(archive: zip))
        return .reflowable(ReflowableDocument(metadata: meta, chapters: built.chapters, toc: built.toc, resources: provider, extraCSS: DocsHTML.baseCSS, isRightToLeft: DocsLanguage.isRightToLeft(meta.language), language: meta.language))
    }

    static func metadata(_ zip: ZipArchive, includeCover: Bool) -> BookMetadata {
        var meta = BookMetadata()
        let rootRels = DocsPackage.relationships(zip, for: "")
        let corePath = DocsPackage.target(rootRels, typeSuffix: "/core-properties") ?? "docProps/core.xml"
        if let core = DocsPackage.xml(zip, corePath) {
            var genres: [String] = []
            for child in core.elements {
                let value = child.textContent
                switch child.name {
                case "title": meta.title = DocsFile.nonEmpty(value)
                case "creator":
                    meta.authors = DocsFile.splitNames(value)
                case "description": meta.summary = DocsFile.nonEmpty(value)
                case "subject":
                    if let s = DocsFile.nonEmpty(value) { genres.insert(s, at: 0) }
                case "keywords": genres.append(contentsOf: DocsFile.splitKeywords(value))
                case "category":
                    if let s = DocsFile.nonEmpty(value) { genres.append(s) }
                case "language": meta.language = DocsFile.nonEmpty(value)
                case "created": meta.year = DocsFile.year(from: value)
                case "identifier": meta.identifier = DocsFile.nonEmpty(value)
                default: break
                }
            }
            var unique: [String] = []
            for g in genres where !unique.contains(g) { unique.append(g) }
            meta.genres = unique
        }
        let appPath = DocsPackage.target(rootRels, typeSuffix: "/extended-properties") ?? "docProps/app.xml"
        if let app = DocsPackage.xml(zip, appPath), let pages = app.first("Pages"), let n = Int(pages.textContent.trimmingCharacters(in: .whitespaces)), n > 0 {
            meta.pageCount = n
        }
        if includeCover {
            let thumbPath = DocsPackage.target(rootRels, typeSuffix: "/thumbnail") ?? "docProps/thumbnail.jpeg"
            if let d = DocsPackage.data(zip, thumbPath), let t = DocsImageType.detect(d), t.ext != "svg" {
                meta.coverImageData = d
            }
        }
        return meta
    }
}

nonisolated struct DocsDOCXResult {
    var blocks: [DocsBlock]
    var notes: DocsChapterSource?
    var language: String?
}

nonisolated struct DocsDOCXStyle {
    var id: String
    var name: String
    var type: String
    var basedOn: String?
    var outline: Int?
    var numId: String?
    var ilvl: Int?
    var on: DocsRunFormat = []
    var off: DocsRunFormat = []
    var caps: Bool?
    var jc: String?
    var size: Int?
}

nonisolated enum DocsDOCXParagraphKind: Equatable {
    case normal
    case heading(Int)
    case title
    case subtitle
    case quote
    case code
}

nonisolated struct DocsDOCXLevel {
    var format: String
    var start: Int
}

nonisolated final class DocsDOCXConverter {
    let zip: ZipArchive
    var styles: [String: DocsDOCXStyle] = [:]
    var defaultParagraphStyle: String?
    var abstractLevels: [String: [Int: DocsDOCXLevel]] = [:]
    var numToAbstract: [String: String] = [:]
    var numOverrides: [String: [Int: Int]] = [:]
    var footnotes: [String: DocsXMLElement] = [:]
    var endnotes: [String: DocsXMLElement] = [:]
    var footnoteRels: [String: DocsRelationship] = [:]
    var endnoteRels: [String: DocsRelationship] = [:]
    var noteOrder: [(kind: String, id: String, number: Int)] = []
    var noteNumbers: [String: Int] = [:]
    var footnoteCounter = 0
    var endnoteCounter = 0
    var ids = DocsIDAllocator()
    var language: String?
    var kindCache: [String: DocsDOCXParagraphKind] = [:]
    var defaultSize = 20
    var sizeLevels: [Double: Int] = [:]
    var listCounters: [String: [Int: Int]] = [:]

    struct Field {
        var instr: String = ""
        var inResult = false
        var link: String?
        var hidden = false
    }

    struct Context {
        var rels: [String: DocsRelationship]
        var nested: Bool
    }

    nonisolated final class Sink {
        var blocks: [DocsBlock] = []
        var list = DocsListStack()
        var quote: [String] = []
        var code: [String] = []
        var pendingBreak = false
        var pendingAnchors: [String] = []

        func flushList() {
            if let html = list.flush() { append(DocsBlock(html: html)) }
        }

        func flushQuote() {
            guard !quote.isEmpty else { return }
            let html = "<blockquote>" + quote.joined() + "</blockquote>"
            quote = []
            append(DocsBlock(html: html))
        }

        func flushCode() {
            guard !code.isEmpty else { return }
            let html = "<pre><code>" + code.joined(separator: "\n") + "</code></pre>"
            code = []
            append(DocsBlock(html: html))
        }

        func flushAll() {
            flushList()
            flushQuote()
            flushCode()
        }

        func append(_ block: DocsBlock) {
            var b = block
            if pendingBreak {
                b.breakBefore = true
                pendingBreak = false
            }
            if !pendingAnchors.isEmpty {
                b.html = pendingAnchors.map { "<a id=\"\($0)\"></a>" }.joined() + b.html
                pendingAnchors = []
            }
            blocks.append(b)
        }
    }

    init(zip: ZipArchive) {
        self.zip = zip
    }

    func convert() throws -> DocsDOCXResult {
        let rootRels = DocsPackage.relationships(zip, for: "")
        let mainPath = DocsPackage.target(rootRels, typeSuffix: "/officeDocument") ?? "word/document.xml"
        guard let document = DocsPackage.xml(zip, mainPath) ?? DocsPackage.xml(zip, "word/document.xml") else {
            throw DocumentError.corrupted("The main document part is missing.")
        }
        let rels = DocsPackage.relationships(zip, for: mainPath)
        if let stylesPath = DocsPackage.target(rels, typeSuffix: "/styles") ?? (zip.contains("word/styles.xml") ? "word/styles.xml" : nil), let s = DocsPackage.xml(zip, stylesPath) {
            loadStyles(s)
        }
        if let numPath = DocsPackage.target(rels, typeSuffix: "/numbering"), let n = DocsPackage.xml(zip, numPath) {
            loadNumbering(n)
        }
        if let fnPath = DocsPackage.target(rels, typeSuffix: "/footnotes"), let f = DocsPackage.xml(zip, fnPath) {
            for note in f.all("footnote") where note.attr("w:type") == nil || note.attr("w:type") == "normal" {
                if let id = note.attr("w:id") { footnotes[id] = note }
            }
            footnoteRels = DocsPackage.relationships(zip, for: fnPath)
        }
        if let enPath = DocsPackage.target(rels, typeSuffix: "/endnotes"), let e = DocsPackage.xml(zip, enPath) {
            for note in e.all("endnote") where note.attr("w:type") == nil || note.attr("w:type") == "normal" {
                if let id = note.attr("w:id") { endnotes[id] = note }
            }
            endnoteRels = DocsPackage.relationships(zip, for: enPath)
        }
        let body = document.first("body") ?? document
        computeSizeLevels(body)
        let sink = Sink()
        var fields: [Field] = []
        convertBlocks(body.elements, sink: sink, context: Context(rels: rels, nested: false), fields: &fields)
        sink.flushAll()
        let notes = buildNotes()
        return DocsDOCXResult(blocks: sink.blocks, notes: notes, language: language)
    }

    static func flag(_ el: DocsXMLElement?) -> Bool? {
        guard let el else { return nil }
        guard let v = el.attr("w:val")?.lowercased() else { return true }
        return !(v == "0" || v == "false" || v == "off" || v == "none")
    }

    static func runProps(_ rPr: DocsXMLElement?) -> (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?) {
        var on: DocsRunFormat = []
        var off: DocsRunFormat = []
        var caps: Bool?
        guard let rPr else { return (on, off, caps) }
        func toggle(_ name: String, _ f: DocsRunFormat) {
            if let v = flag(rPr.first(name)) {
                if v { on.insert(f) } else { off.insert(f) }
            }
        }
        toggle("b", .bold)
        toggle("i", .italic)
        toggle("strike", .strike)
        toggle("dstrike", .strike)
        toggle("smallCaps", .smallCaps)
        if let u = rPr.first("u") {
            let v = (u.attr("w:val") ?? "single").lowercased()
            if v == "none" || v == "0" { off.insert(.underline) } else { on.insert(.underline) }
        }
        if let va = rPr.first("vertAlign")?.attr("w:val") {
            if va == "superscript" { on.insert(.superscript) }
            else if va == "subscript" { on.insert(.subscript_) }
            else { off.formUnion([.superscript, .subscript_]) }
        }
        if let fonts = rPr.first("rFonts") {
            let name = (fonts.attr("w:ascii") ?? fonts.attr("w:hAnsi") ?? "").lowercased()
            if name.contains("courier") || name.contains("consolas") || name.contains("mono") || name.contains("menlo") || name.contains("lucida console") {
                on.insert(.code)
            }
        }
        if let c = flag(rPr.first("caps")) { caps = c }
        return (on, off, caps)
    }

    func loadStyles(_ root: DocsXMLElement) {
        if let defaults = root.first("docDefaults"), let lang = defaults.firstDescendant("lang")?.attr("w:val"), !lang.isEmpty {
            language = lang
        }
        if let sz = root.first("docDefaults")?.first("rPrDefault")?.first("rPr")?.first("sz")?.attr("w:val").flatMap({ Int($0) }), sz > 0 {
            defaultSize = sz
        }
        for s in root.all("style") {
            guard let id = s.attr("w:styleId") else { continue }
            var style = DocsDOCXStyle(id: id, name: s.first("name")?.attr("w:val") ?? id, type: s.attr("w:type") ?? "paragraph")
            style.basedOn = s.first("basedOn")?.attr("w:val")
            if let pPr = s.first("pPr") {
                if let o = pPr.first("outlineLvl")?.attr("w:val"), let v = Int(o) { style.outline = v }
                if let numPr = pPr.first("numPr") {
                    style.numId = numPr.first("numId")?.attr("w:val")
                    style.ilvl = numPr.first("ilvl")?.attr("w:val").flatMap { Int($0) }
                }
                style.jc = pPr.first("jc")?.attr("w:val")
            }
            let props = DocsDOCXConverter.runProps(s.first("rPr"))
            style.size = s.first("rPr")?.first("sz")?.attr("w:val").flatMap { Int($0) }
            style.on = props.on
            style.off = props.off
            style.caps = props.caps
            styles[id] = style
            if style.type == "paragraph", let d = s.attr("w:default"), d == "1" || d.lowercased() == "true" {
                defaultParagraphStyle = id
            }
        }
    }

    func loadNumbering(_ root: DocsXMLElement) {
        for a in root.all("abstractNum") {
            guard let id = a.attr("w:abstractNumId") else { continue }
            var levels: [Int: DocsDOCXLevel] = [:]
            for l in a.all("lvl") {
                guard let i = l.attr("w:ilvl").flatMap({ Int($0) }) else { continue }
                let fmt = l.first("numFmt")?.attr("w:val") ?? "decimal"
                let start = l.first("start")?.attr("w:val").flatMap { Int($0) } ?? 1
                levels[i] = DocsDOCXLevel(format: fmt, start: start)
            }
            abstractLevels[id] = levels
        }
        for n in root.all("num") {
            guard let id = n.attr("w:numId"), let abs = n.first("abstractNumId")?.attr("w:val") else { continue }
            numToAbstract[id] = abs
            var overrides: [Int: Int] = [:]
            for o in n.all("lvlOverride") {
                if let i = o.attr("w:ilvl").flatMap({ Int($0) }), let s = o.first("startOverride")?.attr("w:val").flatMap({ Int($0) }) {
                    overrides[i] = s
                }
            }
            if !overrides.isEmpty { numOverrides[id] = overrides }
        }
    }

    func styleChain(_ id: String?) -> [DocsDOCXStyle] {
        var out: [DocsDOCXStyle] = []
        var current = id
        var seen = Set<String>()
        while let c = current, let s = styles[c], !seen.contains(c), out.count < 24 {
            seen.insert(c)
            out.append(s)
            current = s.basedOn
        }
        return out
    }

    static let headingNames = ["heading", "заголовок", "überschrift", "uberschrift", "titre", "título", "titulo", "titolo", "kop", "nagłówek", "naglowek", "rubrik", "nadpis", "otsikko", "overskrift", "başlık", "cabeçalho", "заглавие", "naslov", "címsor"]
    static let titleNames: Set<String> = ["title", "название", "заголовок", "titel", "titre", "título", "titulo", "titolo", "tytuł", "otsikko", "rubrik"]
    static let subtitleNames: Set<String> = ["subtitle", "подзаголовок", "untertitel", "sous-titre", "subtítulo", "subtitulo", "sottotitolo", "podtytuł", "ondertitel"]
    static let quoteNames = ["quote", "intense quote", "цитата", "выделенная цитата", "zitat", "citation", "cita", "citazione", "block text", "blockquote", "cytat"]

    func kind(ofStyle id: String?) -> DocsDOCXParagraphKind {
        let key = id ?? ""
        if let k = kindCache[key] { return k }
        var result: DocsDOCXParagraphKind = .normal
        let chain = styleChain(id ?? defaultParagraphStyle)
        outer: for s in chain {
            let name = s.name.lowercased().trimmingCharacters(in: .whitespaces)
            let compactID = s.id.lowercased()
            for prefix in DocsDOCXConverter.headingNames {
                if name.hasPrefix(prefix) {
                    let rest = name.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                    if let n = Int(rest), n >= 1, n <= 9 {
                        result = .heading(min(n, 6))
                        break outer
                    }
                }
                if compactID.hasPrefix(prefix) {
                    let rest = compactID.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                    if let n = Int(rest), n >= 1, n <= 9 {
                        result = .heading(min(n, 6))
                        break outer
                    }
                }
            }
            if DocsDOCXConverter.titleNames.contains(name) || compactID == "title" {
                result = .title
                break
            }
            if DocsDOCXConverter.subtitleNames.contains(name) || compactID == "subtitle" {
                result = .subtitle
                break
            }
            if DocsDOCXConverter.quoteNames.contains(name) {
                result = .quote
                break
            }
            if name.contains("html preformatted") || name == "source code" || name == "code" || name.hasPrefix("code ") {
                result = .code
                break
            }
            if let o = s.outline, o < 9 {
                result = .heading(min(o + 1, 6))
                break
            }
        }
        kindCache[key] = result
        return result
    }

    func styleFormat(_ id: String?) -> (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?) {
        var on: DocsRunFormat = []
        var off: DocsRunFormat = []
        var caps: Bool?
        for s in styleChain(id).reversed() {
            on.subtract(s.off)
            on.formUnion(s.on)
            off.formUnion(s.off)
            if let c = s.caps { caps = c }
        }
        return (on, off, caps)
    }

    func numbering(numId: String?, ilvl: Int) -> (ordered: Bool, type: String?, start: Int)? {
        guard let numId, numId != "0", let abs = numToAbstract[numId], let levels = abstractLevels[abs] else { return nil }
        let level = levels[ilvl] ?? levels[0] ?? DocsDOCXLevel(format: "bullet", start: 1)
        let start = numOverrides[numId]?[ilvl] ?? level.start
        switch level.format {
        case "bullet", "none":
            return (false, nil, 1)
        case "lowerLetter", "russianLower": return (true, "a", start)
        case "upperLetter", "russianUpper": return (true, "A", start)
        case "lowerRoman": return (true, "i", start)
        case "upperRoman": return (true, "I", start)
        default: return (true, nil, start)
        }
    }

    func convertBlocks(_ elements: [DocsXMLElement], sink: Sink, context: Context, fields: inout [Field]) {
        for el in elements {
            switch el.name {
            case "p":
                paragraph(el, sink: sink, context: context, fields: &fields)
            case "tbl":
                sink.flushAll()
                let html = table(el, context: context)
                if !html.isEmpty { sink.append(DocsBlock(html: html)) }
            case "sdt":
                if let content = el.first("sdtContent") {
                    convertBlocks(content.elements, sink: sink, context: context, fields: &fields)
                }
            case "customXml", "smartTag", "ins", "moveTo":
                convertBlocks(el.elements, sink: sink, context: context, fields: &fields)
            case "AlternateContent":
                if let choice = el.first("Choice") ?? el.first("Fallback") {
                    convertBlocks(choice.elements, sink: sink, context: context, fields: &fields)
                }
            case "bookmarkStart":
                if let name = el.attr("w:name"), name != "_GoBack" {
                    sink.pendingAnchors.append(ids.unique(DocsHTML.sanitizeID(name)))
                }
            default:
                break
            }
        }
    }

    func topLevelParagraphs(_ elements: [DocsXMLElement], into out: inout [DocsXMLElement]) {
        for el in elements {
            switch el.name {
            case "p": out.append(el)
            case "sdt": if let c = el.first("sdtContent") { topLevelParagraphs(c.elements, into: &out) }
            case "customXml", "ins": topLevelParagraphs(el.elements, into: &out)
            default: break
            }
        }
    }

    func paragraphKind(_ p: DocsXMLElement) -> DocsDOCXParagraphKind {
        let pPr = p.first("pPr")
        let k = kind(ofStyle: pPr?.first("pStyle")?.attr("w:val"))
        if case .normal = k, let o = pPr?.first("outlineLvl")?.attr("w:val").flatMap({ Int($0) }), o < 9 {
            return .heading(min(o + 1, 6))
        }
        return k
    }

    func sizeSample(_ p: DocsXMLElement) -> DocsSizeSample {
        let pPr = p.first("pPr")
        let styleID = pPr?.first("pStyle")?.attr("w:val") ?? defaultParagraphStyle
        let paraSize = styleChain(styleID).compactMap { $0.size }.first ?? defaultSize
        var weights: [Int: Int] = [:]
        var chars = 0
        for r in p.descendants("r") {
            let text = r.all("t").map { $0.textContent }.joined()
            let n = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
            guard n > 0 else { continue }
            let rPr = r.first("rPr")
            var size = rPr?.first("sz")?.attr("w:val").flatMap { Int($0) }
            if size == nil, let rs = rPr?.first("rStyle")?.attr("w:val") {
                size = styleChain(rs).compactMap { $0.size }.first
            }
            weights[size ?? paraSize, default: 0] += n
            chars += n
        }
        let dominant = weights.max { $0.value < $1.value }?.key ?? paraSize
        let numbered = pPr?.first("numPr") != nil
        return DocsSizeSample(size: Double(dominant), chars: chars, candidate: !numbered)
    }

    func computeSizeLevels(_ body: DocsXMLElement) {
        var paras: [DocsXMLElement] = []
        topLevelParagraphs(body.elements, into: &paras)
        for p in paras {
            switch paragraphKind(p) {
            case .heading, .title: return
            default: continue
            }
        }
        sizeLevels = DocsSizeHeadings.levels(paras.map { sizeSample($0) })
    }

    func paragraph(_ p: DocsXMLElement, sink: Sink, context: Context, fields: inout [Field]) {
        let pPr = p.first("pPr")
        let styleID = pPr?.first("pStyle")?.attr("w:val")
        var kind = paragraphKind(p)
        if case .normal = kind, !context.nested, !sizeLevels.isEmpty {
            let sample = sizeSample(p)
            if sample.candidate, sample.chars <= 200, let level = sizeLevels[sample.size] {
                kind = .heading(level)
            }
        }
        if pPr?.first("pageBreakBefore").flatMap({ DocsDOCXConverter.flag($0) }) == true {
            sink.flushAll()
            sink.pendingBreak = true
        }
        var numId = pPr?.first("numPr")?.first("numId")?.attr("w:val")
        var ilvl = pPr?.first("numPr")?.first("ilvl")?.attr("w:val").flatMap { Int($0) }
        if numId == nil {
            for s in styleChain(styleID ?? defaultParagraphStyle) where s.numId != nil {
                numId = s.numId
                if ilvl == nil { ilvl = s.ilvl }
                break
            }
        }
        let baseFormat: (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?)
        switch kind {
        case .normal, .quote:
            baseFormat = styleFormat(styleID ?? defaultParagraphStyle)
        default:
            let f = styleFormat(styleID)
            baseFormat = (f.on.intersection([.italic, .superscript, .subscript_, .smallCaps]).subtracting(kind == .subtitle ? [.italic] : []), f.off, f.caps)
        }
        var writer = DocsInlineWriter()
        var state = InlineState(pageBreak: false, anchors: [])
        inline(p.elements, writer: &writer, link: nil, base: baseFormat, context: context, fields: &fields, state: &state)
        let html = writer.finish()
        let visible = writer.hasVisibleContent
        let sectionBreak = pPr?.first("sectPr") != nil
        defer {
            if state.pageBreak || sectionBreak {
                sink.pendingBreak = true
            }
        }
        let anchorHTML = state.anchors.map { "<a id=\"\($0)\"></a>" }.joined()
        if state.breakBefore && visible {
            sink.flushAll()
            sink.pendingBreak = true
        } else if state.breakBefore {
            state.pageBreak = true
        }
        guard visible else {
            if !state.anchors.isEmpty { sink.pendingAnchors.append(contentsOf: state.anchors) }
            return
        }
        let align: String
        switch pPr?.first("jc")?.attr("w:val") ?? styleChain(styleID).compactMap({ $0.jc }).first {
        case "center": align = " class=\"rb-center\""
        case "right", "end": align = " class=\"rb-right\""
        default: align = ""
        }
        if let n = numbering(numId: numId, ilvl: ilvl ?? 0), kind == .normal || kind == .quote, let key = numId {
            sink.flushQuote()
            sink.flushCode()
            let level = max(0, min(ilvl ?? 0, 8))
            var counters = (listCounters[key] ?? [:]).filter { $0.key <= level }
            var start = n.start
            if n.ordered {
                start = (counters[level] ?? (n.start - 1)) + 1
                counters[level] = start
            }
            listCounters[key] = counters
            sink.list.addItem(depth: level + 1, ordered: n.ordered, type: n.type, start: start, content: anchorHTML + html)
            return
        }
        switch kind {
        case .heading(let level):
            sink.flushAll()
            let title = DocsHTML.plainTitle(writer.plainText)
            let id = ids.unique("h-\(sink.blocks.count + 1)")
            let block = "<h\(level) id=\"\(id)\"\(align)>\(anchorHTML)\(DocsHTML.stripBold(html))</h\(level)>"
            sink.append(DocsBlock(html: block, heading: context.nested ? nil : DocsHeading(level: level, title: title.isEmpty ? "\u{2014}" : title, id: id)))
        case .title:
            sink.flushAll()
            let title = DocsHTML.plainTitle(writer.plainText)
            let id = ids.unique("title")
            sink.append(DocsBlock(html: "<h1 id=\"\(id)\" class=\"rb-title\">\(anchorHTML)\(DocsHTML.stripBold(html))</h1>", heading: context.nested ? nil : DocsHeading(level: 1, title: title.isEmpty ? "\u{2014}" : title, id: id)))
        case .subtitle:
            sink.flushAll()
            sink.append(DocsBlock(html: "<p class=\"rb-subtitle\">\(anchorHTML)\(html)</p>"))
        case .quote:
            sink.flushList()
            sink.flushCode()
            sink.quote.append("<p\(align)>\(anchorHTML)\(html)</p>")
        case .code:
            sink.flushList()
            sink.flushQuote()
            sink.code.append(anchorHTML + DocsHTML.escapeText(writer.plainText))
        case .normal:
            sink.flushAll()
            sink.append(DocsBlock(html: "<p\(align)>\(anchorHTML)\(html)</p>"))
        }
    }

    struct InlineState {
        var pageBreak: Bool
        var anchors: [String]
        var breakBefore = false
    }

    func activeLink(_ fields: [Field], fallback: String?) -> String? {
        for f in fields.reversed() where f.inResult {
            if let l = f.link { return l }
        }
        return fallback
    }

    func fieldsHidden(_ fields: [Field]) -> Bool {
        for f in fields {
            if !f.inResult || f.hidden { return true }
        }
        return false
    }

    static func hyperlinkTarget(fromInstruction instr: String) -> String? {
        let trimmed = instr.trimmingCharacters(in: .whitespaces)
        guard trimmed.uppercased().hasPrefix("HYPERLINK") else { return nil }
        var rest = trimmed.dropFirst(9)
        var anchor = false
        var target: String?
        while !rest.isEmpty {
            rest = rest.drop(while: { $0 == " " })
            if rest.hasPrefix("\\l") {
                anchor = true
                rest = rest.dropFirst(2)
                continue
            }
            if rest.hasPrefix("\\") {
                rest = rest.dropFirst(2)
                continue
            }
            if rest.hasPrefix("\"") {
                let after = rest.dropFirst()
                let end = after.firstIndex(of: "\"") ?? after.endIndex
                let value = String(after[..<end])
                if target == nil || anchor && !value.isEmpty {
                    target = anchor ? "#" + DocsHTML.sanitizeID(value) : value
                }
                rest = end < after.endIndex ? after[after.index(after: end)...] : ""
                continue
            }
            let token = rest.prefix(while: { $0 != " " })
            if target == nil { target = anchor ? "#" + DocsHTML.sanitizeID(String(token)) : String(token) }
            rest = rest.dropFirst(token.count)
        }
        return target
    }

    func inline(_ nodes: [DocsXMLElement], writer: inout DocsInlineWriter, link: String?, base: (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?), context: Context, fields: inout [Field], state: inout InlineState) {
        for el in nodes {
            switch el.name {
            case "r":
                run(el, writer: &writer, link: link, base: base, context: context, fields: &fields, state: &state)
            case "hyperlink":
                var href: String?
                if let rid = el.attr("r:id"), let rel = context.rels[rid] {
                    href = rel.target
                    if let a = el.attr("w:anchor"), !a.isEmpty { href = (href ?? "") + "#" + a }
                } else if let a = el.attr("w:anchor"), !a.isEmpty {
                    href = "#" + DocsHTML.sanitizeID(a)
                }
                if let h = href, h.lowercased().hasPrefix("javascript:") { href = nil }
                inline(el.elements, writer: &writer, link: href ?? link, base: base, context: context, fields: &fields, state: &state)
            case "fldSimple":
                let instr = el.attr("w:instr") ?? ""
                let upper = instr.trimmingCharacters(in: .whitespaces).uppercased()
                if upper.hasPrefix("PAGEREF") || upper.hasPrefix("PAGE ") || upper == "PAGE" || upper.hasPrefix("NUMPAGES") { continue }
                let target = DocsDOCXConverter.hyperlinkTarget(fromInstruction: instr)
                inline(el.elements, writer: &writer, link: target ?? link, base: base, context: context, fields: &fields, state: &state)
            case "ins", "smartTag", "customXml", "moveTo", "dir", "bdo":
                inline(el.elements, writer: &writer, link: link, base: base, context: context, fields: &fields, state: &state)
            case "sdt":
                if let content = el.first("sdtContent") {
                    inline(content.elements, writer: &writer, link: link, base: base, context: context, fields: &fields, state: &state)
                }
            case "AlternateContent":
                if let choice = el.first("Choice") ?? el.first("Fallback") {
                    inline(choice.elements, writer: &writer, link: link, base: base, context: context, fields: &fields, state: &state)
                }
            case "bookmarkStart":
                if let name = el.attr("w:name"), name != "_GoBack" {
                    let id = ids.unique(DocsHTML.sanitizeID(name))
                    state.anchors.append(id)
                }
            case "oMath", "oMathPara":
                let text = el.descendants("t").map { $0.textContent }.joined()
                if !text.isEmpty {
                    writer.appendText(text, format: [.italic], link: activeLink(fields, fallback: link))
                }
            default:
                break
            }
        }
    }

    func run(_ r: DocsXMLElement, writer: inout DocsInlineWriter, link: String?, base: (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?), context: Context, fields: inout [Field], state: inout InlineState) {
        let rPr = r.first("rPr")
        var format = base.on
        var caps = base.caps ?? false
        if let rStyle = rPr?.first("rStyle")?.attr("w:val") {
            let s = styleFormat(rStyle)
            format.subtract(s.off)
            format.formUnion(s.on)
            if let c = s.caps { caps = c }
        }
        let direct = DocsDOCXConverter.runProps(rPr)
        format.subtract(direct.off)
        format.formUnion(direct.on)
        if let c = direct.caps { caps = c }
        if rPr?.first("vanish").flatMap({ DocsDOCXConverter.flag($0) }) == true { return }
        for child in r.elements {
            switch child.name {
            case "fldChar":
                let type = child.attr("w:fldCharType") ?? ""
                if type == "begin" {
                    fields.append(Field())
                } else if type == "separate", !fields.isEmpty {
                    fields[fields.count - 1].inResult = true
                    let instr = fields[fields.count - 1].instr.trimmingCharacters(in: .whitespaces)
                    let upper = instr.uppercased()
                    if let target = DocsDOCXConverter.hyperlinkTarget(fromInstruction: instr) {
                        fields[fields.count - 1].link = target
                    }
                    if upper.hasPrefix("PAGEREF") || upper.hasPrefix("PAGE ") || upper == "PAGE" || upper.hasPrefix("NUMPAGES") || upper.hasPrefix("SECTIONPAGES") {
                        fields[fields.count - 1].hidden = true
                    }
                } else if type == "end", !fields.isEmpty {
                    fields.removeLast()
                }
            case "instrText":
                if !fields.isEmpty && !fields[fields.count - 1].inResult {
                    fields[fields.count - 1].instr += child.textContent
                }
            default:
                if fieldsHidden(fields) { continue }
                runContent(child, writer: &writer, format: format, caps: caps, link: activeLink(fields, fallback: link), context: context, state: &state)
            }
        }
    }

    func runContent(_ child: DocsXMLElement, writer: inout DocsInlineWriter, format: DocsRunFormat, caps: Bool, link: String?, context: Context, state: inout InlineState) {
        var fmt = format
        if link != nil { fmt.remove(.underline) }
        switch child.name {
        case "t":
            let text = child.textContent
            writer.appendText(caps ? text.uppercased() : text, format: fmt, link: link)
        case "tab", "ptab":
            writer.appendText(" ", format: fmt, link: link)
        case "br":
            let type = child.attr("w:type") ?? ""
            if type == "page" {
                if writer.hasVisibleContent {
                    state.pageBreak = true
                } else {
                    state.breakBefore = true
                }
            } else if type != "column" {
                writer.appendRaw("<br/>", format: fmt, link: link, visible: false)
            }
        case "cr":
            writer.appendRaw("<br/>", format: fmt, link: link, visible: false)
        case "noBreakHyphen":
            writer.appendText("\u{2011}", format: fmt, link: link)
        case "softHyphen":
            writer.appendText("\u{00AD}", format: fmt, link: link)
        case "sym":
            if let hex = child.attr("w:char"), var v = UInt32(hex, radix: 16) {
                if v >= 0xF000 && v <= 0xF0FF { v -= 0xF000 }
                if v >= 0x20, let scalar = Unicode.Scalar(v), v < 0xE000 || v > 0xF8FF {
                    let font = (child.attr("w:font") ?? "").lowercased()
                    if !font.contains("wingdings") && !font.contains("webdings") && !font.contains("symbol") {
                        writer.appendText(String(Character(scalar)), format: fmt, link: link)
                    }
                }
            }
        case "drawing":
            if let img = drawingImage(child, context: context) {
                writer.appendRaw(img, format: [], link: link)
            }
            if let txbx = child.firstDescendant("txbxContent") {
                textBox(txbx, writer: &writer, link: link, context: context)
            }
        case "pict", "object":
            if let data = child.firstDescendant("imagedata"), let rid = data.attr("r:id") ?? data.attr("r:pict"), let src = imageSource(rid, context: context) {
                let alt = DocsHTML.escapeAttr(data.attr("o:title") ?? "")
                writer.appendRaw("<img src=\"\(src)\" alt=\"\(alt)\"/>", format: [], link: link)
            }
            if let txbx = child.firstDescendant("txbxContent") {
                textBox(txbx, writer: &writer, link: link, context: context)
            }
        case "footnoteReference", "endnoteReference":
            guard let id = child.attr("w:id") else { return }
            let isFoot = child.name == "footnoteReference"
            guard (isFoot ? footnotes[id] : endnotes[id]) != nil else { return }
            let key = (isFoot ? "f" : "e") + id
            let number: Int
            if let n = noteNumbers[key] {
                number = n
            } else {
                if isFoot {
                    footnoteCounter += 1
                    number = footnoteCounter
                } else {
                    endnoteCounter += 1
                    number = endnoteCounter
                }
                noteNumbers[key] = number
                noteOrder.append((isFoot ? "f" : "e", id, number))
            }
            let refID = ids.unique("\(isFoot ? "fn" : "en")ref-\(number)")
            writer.appendRaw(DocsNotes.reference(isFootnote: isFoot, number: number, refID: refID), format: [], link: nil)
        case "AlternateContent":
            if let choice = child.first("Choice") ?? child.first("Fallback") {
                for c in choice.elements {
                    runContent(c, writer: &writer, format: format, caps: caps, link: link, context: context, state: &state)
                }
            }
        default:
            break
        }
    }

    func textBox(_ content: DocsXMLElement, writer: inout DocsInlineWriter, link: String?, context: Context) {
        var fields: [Field] = []
        for p in content.descendants("p") {
            var w = DocsInlineWriter()
            var st = InlineState(pageBreak: false, anchors: [])
            inline(p.elements, writer: &w, link: link, base: ([], [], nil), context: Context(rels: context.rels, nested: true), fields: &fields, state: &st)
            let html = w.finish()
            if w.hasVisibleContent {
                writer.appendRaw("<br/>" + html, format: [], link: nil)
            }
        }
    }

    func imageSource(_ rid: String, context: Context) -> String? {
        guard let rel = context.rels[rid], !rel.external else { return nil }
        guard DocsImageType.isWebDisplayable(path: rel.target), zip.contains(rel.target) else { return nil }
        return DocsHTML.escapeAttr(rel.target)
    }

    func drawingImage(_ drawing: DocsXMLElement, context: Context) -> String? {
        guard let blip = drawing.firstDescendant("blip"), let rid = blip.attr("r:embed") ?? blip.attr("r:link") else { return nil }
        guard let src = imageSource(rid, context: context) else { return nil }
        let docPr = drawing.firstDescendant("docPr")
        let alt = docPr?.attr("descr") ?? docPr?.attr("title") ?? ""
        return "<img src=\"\(src)\" alt=\"\(DocsHTML.escapeAttr(alt))\"/>"
    }

    func cellBlocks(_ elements: [DocsXMLElement], context: Context) -> String {
        let sink = Sink()
        var fields: [Field] = []
        convertBlocks(elements, sink: sink, context: Context(rels: context.rels, nested: true), fields: &fields)
        sink.flushAll()
        return sink.blocks.map { $0.html }.joined()
    }

    func table(_ tbl: DocsXMLElement, context: Context) -> String {
        struct Cell {
            var element: DocsXMLElement
            var col: Int
            var span: Int
            var merge: Int
        }
        var rows: [(cells: [Cell], header: Bool)] = []
        func collectRows(_ parent: DocsXMLElement) {
            for child in parent.elements {
                switch child.name {
                case "tr":
                    var cells: [Cell] = []
                    var col = child.first("trPr")?.first("gridBefore")?.attr("w:val").flatMap { Int($0) } ?? 0
                    func collectCells(_ p: DocsXMLElement) {
                        for c in p.elements {
                            if c.name == "tc" {
                                let tcPr = c.first("tcPr")
                                let span = max(1, tcPr?.first("gridSpan")?.attr("w:val").flatMap { Int($0) } ?? 1)
                                var merge = 0
                                if let vm = tcPr?.first("vMerge") {
                                    merge = (vm.attr("w:val") ?? "continue") == "restart" ? 1 : 2
                                }
                                cells.append(Cell(element: c, col: col, span: span, merge: merge))
                                col += span
                            } else if c.name == "sdt", let content = c.first("sdtContent") {
                                collectCells(content)
                            } else if c.name == "customXml" {
                                collectCells(c)
                            }
                        }
                    }
                    collectCells(child)
                    let header = child.first("trPr")?.first("tblHeader").flatMap { DocsDOCXConverter.flag($0) } ?? false
                    rows.append((cells, header))
                case "sdt":
                    if let content = child.first("sdtContent") { collectRows(content) }
                case "customXml":
                    collectRows(child)
                default:
                    break
                }
            }
        }
        collectRows(tbl)
        guard !rows.isEmpty else { return "" }
        var html = "<table class=\"rb-table\">"
        var inHead = false
        var bodyOpen = false
        for (ri, row) in rows.enumerated() {
            if row.header && ri == 0 {
                html += "<thead>"
                inHead = true
            } else if inHead && !row.header {
                html += "</thead>"
                inHead = false
            }
            if !inHead && !bodyOpen {
                html += "<tbody>"
                bodyOpen = true
            }
            html += "<tr>"
            for cell in row.cells where cell.merge != 2 {
                var rowspan = 1
                if cell.merge == 1 {
                    var k = ri + 1
                    while k < rows.count, rows[k].cells.contains(where: { $0.col == cell.col && $0.merge == 2 }) {
                        rowspan += 1
                        k += 1
                    }
                }
                let tag = inHead ? "th" : "td"
                var attrs = ""
                if cell.span > 1 { attrs += " colspan=\"\(cell.span)\"" }
                if rowspan > 1 { attrs += " rowspan=\"\(rowspan)\"" }
                html += "<\(tag)\(attrs)>"
                html += cellBlocks(cell.element.elements.filter { $0.name != "tcPr" }, context: context)
                html += "</\(tag)>"
            }
            html += "</tr>"
        }
        if inHead { html += "</thead>" }
        if bodyOpen { html += "</tbody>" }
        html += "</table>"
        return html
    }

    func buildNotes() -> DocsChapterSource? {
        var entries: [DocsNoteEntry] = []
        for entry in noteOrder {
            let isFoot = entry.kind == "f"
            guard let note = isFoot ? footnotes[entry.id] : endnotes[entry.id] else { continue }
            let sink = Sink()
            var fields: [Field] = []
            convertBlocks(note.elements, sink: sink, context: Context(rels: isFoot ? footnoteRels : endnoteRels, nested: true), fields: &fields)
            sink.flushAll()
            entries.append(DocsNoteEntry(isFootnote: isFoot, number: entry.number, html: sink.blocks.map { $0.html }.joined()))
        }
        return DocsNotes.chapter(entries: entries, ids: &ids)
    }
}

nonisolated final class DocsZipProvider: ResourceProvider, @unchecked Sendable {
    let archive: ZipArchive
    private let cache = NSCache<NSString, NSData>()

    init(archive: ZipArchive) {
        self.archive = archive
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func data(at path: String) -> Data? {
        let key = ZipPath.normalize(path) as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        guard let d = DocsPackage.data(archive, key as String) else { return nil }
        cache.setObject(d as NSData, forKey: key, cost: d.count)
        return d
    }
}
