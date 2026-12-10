import Foundation
import NaturalLanguage

nonisolated enum DocsHTML {
    @inline(__always) static func isStrippedControl(_ v: UInt32) -> Bool {
        (v < 0x20 && v != 0x09 && v != 0x0A && v != 0x0D) || v == 0x7F || v == 0xFFFE || v == 0xFFFF
    }

    static func escapeText(_ s: String) -> String {
        var needs = false
        for u in s.utf8 where u == 0x26 || u == 0x3C || u == 0x3E || u < 0x20 || u == 0x7F || u == 0xEF {
            if u == 0x09 || u == 0x0A || u == 0x0D { continue }
            needs = true
            break
        }
        guard needs else { return s }
        var out = ""
        out.reserveCapacity(s.utf8.count + 16)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default:
                if !isStrippedControl(ch.value) { out.unicodeScalars.append(ch) }
            }
        }
        return out
    }

    static func escapeAttr(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 8)
        for ch in s.unicodeScalars {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                if !isStrippedControl(ch.value) { out.unicodeScalars.append(ch) }
            }
        }
        return out
    }

    static func documentParts(title: String?, language: String?, head: String = "", bodyClass: String? = nil) -> (prefix: String, suffix: String) {
        var s = "<!DOCTYPE html>\n<html"
        if let language, !language.isEmpty { s += " lang=\"\(escapeAttr(language))\"" }
        s += "><head><meta charset=\"utf-8\"><title>"
        s += escapeText(title ?? "")
        s += "</title>"
        s += head
        s += "</head><body"
        if let bodyClass { s += " class=\"\(escapeAttr(bodyClass))\"" }
        s += ">\n"
        return (s, "\n</body></html>\n")
    }

    static func document(title: String?, language: String?, head: String = "", body: String, bodyClass: String? = nil) -> String {
        let parts = documentParts(title: title, language: language, head: head, bodyClass: bodyClass)
        return parts.prefix + body + parts.suffix
    }

    static func slug(_ text: String) -> String {
        var out = ""
        var lastDash = false
        for ch in text.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) {
                out.unicodeScalars.append(ch)
                lastDash = false
            } else if ch == "-" || ch == "_" {
                out.unicodeScalars.append(ch)
                lastDash = ch == "-"
            } else if ch == " " || ch == "\t" {
                if !lastDash && !out.isEmpty {
                    out += "-"
                    lastDash = true
                }
            }
            if out.utf8.count > 80 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    static func sanitizeID(_ raw: String) -> String {
        var out = ""
        for ch in raw.unicodeScalars {
            if ch == " " || ch == "\"" || ch == "'" || ch == "<" || ch == ">" || ch == "&" || ch == "#" || ch.value < 0x20 {
                out += "_"
            } else {
                out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    static func collapseWhitespace(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        var pendingSpace = false
        for ch in s.unicodeScalars {
            if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\u{0B}" || ch == "\u{0C}" {
                pendingSpace = true
            } else {
                if pendingSpace && !out.isEmpty { out += " " }
                pendingSpace = false
                out.unicodeScalars.append(ch)
            }
        }
        return out
    }

    static func stripBold(_ html: String) -> String {
        guard html.contains("<b>") else { return html }
        return html.replacingOccurrences(of: "<b>", with: "").replacingOccurrences(of: "</b>", with: "")
    }

    static func plainTitle(_ s: String, limit: Int = 200) -> String {
        let t = collapseWhitespace(s).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > limit { return String(t.prefix(limit)) + "\u{2026}" }
        return t
    }

    static let baseCSS = """
    .rb-center{text-align:center}
    .rb-right{text-align:end}
    .rb-justify{text-align:justify}
    .rb-smallcaps{font-variant:small-caps}
    .rb-title{text-align:center}
    .rb-subtitle{text-align:center;font-style:italic}
    .rb-scene{text-align:center;text-indent:0;margin:1em 0}
    img{max-width:100%;height:auto}
    pre{white-space:pre-wrap;overflow-wrap:anywhere}
    table.rb-table{border-collapse:collapse;margin:1em 0;max-width:100%}
    table.rb-table td,table.rb-table th{border:thin solid color-mix(in srgb,currentColor 35%,transparent);padding:0.25em 0.5em;vertical-align:top;text-indent:0}
    table.rb-table p{margin:0;text-indent:0}
    a.rb-noteref{text-decoration:none}
    sup.rb-noteref{line-height:0}
    .rb-notes .rb-note{margin:0.6em 0}
    .rb-notes .rb-note p{text-indent:0;margin:0.2em 0}
    a.rb-backlink{text-decoration:none;margin-inline-end:0.4em}
    .rb-textbox{display:block;margin:0.5em 0}
    li.rb-task{list-style:none}
    li.rb-task input{margin-inline-end:0.5em}
    blockquote{margin-inline:1.5em}
    """
}

nonisolated enum DocsLanguage {
    static let rightToLeft: Set<String> = ["ar", "he", "iw", "fa", "ur", "yi", "ps", "sd", "ug", "dv", "ckb"]

    static func detect(_ text: String) -> String? {
        let sample = String(text.prefix(8000))
        var letters = 0
        for ch in sample.unicodeScalars where CharacterSet.letters.contains(ch) {
            letters += 1
            if letters >= 40 { break }
        }
        guard letters >= 40 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value }), best.value >= 0.55, best.key != .undetermined else { return nil }
        return best.key.rawValue
    }

    static func detect(blocks: [DocsBlock]) -> String? {
        var html = ""
        for b in blocks {
            html += b.html
            html += "\n"
            if html.utf8.count > 24_000 { break }
        }
        return detect(HTMLTextExtractor.plainText(fromHTML: "<body>" + html))
    }

    static func isRightToLeft(_ language: String?) -> Bool {
        guard let language, !language.isEmpty else { return false }
        let base = language.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return rightToLeft.contains(base)
    }
}

