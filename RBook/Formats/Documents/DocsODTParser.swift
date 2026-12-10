import Foundation

nonisolated enum DocsODTParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.odt]

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let zip = try DocsPackage.openZip(url)
        var meta = metadata(zip)
        if let thumb = DocsPackage.data(zip, "Thumbnails/thumbnail.png"), DocsImageType.detect(thumb) != nil {
            meta.coverImageData = thumb
        }
        return meta
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let zip = try DocsPackage.openZip(url)
        if let manifest = DocsPackage.data(zip, "META-INF/manifest.xml"), String(decoding: manifest, as: UTF8.self).contains("encryption-data") {
            throw DocumentError.encrypted
        }
        var meta = metadata(zip)
        let converter = DocsODTConverter(zip: zip)
        let result = try converter.convert()
        if meta.language == nil { meta.language = DocsLanguage.detect(blocks: result.blocks) ?? result.language }
        let h1Count = result.blocks.filter { $0.heading?.level == 1 }.count
        let hasSplitHeadings = h1Count > 0
        let policy = DocsChapterPolicy(splitThreshold: 100_000, splitLevel: h1Count > 1 ? 1 : 2, minChapterBytes: 2_000, maxChapterBytes: 150_000, splitAtPageBreaks: !hasSplitHeadings)
        var sources = DocsBookAssembler.group(blocks: result.blocks, policy: policy)
        if sources.isEmpty { sources = [DocsChapterSource(title: meta.title, body: "", headings: [], leadingHeadingID: nil)] }
        if let notes = result.notes { sources.append(notes) }
        let built = DocsBookAssembler.build(chapters: sources, hrefPrefix: "rbook-chapter-", bookTitle: meta.title, language: meta.language)
        var files = built.files
        for (k, v) in result.images { files[k] = v }
        let provider = DocsCompositeProvider(files: files, fallback: DocsZipProvider(archive: zip))
        return .reflowable(ReflowableDocument(metadata: meta, chapters: built.chapters, toc: built.toc, resources: provider, extraCSS: DocsHTML.baseCSS, isRightToLeft: DocsLanguage.isRightToLeft(meta.language), language: meta.language))
    }

    static func metadata(_ zip: ZipArchive) -> BookMetadata {
        var meta = BookMetadata()
        guard let root = DocsPackage.xml(zip, "meta.xml"), let m = root.firstDescendant("meta") else { return meta }
        var genres: [String] = []
        var initialCreator: String?
        for child in m.elements {
            let value = child.textContent
            switch child.name {
            case "title": meta.title = DocsFile.nonEmpty(value)
            case "creator":
                let names = DocsFile.splitNames(value)
                if !names.isEmpty { meta.authors = names }
            case "initial-creator": initialCreator = DocsFile.nonEmpty(value)
            case "description": meta.summary = DocsFile.nonEmpty(value)
            case "subject":
                if let s = DocsFile.nonEmpty(value) { genres.insert(s, at: 0) }
            case "keyword": genres.append(contentsOf: DocsFile.splitKeywords(value))
            case "language": meta.language = DocsFile.nonEmpty(value)
            case "creation-date": meta.year = DocsFile.year(from: value)
            case "date":
                if meta.year == nil { meta.year = DocsFile.year(from: value) }
            case "document-statistic":
                if let p = child.attr("meta:page-count").flatMap({ Int($0) }), p > 0 { meta.pageCount = p }
            case "user-defined":
                let name = (child.attr("meta:name") ?? "").lowercased()
                if name == "isbn" { meta.identifier = DocsFile.nonEmpty(value) }
                if name == "publisher" { meta.publisher = DocsFile.nonEmpty(value) }
            default:
                break
            }
        }
        if meta.authors.isEmpty, let c = initialCreator { meta.authors = [c] }
        var unique: [String] = []
        for g in genres where !unique.contains(g) { unique.append(g) }
        meta.genres = unique
        return meta
    }
}