nonisolated struct DocsIDAllocator {
    private var used: Set<String> = []

    mutating func reserve(_ id: String) {
        used.insert(id)
    }

    func contains(_ id: String) -> Bool { used.contains(id) }

    mutating func unique(_ base: String) -> String {
        var b = DocsHTML.sanitizeID(base)
        if b.isEmpty { b = "section" }
        if let first = b.unicodeScalars.first, CharacterSet.decimalDigits.contains(first) { b = "s-" + b }
        if !used.contains(b) {
            used.insert(b)
            return b
        }
        var n = 1
        while used.contains("\(b)-\(n)") { n += 1 }
        let id = "\(b)-\(n)"
        used.insert(id)
        return id
    }
}

nonisolated struct DocsRunFormat: OptionSet, Hashable, Sendable {
    let rawValue: Int
    static let bold = DocsRunFormat(rawValue: 1)
    static let italic = DocsRunFormat(rawValue: 2)
    static let underline = DocsRunFormat(rawValue: 4)
    static let strike = DocsRunFormat(rawValue: 8)
    static let superscript = DocsRunFormat(rawValue: 16)
    static let subscript_ = DocsRunFormat(rawValue: 32)
    static let smallCaps = DocsRunFormat(rawValue: 64)
    static let code = DocsRunFormat(rawValue: 128)

    static let ordered: [(DocsRunFormat, String, String)] = [
        (.bold, "<b>", "</b>"),
        (.italic, "<i>", "</i>"),
        (.underline, "<u>", "</u>"),
        (.strike, "<s>", "</s>"),
        (.superscript, "<sup>", "</sup>"),
        (.subscript_, "<sub>", "</sub>"),
        (.smallCaps, "<span class=\"rb-smallcaps\">", "</span>"),
        (.code, "<code>", "</code>")
    ]
}

nonisolated struct DocsInlineWriter {
    private(set) var html = ""
    private var linkOpen = false
    private var currentLink: String?
    private var openTags: [Int] = []
    private(set) var hasVisibleContent = false
    private(set) var plainText = ""
    var preserveSpaces = true

    init(preserveSpaces: Bool = true) {
        self.preserveSpaces = preserveSpaces
    }

    private mutating func transition(format: DocsRunFormat, link: String?) {
        let wanted = DocsRunFormat.ordered.indices.filter { format.contains(DocsRunFormat.ordered[$0].0) }
        if link != currentLink || (link != nil && !linkOpen) {
            closeFormats(downTo: 0)
            if linkOpen {
                html += "</a>"
                linkOpen = false
            }
            currentLink = link
            if let link {
                html += "<a href=\"\(DocsHTML.escapeAttr(link))\">"
                linkOpen = true
            }
        }
        var common = 0
        while common < openTags.count && common < wanted.count && openTags[common] == wanted[common] { common += 1 }
        closeFormats(downTo: common)
        for i in wanted[common...] {
            html += DocsRunFormat.ordered[i].1
            openTags.append(i)
        }
    }

    private mutating func closeFormats(downTo count: Int) {
        while openTags.count > count {
            let i = openTags.removeLast()
            html += DocsRunFormat.ordered[i].2
        }
    }

    mutating func appendText(_ text: String, format: DocsRunFormat = [], link: String? = nil) {
        guard !text.isEmpty else { return }
        transition(format: format, link: link)
        plainText += text
        if !hasVisibleContent {
            for ch in text.unicodeScalars where !CharacterSet.whitespacesAndNewlines.contains(ch) {
                hasVisibleContent = true
                break
            }
        }
        var escaped = DocsHTML.escapeText(text)
        if preserveSpaces && escaped.contains("  ") {
            escaped = escaped.replacingOccurrences(of: "  ", with: " \u{00A0}")
        }
        html += escaped
    }

    mutating func appendRaw(_ raw: String, format: DocsRunFormat = [], link: String? = nil, visible: Bool = true) {
        guard !raw.isEmpty else { return }
        transition(format: format, link: link)
        if visible { hasVisibleContent = true }
        html += raw
    }

    mutating func appendAnchor(_ id: String) {
        html += "<a id=\"\(DocsHTML.escapeAttr(id))\"></a>"
    }

    mutating func finish() -> String {
        closeFormats(downTo: 0)
        if linkOpen {
            html += "</a>"
            linkOpen = false
        }
        currentLink = nil
        return html
    }
}

nonisolated struct DocsListStack {
    private var stack: [(tag: String, liOpen: Bool)] = []
    private(set) var buffer = ""

    var isOpen: Bool { !stack.isEmpty }

    mutating func addItem(depth rawDepth: Int, ordered: Bool, type: String? = nil, start: Int? = nil, itemClass: String? = nil, content: String) {
        let depth = max(1, min(rawDepth, 9))
        let tag = ordered ? "ol" : "ul"
        while stack.count > depth { closeTop() }
        if stack.count == depth, stack[stack.count - 1].tag != tag {
            closeTop()
        }
        while stack.count < depth {
            if !stack.isEmpty && !stack[stack.count - 1].liOpen {
                buffer += "<li>"
                stack[stack.count - 1].liOpen = true
            }
            var open = "<\(tag)"
            if ordered {
                if let type, !type.isEmpty, type != "1" { open += " type=\"\(type)\"" }
                if let start, start != 1 { open += " start=\"\(start)\"" }
            }
            open += ">"
            buffer += open
            stack.append((tag, false))
        }
        if stack[stack.count - 1].liOpen {
            buffer += "</li>"
        }
        if let itemClass {
            buffer += "<li class=\"\(itemClass)\">"
        } else {
            buffer += "<li>"
        }
        buffer += content
        stack[stack.count - 1].liOpen = true
    }

    private mutating func closeTop() {
        guard let top = stack.popLast() else { return }
        if top.liOpen { buffer += "</li>" }
        buffer += "</\(top.tag)>"
    }

    mutating func flush() -> String? {
        while !stack.isEmpty { closeTop() }
        guard !buffer.isEmpty else { return nil }
        let out = buffer
        buffer = ""
        return out
    }
}