nonisolated struct DocsODTStyle {
    var name: String
    var family: String
    var parent: String?
    var displayName: String?
    var on: DocsRunFormat = []
    var off: DocsRunFormat = []
    var caps: Bool?
    var align: String?
    var breakBefore = false
    var outline: Int?
    var size: Double?
}

nonisolated struct DocsODTListLevel {
    var ordered: Bool
    var type: String?
    var start: Int
}

nonisolated struct DocsODTResult {
    var blocks: [DocsBlock]
    var notes: DocsChapterSource?
    var images: [String: Data]
    var language: String?
}

nonisolated final class DocsODTConverter {
    let zip: ZipArchive
    var styles: [String: DocsODTStyle] = [:]
    var listStyles: [String: [Int: DocsODTListLevel]] = [:]
    var listCounters: [String: Int] = [:]
    var ids = DocsIDAllocator()
    var notes: [DocsNoteEntry] = []
    var footCounter = 0
    var endCounter = 0
    var images: [String: Data] = [:]
    var imageCounter = 0
    var language: String?
    var kindCache: [String: DocsDOCXParagraphKind] = [:]
    var sizeLevels: [Double: Int] = [:]

    nonisolated final class Sink {
        var blocks: [DocsBlock] = []
        var quote: [String] = []
        var code: [String] = []
        var pendingBreak = false

        func flush() {
            if !quote.isEmpty {
                append(DocsBlock(html: "<blockquote>" + quote.joined() + "</blockquote>"))
                quote = []
            }
            if !code.isEmpty {
                append(DocsBlock(html: "<pre><code>" + code.joined(separator: "\n") + "</code></pre>"))
                code = []
            }
        }

        func append(_ block: DocsBlock) {
            var b = block
            if pendingBreak {
                b.breakBefore = true
                pendingBreak = false
            }
            blocks.append(b)
        }
    }

    init(zip: ZipArchive) {
        self.zip = zip
    }

    func convert() throws -> DocsODTResult {
        if let stylesRoot = DocsPackage.xml(zip, "styles.xml") {
            if let s = stylesRoot.first("styles") { loadStyles(s, isDefaultContainer: true) }
            if let a = stylesRoot.first("automatic-styles") { loadStyles(a, isDefaultContainer: false) }
        }
        guard let content = DocsPackage.xml(zip, "content.xml") else {
            throw DocumentError.corrupted("content.xml is missing.")
        }
        if let a = content.first("automatic-styles") { loadStyles(a, isDefaultContainer: false) }
        guard let body = content.first("body"), let text = body.first("text") ?? body.elements.first else {
            throw DocumentError.corrupted("The document body is missing.")
        }
        computeSizeLevels(text.elements)
        let sink = Sink()
        blocks(text.elements, sink: sink, nested: false, listStyle: nil)
        sink.flush()
        let notesChapter = DocsNotes.chapter(entries: notes, ids: &ids)
        return DocsODTResult(blocks: sink.blocks, notes: notesChapter, images: images, language: language)
    }

    static func decodeName(_ s: String) -> String {
        guard s.contains("_") else { return s }
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "_", let close = s[s.index(after: i)...].firstIndex(of: "_") {
                let hex = s[s.index(after: i)..<close]
                if !hex.isEmpty, hex.count <= 4, let v = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(v) {
                    out.unicodeScalars.append(scalar)
                    i = s.index(after: close)
                    continue
                }
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    static func textProps(_ tp: DocsXMLElement?) -> (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?) {
        var on: DocsRunFormat = []
        var off: DocsRunFormat = []
        var caps: Bool?
        guard let tp else { return (on, off, caps) }
        if let w = tp.attr("fo:font-weight") {
            if w == "bold" || (Int(w) ?? 400) >= 600 { on.insert(.bold) } else { off.insert(.bold) }
        }
        if let st = tp.attr("fo:font-style") {
            if st == "italic" || st == "oblique" { on.insert(.italic) } else { off.insert(.italic) }
        }
        if let u = tp.attr("style:text-underline-style") {
            if u == "none" { off.insert(.underline) } else { on.insert(.underline) }
        }
        if let lt = tp.attr("style:text-line-through-style") {
            if lt == "none" { off.insert(.strike) } else { on.insert(.strike) }
        }
        if let pos = tp.attr("style:text-position") {
            let first = pos.split(separator: " ").first.map(String.init) ?? ""
            if first == "super" || (first.hasSuffix("%") && (Double(first.dropLast()) ?? 0) > 0) {
                on.insert(.superscript)
            } else if first == "sub" || (first.hasSuffix("%") && (Double(first.dropLast()) ?? 0) < 0) {
                on.insert(.subscript_)
            } else {
                off.formUnion([.superscript, .subscript_])
            }
        }
        if let v = tp.attr("fo:font-variant") {
            if v == "small-caps" { on.insert(.smallCaps) } else { off.insert(.smallCaps) }
        }
        if let t = tp.attr("fo:text-transform") {
            caps = t == "uppercase"
        }
        if let font = (tp.attr("style:font-name") ?? tp.attr("fo:font-family"))?.lowercased(),
           font.contains("courier") || font.contains("mono") || font.contains("consolas") || font.contains("menlo") {
            on.insert(.code)
        }
        return (on, off, caps)
    }

    func loadStyles(_ container: DocsXMLElement, isDefaultContainer: Bool) {
        for el in container.elements {
            switch el.name {
            case "style":
                guard let name = el.attr("style:name") else { continue }
                var s = DocsODTStyle(name: name, family: el.attr("style:family") ?? "paragraph")
                s.parent = el.attr("style:parent-style-name")
                s.displayName = el.attr("style:display-name")
                if let o = el.attr("style:default-outline-level").flatMap({ Int($0) }) { s.outline = o }
                let props = DocsODTConverter.textProps(el.first("text-properties"))
                s.on = props.on
                s.off = props.off
                s.caps = props.caps
                if let fs = el.first("text-properties")?.attr("fo:font-size"), fs.hasSuffix("pt"), let v = Double(fs.dropLast(2)) {
                    s.size = v
                }
                if let pp = el.first("paragraph-properties") {
                    s.align = pp.attr("fo:text-align")
                    s.breakBefore = pp.attr("fo:break-before") == "page"
                }
                styles[s.family + ":" + name] = s
            case "default-style":
                if language == nil, let tp = el.first("text-properties"), let lang = tp.attr("fo:language"), lang != "none" {
                    if let country = tp.attr("fo:country"), country != "none" {
                        language = "\(lang)-\(country)"
                    } else {
                        language = lang
                    }
                }
            case "list-style":
                guard let name = el.attr("style:name") else { continue }
                var levels: [Int: DocsODTListLevel] = [:]
                for lvl in el.elements {
                    guard let level = lvl.attr("text:level").flatMap({ Int($0) }) else { continue }
                    if lvl.name == "list-level-style-number" {
                        let fmt = lvl.attr("style:num-format") ?? "1"
                        let type: String? = ["a", "A", "i", "I"].contains(fmt) ? fmt : nil
                        let ordered = !fmt.isEmpty
                        levels[level] = DocsODTListLevel(ordered: ordered, type: type, start: lvl.attr("text:start-value").flatMap { Int($0) } ?? 1)
                    } else {
                        levels[level] = DocsODTListLevel(ordered: false, type: nil, start: 1)
                    }
                }
                listStyles[name] = levels
            default:
                break
            }
        }
    }

    func chain(_ name: String?, family: String) -> [DocsODTStyle] {
        var out: [DocsODTStyle] = []
        var current = name
        var seen = Set<String>()
        while let c = current, !seen.contains(c), out.count < 24 {
            seen.insert(c)
            guard let s = styles[family + ":" + c] else { break }
            out.append(s)
            current = s.parent
        }
        return out
    }

    func format(_ name: String?, family: String) -> (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?) {
        var on: DocsRunFormat = []
        var off: DocsRunFormat = []
        var caps: Bool?
        for s in chain(name, family: family).reversed() {
            on.subtract(s.off)
            on.formUnion(s.on)
            off.formUnion(s.off)
            if let c = s.caps { caps = c }
        }
        return (on, off, caps)
    }

    func paragraphKind(_ styleName: String?) -> DocsDOCXParagraphKind {
        let key = styleName ?? ""
        if let k = kindCache[key] { return k }
        var result: DocsDOCXParagraphKind = .normal
        for s in chain(styleName, family: "paragraph") {
            let names = [DocsODTConverter.decodeName(s.name).lowercased(), (s.displayName ?? "").lowercased()]
            var found = false
            for n in names where !n.isEmpty {
                for prefix in DocsDOCXConverter.headingNames where n.hasPrefix(prefix) {
                    let rest = n.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                    if let v = Int(rest), v >= 1, v <= 9 {
                        result = .heading(min(v, 6))
                        found = true
                        break
                    }
                }
                if found { break }
                if DocsDOCXConverter.titleNames.contains(n) { result = .title; found = true; break }
                if DocsDOCXConverter.subtitleNames.contains(n) { result = .subtitle; found = true; break }
                if n == "quotations" || DocsDOCXConverter.quoteNames.contains(n) { result = .quote; found = true; break }
                if n == "preformatted text" || n == "source text" || n == "code" { result = .code; found = true; break }
            }
            if found { break }
            if let o = s.outline, o >= 1 {
                result = .heading(min(o, 6))
                break
            }
        }
        kindCache[key] = result
        return result
    }

    func alignClass(_ styleName: String?) -> String {
        for s in chain(styleName, family: "paragraph") {
            if let a = s.align {
                switch a {
                case "center": return " class=\"rb-center\""
                case "end", "right": return " class=\"rb-right\""
                default: return ""
                }
            }
        }
        return ""
    }

    func breaksBefore(_ styleName: String?) -> Bool {
        chain(styleName, family: "paragraph").first?.breakBefore ?? false
    }

    func blocks(_ elements: [DocsXMLElement], sink: Sink, nested: Bool, listStyle: String?) {
        for el in elements {
            switch el.name {
            case "p", "h":
                paragraph(el, sink: sink, nested: nested)
            case "list":
                if el.firstDescendant("h") != nil && !nested {
                    for item in el.elements where item.name == "list-item" || item.name == "list-header" {
                        blocks(item.elements, sink: sink, nested: nested, listStyle: el.attr("text:style-name") ?? listStyle)
                    }
                } else {
                    sink.flush()
                    let html = list(el, depth: 1, styleName: el.attr("text:style-name") ?? listStyle, topLevel: true)
                    if !html.isEmpty { sink.append(DocsBlock(html: html)) }
                }
            case "table":
                sink.flush()
                let html = table(el)
                if !html.isEmpty { sink.append(DocsBlock(html: html)) }
            case "section", "index-body":
                blocks(el.elements, sink: sink, nested: nested, listStyle: listStyle)
            case "table-of-content", "alphabetical-index", "illustration-index", "table-index", "object-index", "user-index", "bibliography":
                if let b = el.first("index-body") {
                    blocks(b.elements, sink: sink, nested: nested, listStyle: listStyle)
                }
            case "index-title":
                blocks(el.elements, sink: sink, nested: nested, listStyle: listStyle)
            case "frame":
                var writer = DocsInlineWriter()
                frame(el, writer: &writer, link: nil)
                let html = writer.finish()
                if writer.hasVisibleContent {
                    sink.flush()
                    sink.append(DocsBlock(html: "<p class=\"rb-center\">\(html)</p>"))
                }
            default:
                break
            }
        }
    }

    func styleSize(_ name: String?, family: String) -> Double? {
        chain(name, family: family).compactMap { $0.size }.first
    }

    func sizeSample(_ p: DocsXMLElement) -> DocsSizeSample {
        let base = styleSize(p.attr("text:style-name"), family: "paragraph") ?? 12
        var weights: [Double: Int] = [:]
        func walk(_ nodes: [DocsXMLNode], size: Double) {
            for n in nodes {
                switch n {
                case .text(let t):
                    let c = t.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.count
                    if c > 0 { weights[size, default: 0] += c }
                case .element(let e):
                    if e.name == "note" || e.name == "frame" || e.name == "annotation" { continue }
                    let s = e.name == "span" ? (styleSize(e.attr("text:style-name"), family: "text") ?? size) : size
                    walk(e.children, size: s)
                }
            }
        }
        walk(p.children, size: base)
        let chars = weights.values.reduce(0, +)
        let dominant = weights.max { $0.value < $1.value }?.key ?? base
        return DocsSizeSample(size: dominant, chars: chars, candidate: true)
    }

    func computeSizeLevels(_ elements: [DocsXMLElement]) {
        var paras: [DocsXMLElement] = []
        for el in elements {
            if el.name == "h" { return }
            if el.name == "p" {
                switch paragraphKind(el.attr("text:style-name")) {
                case .heading, .title: return
                default: paras.append(el)
                }
            }
        }
        sizeLevels = DocsSizeHeadings.levels(paras.map { sizeSample($0) })
    }

    func paragraph(_ p: DocsXMLElement, sink: Sink, nested: Bool) {
        let styleName = p.attr("text:style-name")
        var kind: DocsDOCXParagraphKind
        if p.name == "h" {
            let level = p.attr("text:outline-level").flatMap { Int($0) } ?? 1
            kind = .heading(min(max(level, 1), 6))
            if case .title = paragraphKind(styleName) { kind = .title }
        } else {
            kind = paragraphKind(styleName)
            if case .normal = kind, !nested, !sizeLevels.isEmpty {
                let sample = sizeSample(p)
                if sample.chars <= 200, let level = sizeLevels[sample.size] { kind = .heading(level) }
            }
        }
        if breaksBefore(styleName) {
            sink.flush()
            sink.pendingBreak = true
        }
        let base: (on: DocsRunFormat, off: DocsRunFormat, caps: Bool?)
        switch kind {
        case .normal, .quote, .code:
            base = format(styleName, family: "paragraph")
        default:
            let f = format(styleName, family: "paragraph")
            base = (f.on.intersection([.superscript, .subscript_, .smallCaps]), f.off, f.caps)
        }
        var writer = DocsInlineWriter(preserveSpaces: false)
        var state = InlineState()
        inline(p.children, writer: &writer, format: base.on, caps: base.caps ?? false, link: nil, state: &state)
        let html = writer.finish()
        let anchors = state.anchors.map { "<a id=\"\($0)\"></a>" }.joined()
        guard writer.hasVisibleContent else {
            if !state.anchors.isEmpty && !nested {
                sink.append(DocsBlock(html: anchors))
            }
            return
        }
        let align = alignClass(styleName)
        switch kind {
        case .heading(let level):
            sink.flush()
            let title = DocsHTML.plainTitle(writer.plainText)
            let id = ids.unique("h-\(sink.blocks.count + 1)")
            sink.append(DocsBlock(html: "<h\(level) id=\"\(id)\"\(align)>\(anchors)\(DocsHTML.stripBold(html))</h\(level)>", heading: nested ? nil : DocsHeading(level: level, title: title.isEmpty ? "\u{2014}" : title, id: id)))
        case .title:
            sink.flush()
            let title = DocsHTML.plainTitle(writer.plainText)
            let id = ids.unique("title")
            sink.append(DocsBlock(html: "<h1 id=\"\(id)\" class=\"rb-title\">\(anchors)\(DocsHTML.stripBold(html))</h1>", heading: nested ? nil : DocsHeading(level: 1, title: title.isEmpty ? "\u{2014}" : title, id: id)))
        case .subtitle:
            sink.flush()
            sink.append(DocsBlock(html: "<p class=\"rb-subtitle\">\(anchors)\(html)</p>"))
        case .quote:
            if !sink.code.isEmpty {
                let q = sink.quote
                sink.quote = []
                sink.flush()
                sink.quote = q
            }
            sink.quote.append("<p\(align)>\(anchors)\(html)</p>")
        case .code:
            if !sink.quote.isEmpty {
                let c = sink.code
                sink.code = []
                sink.flush()
                sink.code = c
            }
            sink.code.append(anchors + DocsHTML.escapeText(writer.plainText))
        case .normal:
            sink.flush()
            sink.append(DocsBlock(html: "<p\(align)>\(anchors)\(html)</p>"))
        }
    }

    struct InlineState {
        var anchors: [String] = []
        var lastWasSpace = true
    }

    func appendText(_ raw: String, writer: inout DocsInlineWriter, format: DocsRunFormat, caps: Bool, link: String?, state: inout InlineState) {
        var out = ""
        out.reserveCapacity(raw.utf8.count)
        for ch in raw.unicodeScalars {
            if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" {
                if !state.lastWasSpace {
                    out += " "
                    state.lastWasSpace = true
                }
            } else {
                out.unicodeScalars.append(ch)
                state.lastWasSpace = false
            }
        }
        guard !out.isEmpty else { return }
        writer.appendText(caps ? out.uppercased() : out, format: format, link: link)
    }

    func inline(_ nodes: [DocsXMLNode], writer: inout DocsInlineWriter, format: DocsRunFormat, caps: Bool, link: String?, state: inout InlineState) {
        var fmt = format
        if link != nil { fmt.remove(.underline) }
        for node in nodes {
            switch node {
            case .text(let t):
                appendText(t, writer: &writer, format: fmt, caps: caps, link: link, state: &state)
            case .element(let el):
                switch el.name {
                case "span":
                    let f = self.format(el.attr("text:style-name"), family: "text")
                    var combined = format
                    combined.subtract(f.off)
                    combined.formUnion(f.on)
                    inline(el.children, writer: &writer, format: combined, caps: f.caps ?? caps, link: link, state: &state)
                case "a":
                    var href = el.attr("xlink:href")
                    if let h = href {
                        if h.hasPrefix("#") {
                            let target = String(h.dropFirst())
                            let name = target.split(separator: "|").first.map(String.init) ?? target
                            href = "#" + DocsHTML.sanitizeID(name.removingPercentEncoding ?? name)
                        } else if h.lowercased().hasPrefix("javascript:") {
                            href = nil
                        } else if h.hasPrefix("../") {
                            href = String(h.dropFirst(3))
                        }
                    }
                    var f = format
                    if let sn = el.attr("text:style-name") {
                        let sf = self.format(sn, family: "text")
                        f.subtract(sf.off)
                        f.formUnion(sf.on)
                    }
                    inline(el.children, writer: &writer, format: f, caps: caps, link: href ?? link, state: &state)
                case "s":
                    let count = max(1, min(el.attr("text:c").flatMap { Int($0) } ?? 1, 64))
                    writer.appendText(String(repeating: "\u{00A0}", count: count), format: fmt, link: link)
                    state.lastWasSpace = true
                case "tab":
                    writer.appendText(" ", format: fmt, link: link)
                    state.lastWasSpace = true
                case "line-break":
                    writer.appendRaw("<br/>", format: fmt, link: link, visible: false)
                    state.lastWasSpace = true
                case "note":
                    note(el, writer: &writer)
                    state.lastWasSpace = false
                case "bookmark", "bookmark-start", "reference-mark", "reference-mark-start", "toc-mark-start", "alphabetical-index-mark-start":
                    if let name = el.attr("text:name") ?? el.attr("text:id") {
                        let id = ids.unique(DocsHTML.sanitizeID(name))
                        writer.appendAnchor(id)
                    }
                case "bookmark-ref", "reference-ref", "note-ref", "sequence-ref":
                    let target = el.attr("text:ref-name").map { "#" + DocsHTML.sanitizeID($0) }
                    inline(el.children, writer: &writer, format: format, caps: caps, link: target ?? link, state: &state)
                case "frame":
                    frame(el, writer: &writer, link: link)
                    state.lastWasSpace = false
                case "ruby":
                    if let base = el.first("ruby-base") {
                        inline(base.children, writer: &writer, format: fmt, caps: caps, link: link, state: &state)
                    }
                case "annotation", "annotation-end", "soft-page-break", "change", "change-start", "change-end", "hidden-text", "hidden-paragraph", "bookmark-end", "reference-mark-end", "toc-mark-end", "toc-mark", "alphabetical-index-mark", "alphabetical-index-mark-end", "user-field-decl", "sequence-decls":
                    break
                default:
                    inline(el.children, writer: &writer, format: format, caps: caps, link: link, state: &state)
                }
            }
        }
    }

    func note(_ el: DocsXMLElement, writer: inout DocsInlineWriter) {
        let isFoot = (el.attr("text:note-class") ?? "footnote") != "endnote"
        let number: Int
        if isFoot {
            footCounter += 1
            number = footCounter
        } else {
            endCounter += 1
            number = endCounter
        }
        let refID = ids.unique("\(isFoot ? "fn" : "en")ref-\(number)")
        writer.appendRaw(DocsNotes.reference(isFootnote: isFoot, number: number, refID: refID), format: [], link: nil)
        if let body = el.first("note-body") {
            let sink = Sink()
            blocks(body.elements, sink: sink, nested: true, listStyle: nil)
            sink.flush()
            notes.append(DocsNoteEntry(isFootnote: isFoot, number: number, html: sink.blocks.map { $0.html }.joined()))
        }
    }

    func frame(_ el: DocsXMLElement, writer: inout DocsInlineWriter, link: String?) {
        let alt = el.first("title")?.textContent ?? el.first("desc")?.textContent ?? el.attr("draw:name") ?? ""
        var emitted = false
        for child in el.elements where child.name == "image" && !emitted {
            if let src = imageSource(child) {
                writer.appendRaw("<img src=\"\(src)\" alt=\"\(DocsHTML.escapeAttr(alt))\"/>", format: [], link: link)
                emitted = true
            }
        }
        if let box = el.first("text-box") {
            let sink = Sink()
            blocks(box.elements, sink: sink, nested: true, listStyle: nil)
            sink.flush()
            for b in sink.blocks {
                let inner = b.html.replacingOccurrences(of: "<p>", with: "").replacingOccurrences(of: "</p>", with: "<br/>")
                writer.appendRaw("<span class=\"rb-textbox\">\(inner)</span>", format: [], link: nil)
            }
        }
    }

    func imageSource(_ image: DocsXMLElement) -> String? {
        if let href = image.attr("xlink:href"), !href.isEmpty {
            if href.hasPrefix("http://") || href.hasPrefix("https://") { return nil }
            let path = ZipPath.normalize(href.hasPrefix("./") ? String(href.dropFirst(2)) : href)
            guard zip.contains(path) else { return nil }
            if DocsImageType.isWebDisplayable(path: path) { return DocsHTML.escapeAttr(path) }
            if let d = DocsPackage.data(zip, path), let t = DocsImageType.detect(d) {
                imageCounter += 1
                let p = "rbook-images/img-\(imageCounter).\(t.ext)"
                images[p] = d
                return p
            }
            return nil
        }
        if let bin = image.first("binary-data") {
            let b64 = bin.textContent.filter { !$0.isWhitespace }
            if let d = Data(base64Encoded: b64), let t = DocsImageType.detect(d) {
                imageCounter += 1
                let p = "rbook-images/img-\(imageCounter).\(t.ext)"
                images[p] = d
                return p
            }
        }
        return nil
    }

    func list(_ el: DocsXMLElement, depth: Int, styleName: String?, topLevel: Bool) -> String {
        let level = styleName.flatMap { listStyles[$0]?[depth] } ?? DocsODTListLevel(ordered: false, type: nil, start: 1)
        var start = level.start
        let counterKey = (styleName ?? "") + "#\(depth)"
        if topLevel {
            if el.attr("text:continue-numbering") == "true" || el.attr("text:continue-list") != nil {
                start = (listCounters[counterKey] ?? (level.start - 1)) + 1
            }
        }
        var html = ""
        if level.ordered {
            html += "<ol"
            if let t = level.type { html += " type=\"\(t)\"" }
            if start != 1 { html += " start=\"\(start)\"" }
            html += ">"
        } else {
            html += "<ul>"
        }
        var count = 0
        for item in el.elements where item.name == "list-item" || item.name == "list-header" {
            count += 1
            if let sv = item.attr("text:start-value").flatMap({ Int($0) }), level.ordered {
                html += "<li value=\"\(sv)\">"
            } else {
                html += item.name == "list-header" ? "<li style=\"list-style:none\">" : "<li>"
            }
            let paragraphs = item.elements.filter { $0.name == "p" || $0.name == "h" }
            let single = paragraphs.count == 1
            for child in item.elements {
                switch child.name {
                case "p", "h":
                    var writer = DocsInlineWriter(preserveSpaces: false)
                    var state = InlineState()
                    let f = format(child.attr("text:style-name"), family: "paragraph")
                    inline(child.children, writer: &writer, format: f.on, caps: f.caps ?? false, link: nil, state: &state)
                    let inner = writer.finish()
                    html += single ? inner : "<p>\(inner)</p>"
                case "list":
                    html += list(child, depth: depth + 1, styleName: child.attr("text:style-name") ?? styleName, topLevel: false)
                case "table":
                    html += table(child)
                default:
                    break
                }
            }
            html += "</li>"
        }
        html += level.ordered ? "</ol>" : "</ul>"
        if topLevel { listCounters[counterKey] = start + count - 1 }
        return count > 0 ? html : ""
    }

    func table(_ el: DocsXMLElement) -> String {
        var html = "<table class=\"rb-table\">"
        var rowsEmitted = 0
        var bodyOpen = false
        func rows(_ container: DocsXMLElement, header: Bool) {
            for r in container.elements {
                switch r.name {
                case "table-row":
                    let repeatCount = max(1, min(r.attr("table:number-rows-repeated").flatMap { Int($0) } ?? 1, 64))
                    var rowHTML = "<tr>"
                    var hasContent = false
                    for c in r.elements {
                        if c.name == "covered-table-cell" { continue }
                        guard c.name == "table-cell" else { continue }
                        let repeatCells = max(1, min(c.attr("table:number-columns-repeated").flatMap { Int($0) } ?? 1, 32))
                        let sink = Sink()
                        blocks(c.elements, sink: sink, nested: true, listStyle: nil)
                        sink.flush()
                        let content = sink.blocks.map { $0.html }.joined()
                        if !content.isEmpty { hasContent = true }
                        var attrs = ""
                        if let cs = c.attr("table:number-columns-spanned").flatMap({ Int($0) }), cs > 1 { attrs += " colspan=\"\(cs)\"" }
                        if let rs = c.attr("table:number-rows-spanned").flatMap({ Int($0) }), rs > 1 { attrs += " rowspan=\"\(rs)\"" }
                        let tag = header ? "th" : "td"
                        for _ in 0..<(content.isEmpty ? min(repeatCells, 1) : repeatCells) {
                            rowHTML += "<\(tag)\(attrs)>\(content)</\(tag)>"
                        }
                    }
                    rowHTML += "</tr>"
                    if hasContent || repeatCount == 1 {
                        if !header && !bodyOpen {
                            html += "<tbody>"
                            bodyOpen = true
                        }
                        for _ in 0..<(hasContent ? repeatCount : 1) {
                            html += rowHTML
                            rowsEmitted += 1
                        }
                    }
                case "table-rows", "table-row-group":
                    rows(r, header: header)
                case "table-header-rows":
                    if bodyOpen {
                        html += "</tbody>"
                        bodyOpen = false
                    }
                    html += "<thead>"
                    rows(r, header: true)
                    html += "</thead>"
                default:
                    break
                }
            }
        }
        rows(el, header: false)
        if bodyOpen { html += "</tbody>" }
        html += "</table>"
        return rowsEmitted > 0 ? html : ""
    }
}