nonisolated struct DocsHeading: Sendable {
    var level: Int
    var title: String
    var id: String
    var inTOC: Bool = true
}

nonisolated struct DocsBlock: Sendable {
    var html: String
    var heading: DocsHeading?
    var breakBefore: Bool = false

    init(html: String, heading: DocsHeading? = nil, breakBefore: Bool = false) {
        self.html = html
        self.heading = heading
        self.breakBefore = breakBefore
    }
}

nonisolated struct DocsChapterPolicy: Sendable {
    var splitThreshold: Int
    var splitLevel: Int
    var minChapterBytes: Int
    var maxChapterBytes: Int
    var splitAtPageBreaks: Bool

    static let standard = DocsChapterPolicy(splitThreshold: 120_000, splitLevel: 1, minChapterBytes: 1_500, maxChapterBytes: 150_000, splitAtPageBreaks: false)
}

nonisolated struct DocsBuiltBook: Sendable {
    var chapters: [ReflowChapter]
    var toc: [TOCEntry]
    var files: [String: Data]
}

nonisolated struct DocsChapterSource: Sendable {
    var title: String?
    var body: String
    var headings: [DocsHeading]
    var leadingHeadingID: String?
}

nonisolated enum DocsBookAssembler {
    static func group(blocks: [DocsBlock], policy: DocsChapterPolicy) -> [DocsChapterSource] {
        var total = 0
        for b in blocks { total += b.html.utf8.count }
        let splitting = total > policy.splitThreshold
        var groups: [[DocsBlock]] = []
        var current: [DocsBlock] = []
        var size = 0
        var contentSize = 0
        for block in blocks {
            let bsize = block.html.utf8.count
            if !current.isEmpty {
                var split = false
                if splitting {
                    let atHeading = block.heading.map { $0.level <= policy.splitLevel } ?? false
                    let atBreak = policy.splitAtPageBreaks && block.breakBefore
                    if (atHeading || atBreak) && contentSize >= policy.minChapterBytes { split = true }
                }
                if !split && size + bsize > policy.maxChapterBytes && contentSize >= policy.minChapterBytes {
                    split = true
                }
                if split {
                    var carry: [DocsBlock] = []
                    while let last = current.last, last.heading != nil, current.count > 1 {
                        carry.insert(current.removeLast(), at: 0)
                    }
                    groups.append(current)
                    current = carry
                    size = carry.reduce(0) { $0 + $1.html.utf8.count }
                    contentSize = 0
                }
            }
            current.append(block)
            size += bsize
            if block.heading == nil { contentSize += bsize }
        }
        if !current.isEmpty { groups.append(current) }
        return groups.map { g in
            var body = ""
            var headings: [DocsHeading] = []
            for b in g {
                body += b.html
                body += "\n"
                if let h = b.heading { headings.append(h) }
            }
            let title = g.first(where: { $0.heading != nil })?.heading?.title
            let leading = g.first?.heading?.id
            return DocsChapterSource(title: title, body: body, headings: headings, leadingHeadingID: leading)
        }
    }

    static func build(chapters sources: [DocsChapterSource], hrefPrefix: String, bookTitle: String?, language: String?, head: String = "", bodyClass: String? = nil) -> DocsBuiltBook {
        var hrefs: [String] = []
        for i in sources.indices {
            hrefs.append(String(format: "%@%04d.html", hrefPrefix, i + 1))
        }
        var idMap: [String: Int] = [:]
        for (i, src) in sources.enumerated() {
            for id in collectIDs(src.body) where idMap[id] == nil {
                idMap[id] = i
            }
        }
        var files: [String: Data] = [:]
        var chapters: [ReflowChapter] = []
        var toc: [TOCEntry] = []
        var minLevel = Int.max
        for s in sources { for h in s.headings where h.inTOC { minLevel = min(minLevel, h.level) } }
        var lastLevel = -1
        for (i, src) in sources.enumerated() {
            let body = rewriteLinks(src.body, current: i, idMap: idMap, hrefs: hrefs)
            let docTitle = src.title ?? bookTitle
            let html = DocsHTML.document(title: docTitle, language: language, head: head, body: body, bodyClass: bodyClass)
            files[hrefs[i]] = Data(html.utf8)
            chapters.append(ReflowChapter(index: i, href: hrefs[i], title: src.title))
            for h in src.headings where h.inTOC {
                var level = h.level - (minLevel == Int.max ? 0 : minLevel)
                level = max(0, min(level, lastLevel + 1))
                lastLevel = level
                let fragment: String? = (h.id == src.leadingHeadingID) ? nil : h.id
                toc.append(TOCEntry(id: toc.count, title: h.title, level: level, index: i, fragment: fragment))
            }
        }
        return DocsBuiltBook(chapters: chapters, toc: toc, files: files)
    }

    static func collectIDs(_ html: String) -> [String] {
        var out: [String] = []
        var search = html[...]
        while let r = search.range(of: " id=\"") {
            let rest = search[r.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { break }
            out.append(String(rest[..<end]))
            search = rest[rest.index(after: end)...]
        }
        return out
    }

    static func rewriteLinks(_ html: String, current: Int, idMap: [String: Int], hrefs: [String]) -> String {
        guard html.contains("href=\"#") else { return html }
        var out = ""
        out.reserveCapacity(html.utf8.count + 256)
        var rest = html[...]
        while let r = rest.range(of: "href=\"#") {
            out += rest[..<r.lowerBound]
            let after = rest[r.upperBound...]
            guard let end = after.firstIndex(of: "\"") else {
                out += rest[r.lowerBound...]
                rest = ""
                break
            }
            let id = String(after[..<end])
            let decoded = id.replacingOccurrences(of: "&amp;", with: "&")
            if let target = idMap[decoded] ?? idMap[id], target != current {
                let file = (hrefs[target] as NSString).lastPathComponent
                out += "href=\"\(file)#\(id)\""
            } else {
                out += "href=\"#\(id)\""
            }
            rest = after[after.index(after: end)...]
        }
        out += rest
        return out
    }
}

nonisolated final class DocsCompositeProvider: ResourceProvider, @unchecked Sendable {
    private let overlay: [String: Data]
    private let types: [String: String]
    private let fallback: (any ResourceProvider)?

    init(files: [String: Data], types: [String: String] = [:], fallback: (any ResourceProvider)? = nil) {
        var normalized: [String: Data] = [:]
        for (k, v) in files { normalized[ZipPath.normalize(k)] = v }
        var t: [String: String] = [:]
        for (k, v) in types { t[ZipPath.normalize(k)] = v }
        self.overlay = normalized
        self.types = t
        self.fallback = fallback
    }

    func data(at path: String) -> Data? {
        let n = ZipPath.normalize(path)
        if let d = overlay[n] { return d }
        return fallback?.data(at: n)
    }

    func mimeType(at path: String) -> String {
        let n = ZipPath.normalize(path)
        if let t = types[n] { return t }
        if overlay[n] == nil, let fallback { return fallback.mimeType(at: n) }
        return MimeTypes.mimeType(forPath: n)
    }
}

nonisolated final class DocsDirectoryProvider: ResourceProvider, @unchecked Sendable {
    private let rootPath: String
    private let root: URL
    private let cache = NSCache<NSString, NSData>()
    static let maxResourceSize = 96 * 1024 * 1024

    init(root: URL) {
        let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
        self.root = resolved
        var p = resolved.path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        self.rootPath = p
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    func data(at path: String) -> Data? {
        let n = ZipPath.normalize(path)
        guard !n.isEmpty else { return nil }
        if let hit = cache.object(forKey: n as NSString) { return hit as Data }
        let url = root.appendingPathComponent(n).standardizedFileURL.resolvingSymlinksInPath()
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        guard url.path.hasPrefix(prefix) else { return nil }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              (values.fileSize ?? 0) <= DocsDirectoryProvider.maxResourceSize else { return nil }
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        cache.setObject(d as NSData, forKey: n as NSString, cost: d.count)
        return d
    }
}

nonisolated enum DocsImageType {
    static func detect(_ data: Data) -> (ext: String, mime: String)? {
        guard data.count >= 4 else { return nil }
        let b0 = data[data.startIndex], b1 = data[data.startIndex + 1], b2 = data[data.startIndex + 2], b3 = data[data.startIndex + 3]
        if b0 == 0xFF && b1 == 0xD8 && b2 == 0xFF { return ("jpg", "image/jpeg") }
        if b0 == 0x89 && b1 == 0x50 && b2 == 0x4E && b3 == 0x47 { return ("png", "image/png") }
        if b0 == 0x47 && b1 == 0x49 && b2 == 0x46 && b3 == 0x38 { return ("gif", "image/gif") }
        if b0 == 0x42 && b1 == 0x4D && data.count > 26 { return ("bmp", "image/bmp") }
        if b0 == 0x49 && b1 == 0x49 && b2 == 0x2A && b3 == 0x00 { return ("tif", "image/tiff") }
        if b0 == 0x4D && b1 == 0x4D && b2 == 0x00 && b3 == 0x2A { return ("tif", "image/tiff") }
        if data.count >= 12, b0 == 0x52, b1 == 0x49, b2 == 0x46, b3 == 0x46,
           data[data.startIndex + 8] == 0x57, data[data.startIndex + 9] == 0x45, data[data.startIndex + 10] == 0x42, data[data.startIndex + 11] == 0x50 {
            return ("webp", "image/webp")
        }
        let head = String(decoding: data.prefix(512), as: UTF8.self)
        if head.contains("<svg") { return ("svg", "image/svg+xml") }
        return nil
    }

    static func isWebDisplayable(path: String) -> Bool {
        switch (path as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "bmp", "webp", "svg", "tif", "tiff", "heic": return true
        default: return false
        }
    }
}

nonisolated enum DocsFile {
    static func read(_ url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && (error.code == NSFileReadNoPermissionError) {
                throw DocumentError.accessDenied
            }
            if FileManager.default.fileExists(atPath: url.path) {
                throw DocumentError.accessDenied
            }
            throw DocumentError.notFound
        }
    }

    static func readPrefix(_ url: URL, maxBytes: Int) throws -> Data {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            if FileManager.default.fileExists(atPath: url.path) { throw DocumentError.accessDenied }
            throw DocumentError.notFound
        }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: maxBytes)) ?? Data()
    }

    static func isCompoundFile(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let sig: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]
        for i in 0..<8 where data[data.startIndex + i] != sig[i] { return false }
        return true
    }

    static func splitNames(_ raw: String) -> [String] {
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: ";\n"))
        var out: [String] = []
        for p in parts {
            let t = DocsHTML.collapseWhitespace(p).trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && !out.contains(t) { out.append(t) }
        }
        return out
    }

    static func splitKeywords(_ raw: String) -> [String] {
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: ",;\n"))
        var out: [String] = []
        for p in parts {
            let t = p.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && !out.contains(t) { out.append(t) }
        }
        return out
    }

    static func year(from raw: String?) -> String? {
        guard let raw else { return nil }
        let digits = raw.unicodeScalars.prefix(while: { CharacterSet.decimalDigits.contains($0) })
        if digits.count >= 4 {
            let y = String(String.UnicodeScalarView(digits.prefix(4)))
            if let v = Int(y), v > 1000, v < 3000 { return y }
        }
        if let r = raw.range(of: "(1[0-9]|20)[0-9]{2}", options: .regularExpression) {
            return String(raw[r])
        }
        return nil
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = DocsHTML.collapseWhitespace(s).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func romanNumeral(_ n: Int) -> String {
        guard n > 0 && n < 4000 else { return String(n) }
        let table: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"), (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
        var v = n
        var out = ""
        for (value, sym) in table {
            while v >= value {
                out += sym
                v -= value
            }
        }
        return out
    }
}

nonisolated struct DocsNoteEntry {
    var isFootnote: Bool
    var number: Int
    var html: String
}

nonisolated enum DocsNotes {
    static func label(isFootnote: Bool, number: Int) -> String {
        isFootnote ? String(number) : DocsFile.romanNumeral(number)
    }

    static func stripReferences(_ html: String) -> String {
        guard html.contains("rb-noteref") else { return html }
        return html.replacingOccurrences(of: "<a class=\"rb-noteref\"[^>]*><sup class=\"rb-noteref\">[^<]*</sup></a>", with: "", options: .regularExpression)
    }

    static func reference(isFootnote: Bool, number: Int, refID: String) -> String {
        let prefix = isFootnote ? "fn" : "en"
        return "<a class=\"rb-noteref\" id=\"\(refID)\" href=\"#\(prefix)-\(number)\" role=\"doc-noteref\"><sup class=\"rb-noteref\">\(label(isFootnote: isFootnote, number: number))</sup></a>"
    }

    static func chapter(entries: [DocsNoteEntry], ids: inout DocsIDAllocator) -> DocsChapterSource? {
        guard !entries.isEmpty else { return nil }
        for entry in entries { ids.reserve("\(entry.isFootnote ? "fn" : "en")-\(entry.number)") }
        let title = String(localized: "Notes")
        let notesID = ids.unique("rb-notes")
        var body = "<section class=\"rb-notes\" role=\"doc-endnotes\"><h1 id=\"\(notesID)\">\(DocsHTML.escapeText(title))</h1>\n"
        let hasFoot = entries.contains { $0.isFootnote }
        let hasEnd = entries.contains { !$0.isFootnote }
        for footPass in [true, false] {
            let group = entries.filter { $0.isFootnote == footPass }
            if group.isEmpty { continue }
            if hasFoot && hasEnd {
                let sub = footPass ? String(localized: "Footnotes") : String(localized: "Endnotes")
                body += "<h2>\(DocsHTML.escapeText(sub))</h2>\n"
            }
            for entry in group {
                let prefix = entry.isFootnote ? "fn" : "en"
                let back = "<a class=\"rb-backlink\" href=\"#\(prefix)ref-\(entry.number)\" role=\"doc-backlink\">\(label(isFootnote: entry.isFootnote, number: entry.number))</a>"
                var content = entry.html
                if content.hasPrefix("<p>") {
                    content = "<p>" + back + content.dropFirst(3)
                } else if content.hasPrefix("<p "), let gt = content.firstIndex(of: ">") {
                    content = String(content[...gt]) + back + content[content.index(after: gt)...]
                } else {
                    content = "<p>\(back)</p>" + content
                }
                body += "<div class=\"rb-note\" id=\"\(prefix)-\(entry.number)\" role=\"\(entry.isFootnote ? "doc-footnote" : "doc-endnote")\">\(content)</div>\n"
            }
        }
        body += "</section>"
        return DocsChapterSource(title: title, body: body, headings: [DocsHeading(level: 1, title: title, id: notesID)], leadingHeadingID: notesID)
    }
}

nonisolated struct DocsSizeSample {
    var size: Double
    var chars: Int
    var candidate: Bool
}

nonisolated enum DocsSizeHeadings {
    static func levels(_ samples: [DocsSizeSample]) -> [Double: Int] {
        var weights: [Double: Int] = [:]
        for s in samples where s.size > 0 { weights[s.size, default: 0] += s.chars }
        guard let body = weights.max(by: { $0.value < $1.value })?.key else { return [:] }
        var sizes = Set<Double>()
        var headingChars = 0
        var totalChars = 0
        for s in samples {
            totalChars += s.chars
            if s.candidate && s.size >= body * 1.18 && s.chars > 0 && s.chars <= 200 {
                sizes.insert(s.size)
                headingChars += s.chars
            }
        }
        guard headingChars > 0, headingChars * 100 <= totalChars * 35 else { return [:] }
        var out: [Double: Int] = [:]
        for (i, s) in sizes.sorted(by: >).enumerated() { out[s] = min(i + 1, 4) }
        return out
    }
}
