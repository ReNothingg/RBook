import Foundation

nonisolated enum DocsMarkdownParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.markdown]
    static let chapterPrefix = "__rbook_md_"

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let data = try DocsFile.readPrefix(url, maxBytes: 32 * 1024)
        let detection = DocsTextEncoding.detect(data, fullValidation: false)
        let text = DocsTextEncoding.decode(data, detection: detection)
        var lines = DocsMarkdown.splitLines(text)
        let front = DocsMarkdown.extractFrontMatter(&lines)
        var meta = front
        if meta.title == nil {
            meta.title = DocsMarkdown.firstTitle(lines)
        }
        return meta
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let data = try DocsFile.read(url)
        let detection = DocsTextEncoding.detect(data)
        let text = DocsTextEncoding.decode(data, detection: detection)
        let fallback = DocsDirectoryProvider(root: url.deletingLastPathComponent())
        return .reflowable(DocsMarkdown.makeDocument(text: text, fallback: fallback))
    }
}

nonisolated indirect enum DocsMDBlock {
    case heading(level: Int, text: String)
    case paragraph(String)
    case code(info: String, text: String)
    case html(String)
    case quote([DocsMDBlock])
    case list(ordered: Bool, start: Int, tight: Bool, items: [DocsMDListItem])
    case rule
    case table(header: [String], aligns: [String?], rows: [[String]])
}

nonisolated struct DocsMDListItem {
    var blocks: [DocsMDBlock]
    var task: Bool?
}

nonisolated struct DocsMDRef {
    var url: String
    var title: String?
}

nonisolated final class DocsMarkdown {
    var refs: [String: DocsMDRef] = [:]
    var ids = DocsIDAllocator()
    var footnoteDefs: [String: [String]] = [:]
    var footnoteNumbers: [String: Int] = [:]
    var footnoteOrder: [String] = []
    var footnotesEnabled = true
    var nesting = 0

    static func makeDocument(text: String, fallback: any ResourceProvider) -> ReflowableDocument {
        var lines = splitLines(text)
        var meta = extractFrontMatter(&lines)
        if meta.language == nil { meta.language = DocsLanguage.detect(String(text.prefix(12_000))) }
        let md = DocsMarkdown()
        let blocks = md.parseBlocks(lines)
        if meta.title == nil, let first = blocks.first, case .heading(1, let t) = first {
            meta.title = DocsHTML.plainTitle(md.plainText(t))
        }
        var docBlocks: [DocsBlock] = []
        var h1Count = 0
        for b in blocks {
            if case .heading(1, _) = b { h1Count += 1 }
        }
        for b in blocks {
            if case .heading(let level, let raw) = b {
                let (t, customID) = DocsMarkdown.headingAttributes(raw)
                let inner = md.inline(t)
                let title = DocsHTML.plainTitle(HTMLTextExtractor.plainText(fromHTML: "<body>" + DocsNotes.stripReferences(inner)))
                let base = customID ?? (DocsHTML.slug(title).isEmpty ? "section" : DocsHTML.slug(title))
                let id = md.ids.unique(base)
                let html = "<h\(level) id=\"\(id)\">\(inner)</h\(level)>"
                docBlocks.append(DocsBlock(html: html, heading: DocsHeading(level: level, title: title.isEmpty ? "\u{2014}" : title, id: id, inTOC: level <= 3)))
            } else {
                docBlocks.append(DocsBlock(html: md.render(b, tight: false)))
            }
        }
        let policy = DocsChapterPolicy(splitThreshold: 100_000, splitLevel: h1Count > 1 ? 1 : 2, minChapterBytes: 1_500, maxChapterBytes: 150_000, splitAtPageBreaks: false)
        var sources = DocsBookAssembler.group(blocks: docBlocks, policy: policy)
        for i in sources.indices {
            sources[i].body = DocsHTMLParser.sanitize(sources[i].body, ownFileName: nil)
        }
        if sources.isEmpty { sources = [DocsChapterSource(title: meta.title, body: "", headings: [], leadingHeadingID: nil)] }
        if var notes = md.notesChapter() {
            notes.body = DocsHTMLParser.sanitize(notes.body, ownFileName: nil)
            sources.append(notes)
        }
        let built = DocsBookAssembler.build(chapters: sources, hrefPrefix: DocsMarkdownParser.chapterPrefix, bookTitle: meta.title, language: meta.language)
        let provider = DocsCompositeProvider(files: built.files, fallback: fallback)
        return ReflowableDocument(metadata: meta, chapters: built.chapters, toc: built.toc, resources: provider, extraCSS: DocsHTML.baseCSS, isRightToLeft: DocsLanguage.isRightToLeft(meta.language), language: meta.language)
    }

    func footnoteReference(_ raw: String) -> String? {
        let key = normalizeLabel(raw)
        guard footnoteDefs[key] != nil else { return nil }
        guard footnotesEnabled else { return "" }
        let number: Int
        if let n = footnoteNumbers[key] {
            number = n
        } else {
            footnoteOrder.append(key)
            number = footnoteOrder.count
            footnoteNumbers[key] = number
        }
        let refID = ids.unique("fnref-\(number)")
        return DocsNotes.reference(isFootnote: true, number: number, refID: refID)
    }

    func notesChapter() -> DocsChapterSource? {
        var entries: [DocsNoteEntry] = []
        var k = 0
        while k < footnoteOrder.count && k < 10_000 {
            let lines = footnoteDefs[footnoteOrder[k]] ?? []
            let html = parseBlocks(lines).map { render($0, tight: false) }.joined(separator: "\n")
            entries.append(DocsNoteEntry(isFootnote: true, number: k + 1, html: html.isEmpty ? "<p></p>" : html))
            k += 1
        }
        return DocsNotes.chapter(entries: entries, ids: &ids)
    }

    static func footnoteDefinition(_ line: String) -> (label: String, content: String)? {
        let indent = indentOf(line)
        guard indent <= 3 else { return nil }
        let s = line.dropFirst(indent)
        guard s.hasPrefix("[^"), let close = s.firstIndex(of: "]") else { return nil }
        let label = s[s.index(s.startIndex, offsetBy: 2)..<close]
        let after = s[s.index(after: close)...]
        guard !label.isEmpty, label.count <= 100, after.hasPrefix(":") else { return nil }
        return (String(label), String(after.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    static func headingAttributes(_ raw: String) -> (String, String?) {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard t.hasSuffix("}"), let open = t.range(of: "{#", options: .backwards) else { return (raw, nil) }
        let inside = t[open.upperBound..<t.index(before: t.endIndex)]
        let id = inside.prefix(while: { !$0.isWhitespace })
        guard !id.isEmpty, !id.contains("}") else { return (raw, nil) }
        return (String(t[..<open.lowerBound]).trimmingCharacters(in: .whitespaces), String(id))
    }

    static func splitLines(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateLines { line, _ in
            out.append(DocsMarkdown.expandLeadingTabs(line))
        }
        return out
    }

    static func expandLeadingTabs(_ line: String) -> String {
        guard line.contains("\t") else { return line }
        var col = 0
        var prefix = ""
        var idx = line.startIndex
        while idx < line.endIndex {
            let c = line[idx]
            if c == " " {
                prefix += " "
                col += 1
            } else if c == "\t" {
                let n = 4 - (col % 4)
                prefix += String(repeating: " ", count: n)
                col += n
            } else {
                break
            }
            idx = line.index(after: idx)
        }
        return prefix + line[idx...]
    }

    static func extractFrontMatter(_ lines: inout [String]) -> BookMetadata {
        var meta = BookMetadata()
        guard let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---" else { return meta }
        var end = -1
        for i in 1..<min(lines.count, 200) {
            let t = lines[i].trimmingCharacters(in: .whitespaces)
            if t == "---" || t == "..." {
                end = i
                break
            }
        }
        guard end > 0 else { return meta }
        var currentKey: String?
        var lists: [String: [String]] = [:]
        var values: [String: String] = [:]
        for i in 1..<end {
            let raw = lines[i]
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("#") { continue }
            if t.hasPrefix("- "), let key = currentKey {
                lists[key, default: []].append(unquote(String(t.dropFirst(2))))
                continue
            }
            guard let colon = t.firstIndex(of: ":") else { continue }
            let key = t[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            currentKey = key
            if value.hasPrefix("[") && value.hasSuffix("]") {
                value = String(value.dropFirst().dropLast())
                lists[key] = value.split(separator: ",").map { unquote(String($0)) }.filter { !$0.isEmpty }
            } else if !value.isEmpty {
                values[key] = unquote(value)
            }
        }
        lines.removeSubrange(0...end)
        meta.title = DocsFile.nonEmpty(values["title"])
        var authors = lists["authors"] ?? lists["author"] ?? []
        if authors.isEmpty, let a = values["author"] ?? values["authors"] { authors = DocsFile.splitNames(a.replacingOccurrences(of: ",", with: ";")) }
        meta.authors = authors
        meta.summary = DocsFile.nonEmpty(values["description"] ?? values["summary"] ?? values["abstract"])
        meta.language = DocsFile.nonEmpty(values["lang"] ?? values["language"])
        meta.year = DocsFile.year(from: values["date"] ?? values["year"])
        meta.publisher = DocsFile.nonEmpty(values["publisher"])
        meta.series = DocsFile.nonEmpty(values["series"])
        var genres = lists["tags"] ?? lists["keywords"] ?? lists["categories"] ?? []
        if genres.isEmpty, let k = values["tags"] ?? values["keywords"] { genres = DocsFile.splitKeywords(k) }
        meta.genres = genres
        meta.identifier = DocsFile.nonEmpty(values["isbn"] ?? values["identifier"])
        return meta
    }

    static func unquote(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, let f = t.first, let l = t.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }

    static func firstTitle(_ lines: [String]) -> String? {
        for (i, line) in lines.enumerated() {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("# ") {
                var title = String(t.dropFirst(2))
                while title.hasSuffix("#") { title.removeLast() }
                return DocsFile.nonEmpty(stripInlineMarkup(title))
            }
            if i + 1 < lines.count {
                let next = lines[i + 1].trimmingCharacters(in: .whitespaces)
                if !next.isEmpty && next.allSatisfy({ $0 == "=" }) {
                    return DocsFile.nonEmpty(stripInlineMarkup(t))
                }
            }
            return nil
        }
        return nil
    }

    static func stripInlineMarkup(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "[*_`~]", with: "", options: .regularExpression)
        return t
    }

    func plainText(_ inlineSource: String) -> String {
        footnotesEnabled = false
        defer { footnotesEnabled = true }
        return HTMLTextExtractor.plainText(fromHTML: "<body>" + inline(inlineSource))
    }

    static func isBlank(_ s: String) -> Bool {
        s.utf8.allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    static func indentOf(_ s: String) -> Int {
        var n = 0
        for c in s.utf8 {
            if c == 0x20 { n += 1 } else { break }
        }
        return n
    }

    static func removeIndent(_ s: String, _ count: Int) -> String {
        var removed = 0
        var idx = s.utf8.startIndex
        let end = s.utf8.endIndex
        while idx < end && removed < count && s.utf8[idx] == 0x20 {
            idx = s.utf8.index(after: idx)
            removed += 1
        }
        return removed == 0 ? s : String(s[idx...])
    }

    static func isThematicBreak(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard let c = t.first, c == "-" || c == "*" || c == "_" else { return false }
        var count = 0
        for ch in t {
            if ch == c { count += 1 } else if ch != " " && ch != "\t" { return false }
        }
        return count >= 3
    }

    static func atxHeading(_ s: String) -> (Int, String)? {
        guard s.first == "#" else { return nil }
        var level = 0
        var idx = s.startIndex
        while idx < s.endIndex && s[idx] == "#" {
            level += 1
            idx = s.index(after: idx)
        }
        guard level >= 1 && level <= 6 else { return nil }
        if idx < s.endIndex && s[idx] != " " && s[idx] != "\t" { return nil }
        var content = s[idx...].trimmingCharacters(in: .whitespaces)
        if content.hasSuffix("#") {
            var trimmed = content
            while trimmed.hasSuffix("#") { trimmed.removeLast() }
            if trimmed.isEmpty || trimmed.hasSuffix(" ") || trimmed.hasSuffix("\t") {
                content = trimmed.trimmingCharacters(in: .whitespaces)
            }
        }
        return (level, content)
    }

    struct Fence {
        var char: Character
        var length: Int
        var indent: Int
        var info: String
    }

    static func fenceStart(_ line: String) -> Fence? {
        let indent = indentOf(line)
        guard indent <= 3 else { return nil }
        let s = line.dropFirst(indent)
        guard let c = s.first, c == "`" || c == "~" else { return nil }
        let run = s.prefix(while: { $0 == c }).count
        guard run >= 3 else { return nil }
        let info = s.dropFirst(run).trimmingCharacters(in: .whitespaces)
        if c == "`" && info.contains("`") { return nil }
        return Fence(char: c, length: run, indent: indent, info: info)
    }

    struct ListMarker {
        var ordered: Bool
        var bullet: Character
        var start: Int
        var markerIndent: Int
        var contentOffset: Int
        var content: String
    }

    static func listMarker(_ line: String) -> ListMarker? {
        let indent = indentOf(line)
        let s = Array(line.dropFirst(indent))
        guard !s.isEmpty else { return nil }
        var ordered = false
        var bullet: Character = "-"
        var start = 1
        var markerWidth = 0
        if s[0] == "-" || s[0] == "*" || s[0] == "+" {
            bullet = s[0]
            markerWidth = 1
        } else {
            var digits = 0
            while digits < s.count && digits < 10 && s[digits].isASCII && s[digits].isNumber { digits += 1 }
            guard digits >= 1 && digits <= 9 && digits < s.count && (s[digits] == "." || s[digits] == ")") else { return nil }
            ordered = true
            bullet = s[digits]
            start = Int(String(s[0..<digits])) ?? 1
            markerWidth = digits + 1
        }
        if markerWidth < s.count && s[markerWidth] != " " { return nil }
        var spaces = 0
        while markerWidth + spaces < s.count && s[markerWidth + spaces] == " " { spaces += 1 }
        let rest = String(s[(markerWidth + spaces)...])
        if rest.isEmpty {
            return ListMarker(ordered: ordered, bullet: bullet, start: start, markerIndent: indent, contentOffset: indent + markerWidth + 1, content: "")
        }
        if spaces > 4 {
            return ListMarker(ordered: ordered, bullet: bullet, start: start, markerIndent: indent, contentOffset: indent + markerWidth + 1, content: String(repeating: " ", count: spaces - 1) + rest)
        }
        return ListMarker(ordered: ordered, bullet: bullet, start: start, markerIndent: indent, contentOffset: indent + markerWidth + spaces, content: rest)
    }

    static let htmlBlockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col", "colgroup", "dd", "details",
        "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3",
        "h4", "h5", "h6", "head", "header", "hr", "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes",
        "ol", "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot", "th", "thead",
        "title", "tr", "track", "ul", "img", "picture", "svg", "hgroup", "aside", "figure"
    ]

    static func htmlBlockStart(_ line: String, canInterrupt: Bool) -> String? {
        let indent = indentOf(line)
        guard indent <= 3 else { return nil }
        let s = line.dropFirst(indent)
        guard s.hasPrefix("<") else { return nil }
        let lower = s.lowercased()
        for t in ["<script", "<pre", "<style", "<textarea"] where lower.hasPrefix(t) {
            let after = lower.dropFirst(t.count).first
            if after == nil || after == " " || after == ">" || after == "\t" { return "</" + t.dropFirst() }
        }
        if lower.hasPrefix("<!--") { return "-->" }
        if lower.hasPrefix("<?") { return "?>" }
        if lower.hasPrefix("<![cdata[") { return "]]>" }
        if lower.hasPrefix("<!") && lower.count > 2 { return ">" }
        var nameStart = lower.index(after: lower.startIndex)
        if nameStart < lower.endIndex && lower[nameStart] == "/" { nameStart = lower.index(after: nameStart) }
        let name = lower[nameStart...].prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" })
        guard !name.isEmpty else { return nil }
        let afterName = lower[nameStart...].dropFirst(name.count).first
        if htmlBlockTags.contains(String(name)) && (afterName == nil || afterName == " " || afterName == ">" || afterName == "/" || afterName == "\t") {
            return ""
        }
        if !canInterrupt {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.hasSuffix(">") && !trimmed.dropFirst().contains("<") || (trimmed.hasPrefix("</") && trimmed.hasSuffix(">")) {
                return ""
            }
        }
        return nil
    }

    static func splitTableRow(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") && !t.hasSuffix("\\|") { t.removeLast() }
        var cells: [String] = []
        var current = ""
        var inCode = false
        var prev: Character?
        for c in t {
            if c == "`" { inCode.toggle() }
            if c == "|" && prev != "\\" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                if c == "|" && prev == "\\" { current.removeLast() }
                current.append(c)
            }
            prev = c
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    static func tableDelimiter(_ line: String) -> [String?]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-"), t.contains("|") || t.hasPrefix(":") || t.hasPrefix("-") else { return nil }
        let cells = splitTableRow(t)
        var aligns: [String?] = []
        for c in cells {
            let cell = c.trimmingCharacters(in: .whitespaces)
            guard !cell.isEmpty else { return nil }
            let left = cell.hasPrefix(":"), right = cell.hasSuffix(":")
            let core = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
            aligns.append(left && right ? "center" : right ? "right" : left ? "left" : nil)
        }
        return aligns
    }

    func parseBlocks(_ lines: [String]) -> [DocsMDBlock] {
        nesting += 1
        defer { nesting -= 1 }
        if nesting > 24 {
            let text = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
            return text.isEmpty ? [] : [.paragraph(text)]
        }
        var blocks: [DocsMDBlock] = []
        var paragraph: [String] = []
        var i = 0
        let n = lines.count

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            var text = paragraph.joined(separator: "\n")
            text = extractReferenceDefinitions(text)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.paragraph(text))
            }
            paragraph = []
        }

        while i < n {
            let line = lines[i]
            if DocsMarkdown.isBlank(line) {
                flushParagraph()
                i += 1
                continue
            }
            let indent = DocsMarkdown.indentOf(line)
            if let def = DocsMarkdown.footnoteDefinition(line) {
                flushParagraph()
                var noteLines: [String] = [def.content]
                i += 1
                var previousBlank = false
                while i < n {
                    let l = lines[i]
                    if DocsMarkdown.isBlank(l) {
                        previousBlank = true
                        noteLines.append("")
                        i += 1
                        continue
                    }
                    if DocsMarkdown.indentOf(l) >= 4 {
                        noteLines.append(DocsMarkdown.removeIndent(l, 4))
                        previousBlank = false
                        i += 1
                        continue
                    }
                    if !previousBlank && DocsMarkdown.footnoteDefinition(l) == nil && !startsBlock(l) {
                        noteLines.append(l.trimmingCharacters(in: .whitespaces))
                        i += 1
                        continue
                    }
                    break
                }
                while let last = noteLines.last, last.isEmpty { noteLines.removeLast() }
                let key = normalizeLabel(def.label)
                if footnoteDefs[key] == nil { footnoteDefs[key] = noteLines }
                continue
            }
            if indent >= 4 && paragraph.isEmpty {
                var codeLines: [String] = []
                while i < n {
                    let l = lines[i]
                    if DocsMarkdown.isBlank(l) {
                        codeLines.append("")
                    } else if DocsMarkdown.indentOf(l) >= 4 {
                        codeLines.append(DocsMarkdown.removeIndent(l, 4))
                    } else {
                        break
                    }
                    i += 1
                }
                while let last = codeLines.last, last.isEmpty { codeLines.removeLast() }
                blocks.append(.code(info: "", text: codeLines.joined(separator: "\n")))
                continue
            }
            let stripped = String(line.dropFirst(min(indent, 3)))
            if let fence = DocsMarkdown.fenceStart(line) {
                flushParagraph()
                var codeLines: [String] = []
                i += 1
                while i < n {
                    let l = lines[i]
                    let li = DocsMarkdown.indentOf(l)
                    if li <= 3 {
                        let ls = l.dropFirst(li)
                        let run = ls.prefix(while: { $0 == fence.char }).count
                        if run >= fence.length && ls.dropFirst(run).trimmingCharacters(in: .whitespaces).isEmpty {
                            i += 1
                            break
                        }
                    }
                    codeLines.append(DocsMarkdown.removeIndent(l, fence.indent))
                    i += 1
                }
                blocks.append(.code(info: fence.info, text: codeLines.joined(separator: "\n")))
                continue
            }
            if let (level, content) = DocsMarkdown.atxHeading(stripped) {
                flushParagraph()
                blocks.append(.heading(level: level, text: content))
                i += 1
                continue
            }
            if !paragraph.isEmpty {
                let t = stripped.trimmingCharacters(in: .whitespaces)
                if !t.isEmpty && t.allSatisfy({ $0 == "=" }) {
                    let text = extractReferenceDefinitions(paragraph.joined(separator: "\n"))
                    paragraph = []
                    if !text.isEmpty { blocks.append(.heading(level: 1, text: text)) }
                    i += 1
                    continue
                }
                if !t.isEmpty && t.allSatisfy({ $0 == "-" }) {
                    let text = extractReferenceDefinitions(paragraph.joined(separator: "\n"))
                    paragraph = []
                    if !text.isEmpty {
                        blocks.append(.heading(level: 2, text: text))
                    } else {
                        blocks.append(.rule)
                    }
                    i += 1
                    continue
                }
            }
            if DocsMarkdown.isThematicBreak(stripped) {
                flushParagraph()
                blocks.append(.rule)
                i += 1
                continue
            }
            if stripped.hasPrefix(">") {
                flushParagraph()
                var quoteLines: [String] = []
                var lastWasParagraph = false
                while i < n {
                    let l = lines[i]
                    let li = DocsMarkdown.indentOf(l)
                    let ls = l.dropFirst(min(li, 3))
                    if li <= 3 && ls.hasPrefix(">") {
                        var content = String(ls.dropFirst())
                        if content.hasPrefix(" ") { content.removeFirst() }
                        quoteLines.append(content)
                        lastWasParagraph = !DocsMarkdown.isBlank(content) && DocsMarkdown.fenceStart(content) == nil && !content.hasPrefix(">") && DocsMarkdown.atxHeading(content.trimmingCharacters(in: .whitespaces)) == nil
                        i += 1
                    } else if lastWasParagraph && !DocsMarkdown.isBlank(l) && !startsBlock(l) {
                        quoteLines.append(l)
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.quote(parseBlocks(quoteLines)))
                continue
            }
            if let marker = DocsMarkdown.listMarker(line), indent <= 3 {
                let canInterrupt = paragraph.isEmpty || (!marker.content.isEmpty && (!marker.ordered || marker.start == 1))
                if canInterrupt && !(DocsMarkdown.isThematicBreak(stripped)) {
                    flushParagraph()
                    let (block, next) = parseList(lines, from: i, first: marker)
                    blocks.append(block)
                    i = next
                    continue
                }
            }
            if let _ = DocsMarkdown.htmlBlockStart(line, canInterrupt: !paragraph.isEmpty) {
                let endMarker = DocsMarkdown.htmlBlockStart(line, canInterrupt: !paragraph.isEmpty) ?? ""
                flushParagraph()
                var htmlLines: [String] = []
                if endMarker.isEmpty {
                    while i < n && !DocsMarkdown.isBlank(lines[i]) {
                        htmlLines.append(lines[i])
                        i += 1
                    }
                } else {
                    while i < n {
                        htmlLines.append(lines[i])
                        let done = lines[i].lowercased().contains(endMarker)
                        i += 1
                        if done { break }
                    }
                }
                blocks.append(.html(htmlLines.joined(separator: "\n")))
                continue
            }
            if line.contains("|"), i + 1 < n, let aligns = DocsMarkdown.tableDelimiter(lines[i + 1]) {
                let header = DocsMarkdown.splitTableRow(line)
                if header.count == aligns.count {
                    flushParagraph()
                    var rows: [[String]] = []
                    i += 2
                    while i < n && !DocsMarkdown.isBlank(lines[i]) && !startsBlock(lines[i]) {
                        var cells = DocsMarkdown.splitTableRow(lines[i])
                        if cells.count < header.count { cells += Array(repeating: "", count: header.count - cells.count) }
                        if cells.count > header.count { cells = Array(cells.prefix(header.count)) }
                        rows.append(cells)
                        i += 1
                    }
                    blocks.append(.table(header: header, aligns: aligns, rows: rows))
                    continue
                }
            }
            paragraph.append(String(line.drop(while: { $0 == " " })))
            i += 1
        }
        flushParagraph()
        return blocks
    }

    func startsBlock(_ line: String) -> Bool {
        let indent = DocsMarkdown.indentOf(line)
        guard indent <= 3 else { return false }
        let s = String(line.dropFirst(indent))
        if s.hasPrefix(">") { return true }
        if DocsMarkdown.atxHeading(s) != nil { return true }
        if DocsMarkdown.fenceStart(line) != nil { return true }
        if DocsMarkdown.isThematicBreak(s) { return true }
        if let m = DocsMarkdown.listMarker(line), !m.content.isEmpty { return true }
        if DocsMarkdown.htmlBlockStart(line, canInterrupt: true) != nil { return true }
        return false
    }

    func parseList(_ lines: [String], from start: Int, first: ListMarker) -> (DocsMDBlock, Int) {
        var items: [DocsMDListItem] = []
        var i = start
        let n = lines.count
        var loose = false
        var marker: ListMarker? = first
        while let m = marker {
            var itemLines: [String] = [m.content]
            let contentIndent = m.contentOffset
            i += 1
            var sawBlank = m.content.isEmpty
            var blankInside = false
            while i < n {
                let l = lines[i]
                if DocsMarkdown.isBlank(l) {
                    if itemLines.count == 1 && itemLines[0].isEmpty && i + 1 < n && DocsMarkdown.isBlank(lines[i + 1]) { break }
                    itemLines.append("")
                    sawBlank = true
                    i += 1
                    continue
                }
                let li = DocsMarkdown.indentOf(l)
                if li >= contentIndent {
                    if sawBlank && itemLines.contains(where: { !$0.isEmpty }) { blankInside = true }
                    sawBlank = false
                    itemLines.append(DocsMarkdown.removeIndent(l, contentIndent))
                    i += 1
                    continue
                }
                if sawBlank { break }
                if !startsBlock(l) && DocsMarkdown.listMarker(l) == nil {
                    itemLines.append(l.trimmingCharacters(in: .whitespaces))
                    i += 1
                    continue
                }
                break
            }
            var trailingBlank = false
            while let last = itemLines.last, last.isEmpty, itemLines.count > 1 {
                itemLines.removeLast()
                trailingBlank = true
            }
            if blankInside { loose = true }
            var task: Bool?
            if let firstLine = itemLines.first {
                let lower = firstLine.lowercased()
                if lower.hasPrefix("[ ] ") || lower == "[ ]" {
                    task = false
                    itemLines[0] = String(firstLine.dropFirst(min(4, firstLine.count)))
                } else if lower.hasPrefix("[x] ") || lower == "[x]" {
                    task = true
                    itemLines[0] = String(firstLine.dropFirst(min(4, firstLine.count)))
                }
            }
            let parsed = parseBlocks(itemLines)
            items.append(DocsMDListItem(blocks: parsed, task: task))
            marker = nil
            if i < n, let next = DocsMarkdown.listMarker(lines[i]), next.ordered == first.ordered, next.bullet == first.bullet, next.markerIndent < contentIndent, !DocsMarkdown.isThematicBreak(lines[i]) {
                if trailingBlank { loose = true }
                marker = next
            }
        }
        return (.list(ordered: first.ordered, start: first.start, tight: !loose, items: items), i)
    }

    func normalizeLabel(_ s: String) -> String {
        DocsHTML.collapseWhitespace(s).trimmingCharacters(in: .whitespaces).lowercased()
    }

    func extractReferenceDefinitions(_ text: String) -> String {
        var rest = Substring(text)
        while rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { break }
            let label = rest[rest.index(after: rest.startIndex)..<close]
            let afterClose = rest.index(after: close)
            guard afterClose < rest.endIndex, rest[afterClose] == ":", !label.isEmpty, !label.hasPrefix("^") else { break }
            var j = rest.index(after: afterClose)
            while j < rest.endIndex, rest[j] == " " || rest[j] == "\t" || rest[j] == "\n" { j = rest.index(after: j) }
            guard j < rest.endIndex else { break }
            var url = ""
            if rest[j] == "<" {
                guard let gt = rest[j...].firstIndex(of: ">") else { break }
                url = String(rest[rest.index(after: j)..<gt])
                j = rest.index(after: gt)
            } else {
                let start = j
                while j < rest.endIndex, !rest[j].isWhitespace { j = rest.index(after: j) }
                url = String(rest[start..<j])
            }
            var title: String?
            var k = j
            while k < rest.endIndex, rest[k] == " " || rest[k] == "\t" || rest[k] == "\n" { k = rest.index(after: k) }
            if k < rest.endIndex, rest[k] == "\"" || rest[k] == "'" || rest[k] == "(" {
                let closeChar: Character = rest[k] == "(" ? ")" : rest[k]
                if let end = rest[rest.index(after: k)...].firstIndex(of: closeChar) {
                    let lineEnd = rest[end...].firstIndex(of: "\n") ?? rest.endIndex
                    if rest[rest.index(after: end)..<lineEnd].trimmingCharacters(in: .whitespaces).isEmpty {
                        title = String(rest[rest.index(after: k)..<end])
                        j = rest.index(after: end)
                    }
                }
            }
            let lineEnd = rest[j...].firstIndex(of: "\n") ?? rest.endIndex
            guard rest[j..<lineEnd].trimmingCharacters(in: .whitespaces).isEmpty else { break }
            let key = normalizeLabel(String(label))
            if refs[key] == nil { refs[key] = DocsMDRef(url: url, title: title) }
            rest = lineEnd < rest.endIndex ? rest[rest.index(after: lineEnd)...] : ""
        }
        return String(rest)
    }

    func render(_ block: DocsMDBlock, tight: Bool) -> String {
        switch block {
        case .heading(let level, let raw):
            let (text, customID) = DocsMarkdown.headingAttributes(raw)
            let inner = inline(text)
            let title = HTMLTextExtractor.plainText(fromHTML: "<body>" + DocsNotes.stripReferences(inner))
            let id = ids.unique(customID ?? (DocsHTML.slug(title).isEmpty ? "section" : DocsHTML.slug(title)))
            return "<h\(level) id=\"\(id)\">\(inner)</h\(level)>"
        case .paragraph(let text):
            let inner = inline(text.trimmingCharacters(in: .whitespaces))
            return tight ? inner : "<p>\(inner)</p>"
        case .code(let info, let text):
            let lang = info.split(separator: " ").first.map(String.init) ?? ""
            let cls = lang.isEmpty ? "" : " class=\"language-\(DocsHTML.escapeAttr(lang))\""
            return "<pre><code\(cls)>\(DocsHTML.escapeText(text))</code></pre>"
        case .html(let raw):
            return raw
        case .quote(let children):
            return "<blockquote>\n" + children.map { render($0, tight: false) }.joined(separator: "\n") + "\n</blockquote>"
        case .rule:
            return "<hr/>"
        case .list(let ordered, let start, let isTight, let items):
            var s = ordered ? (start != 1 ? "<ol start=\"\(start)\">" : "<ol>") : "<ul>"
            for item in items {
                if let task = item.task {
                    s += "<li class=\"rb-task\"><input type=\"checkbox\" disabled\(task ? " checked" : "")/>"
                } else {
                    s += "<li>"
                }
                var parts: [String] = []
                for child in item.blocks {
                    parts.append(render(child, tight: isTight))
                }
                s += parts.joined(separator: isTight ? "\n" : "\n")
                s += "</li>"
            }
            s += ordered ? "</ol>" : "</ul>"
            return s
        case .table(let header, let aligns, let rows):
            func alignAttr(_ i: Int) -> String {
                guard i < aligns.count, let a = aligns[i] else { return "" }
                return " style=\"text-align:\(a)\""
            }
            var s = "<table class=\"rb-table\"><thead><tr>"
            for (i, h) in header.enumerated() { s += "<th\(alignAttr(i))>\(inline(h))</th>" }
            s += "</tr></thead><tbody>"
            for row in rows {
                s += "<tr>"
                for (i, c) in row.enumerated() { s += "<td\(alignAttr(i))>\(inline(c))</td>" }
                s += "</tr>"
            }
            s += "</tbody></table>"
            return s
        }
    }

    func inline(_ text: String) -> String {
        var parser = DocsMDInline(chars: Array(text), refs: refs)
        parser.owner = self
        return parser.run()
    }
}

nonisolated final class DocsMDDelim {
    let char: Character
    let originalCount: Int
    var count: Int
    let canOpen: Bool
    let canClose: Bool
    var openTags = ""
    var closeTags = ""
    var active = true

    init(char: Character, count: Int, canOpen: Bool, canClose: Bool) {
        self.char = char
        self.originalCount = count
        self.count = count
        self.canOpen = canOpen
        self.canClose = canClose
    }
}

nonisolated enum DocsMDNode {
    case text(String)
    case delim(DocsMDDelim)
    case bracket(isImage: Bool, sourceIndex: Int)
}

nonisolated struct DocsMDInline {
    let chars: [Character]
    let refs: [String: DocsMDRef]
    var owner: DocsMarkdown?
    var nodes: [DocsMDNode] = []
    var buffer = ""
    var brackets: [(nodeIndex: Int, isImage: Bool, sourceIndex: Int, active: Bool)] = []

    init(chars: [Character], refs: [String: DocsMDRef]) {
        self.chars = chars
        self.refs = refs
    }

    static func isPunct(_ c: Character) -> Bool {
        c.isPunctuation || c.isSymbol
    }

    static func isASCIIPunct(_ c: Character) -> Bool {
        guard c.isASCII, let v = c.asciiValue else { return false }
        return (v >= 33 && v <= 47) || (v >= 58 && v <= 64) || (v >= 91 && v <= 96) || (v >= 123 && v <= 126)
    }

    mutating func flush() {
        if !buffer.isEmpty {
            nodes.append(.text(buffer))
            buffer = ""
        }
    }

    mutating func run() -> String {
        var i = 0
        let n = chars.count
        while i < n {
            let c = chars[i]
            switch c {
            case "\\":
                if i + 1 < n, DocsMDInline.isASCIIPunct(chars[i + 1]) {
                    buffer += DocsHTML.escapeText(String(chars[i + 1]))
                    i += 2
                } else if i + 1 < n, chars[i + 1] == "\n" {
                    buffer += "<br/>\n"
                    i += 2
                } else {
                    buffer += "\\"
                    i += 1
                }
            case "`":
                var run = 0
                while i + run < n && chars[i + run] == "`" { run += 1 }
                if let end = findBacktickClose(from: i + run, length: run) {
                    var content = String(chars[(i + run)..<end]).replacingOccurrences(of: "\n", with: " ")
                    if content.count >= 2, content.hasPrefix(" "), content.hasSuffix(" "), !content.allSatisfy({ $0 == " " }) {
                        content = String(content.dropFirst().dropLast())
                    }
                    buffer += "<code>\(DocsHTML.escapeText(content))</code>"
                    i = end + run
                } else {
                    buffer += String(repeating: "`", count: run)
                    i += run
                }
            case "*", "_", "~":
                var run = 0
                while i + run < n && chars[i + run] == c { run += 1 }
                let prev: Character = i > 0 ? chars[i - 1] : " "
                let next: Character = i + run < n ? chars[i + run] : " "
                let nextWS = next.isWhitespace, prevWS = prev.isWhitespace
                let nextP = DocsMDInline.isPunct(next), prevP = DocsMDInline.isPunct(prev)
                let left = !nextWS && (!nextP || prevWS || prevP)
                let right = !prevWS && (!prevP || nextWS || nextP)
                var canOpen = left, canClose = right
                if c == "_" {
                    canOpen = left && (!right || prevP)
                    canClose = right && (!left || nextP)
                }
                if c == "~" && run > 2 {
                    buffer += String(repeating: "~", count: run)
                } else {
                    flush()
                    nodes.append(.delim(DocsMDDelim(char: c, count: run, canOpen: canOpen, canClose: canClose)))
                }
                i += run
            case "!" where i + 1 < n && chars[i + 1] == "[":
                flush()
                nodes.append(.bracket(isImage: true, sourceIndex: i + 2))
                brackets.append((nodes.count - 1, true, i + 2, true))
                i += 2
            case "[":
                if i + 2 < n, chars[i + 1] == "^", let owner, let close = chars[(i + 2)...].firstIndex(of: "]"), close > i + 2, close - i < 100,
                   let reference = owner.footnoteReference(String(chars[(i + 2)..<close])) {
                    buffer += reference
                    i = close + 1
                    continue
                }
                flush()
                nodes.append(.bracket(isImage: false, sourceIndex: i + 1))
                brackets.append((nodes.count - 1, false, i + 1, true))
                i += 1
            case "]":
                i = closeBracket(at: i)
            case "<":
                if let (html, next) = autolinkOrHTML(at: i) {
                    buffer += html
                    i = next
                } else {
                    buffer += "&lt;"
                    i += 1
                }
            case "&":
                if let end = entityEnd(at: i) {
                    buffer += String(chars[i..<end])
                    i = end
                } else {
                    buffer += "&amp;"
                    i += 1
                }
            case "\n":
                var trailing = 0
                while buffer.hasSuffix(" ") {
                    buffer.removeLast()
                    trailing += 1
                }
                buffer += trailing >= 2 ? "<br/>\n" : "\n"
                i += 1
                while i < n && chars[i] == " " { i += 1 }
            case "h", "w", "H", "W":
                if let (html, next) = bareAutolink(at: i) {
                    buffer += html
                    i = next
                } else {
                    buffer.append(c)
                    i += 1
                }
            case ">":
                buffer += "&gt;"
                i += 1
            default:
                buffer.append(c)
                i += 1
            }
        }
        flush()
        processEmphasis(bottom: 0)
        return render(nodes)
    }

    func findBacktickClose(from start: Int, length: Int) -> Int? {
        var j = start
        let n = chars.count
        while j < n {
            if chars[j] == "`" {
                var run = 0
                while j + run < n && chars[j + run] == "`" { run += 1 }
                if run == length { return j }
                j += run
            } else {
                j += 1
            }
        }
        return nil
    }

    func entityEnd(at i: Int) -> Int? {
        var j = i + 1
        let n = chars.count
        var len = 0
        while j < n && len < 32 {
            let c = chars[j]
            if c == ";" { return len > 0 ? j + 1 : nil }
            if !(c.isLetter || c.isNumber || c == "#") { return nil }
            j += 1
            len += 1
        }
        return nil
    }

    func autolinkOrHTML(at i: Int) -> (String, Int)? {
        let n = chars.count
        guard let close = chars[i...].firstIndex(of: ">") else { return nil }
        let inner = String(chars[(i + 1)..<close])
        if !inner.contains(" ") && !inner.contains("<") && !inner.isEmpty {
            if let colon = inner.firstIndex(of: ":"), inner.distance(from: inner.startIndex, to: colon) >= 2,
               inner[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "." || $0 == "-" }) {
                let lower = inner.lowercased()
                if lower.hasPrefix("javascript:") { return (DocsHTML.escapeText("<" + inner + ">"), close + 1) }
                return ("<a href=\"\(DocsHTML.escapeAttr(inner))\">\(DocsHTML.escapeText(inner))</a>", close + 1)
            }
            if inner.contains("@"), inner.range(of: "^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)*$", options: .regularExpression) != nil {
                return ("<a href=\"mailto:\(DocsHTML.escapeAttr(inner))\">\(DocsHTML.escapeText(inner))</a>", close + 1)
            }
        }
        if inner.hasPrefix("!--") {
            let s = String(chars[i...])
            if let end = s.range(of: "-->") {
                let length = s.distance(from: s.startIndex, to: end.upperBound)
                return (String(s[..<end.upperBound]), min(n, i + length))
            }
            return nil
        }
        let candidate = "<" + inner + ">"
        if candidate.range(of: "^</?[A-Za-z][A-Za-z0-9-]*(\\s+[A-Za-z_:][A-Za-z0-9_.:-]*(\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s\"'=<>`]+))?)*\\s*/?>$", options: .regularExpression) != nil {
            return (candidate, close + 1)
        }
        return nil
    }

    func bareAutolink(at i: Int) -> (String, Int)? {
        if i > 0 {
            let p = chars[i - 1]
            if p.isLetter || p.isNumber || p == "/" || p == "\"" || p == "'" || p == "=" { return nil }
        }
        let n = chars.count
        let probe = String(chars[i..<min(n, i + 8)]).lowercased()
        let isWWW = probe.hasPrefix("www.")
        guard probe.hasPrefix("http://") || probe.hasPrefix("https://") || isWWW else { return nil }
        var j = i
        while j < n && !chars[j].isWhitespace && chars[j] != "<" { j += 1 }
        while j > i, let last = Optional(chars[j - 1]), "?!.,:*_~'\";".contains(last) { j -= 1 }
        if j > i && chars[j - 1] == ")" {
            let s = chars[i..<j]
            let opens = s.filter { $0 == "(" }.count, closes = s.filter { $0 == ")" }.count
            if closes > opens { j -= 1 }
        }
        let url = String(chars[i..<j])
        guard url.count > (isWWW ? 4 : 8) else { return nil }
        let href = isWWW ? "http://" + url : url
        return ("<a href=\"\(DocsHTML.escapeAttr(href))\">\(DocsHTML.escapeText(url))</a>", j)
    }

    mutating func closeBracket(at i: Int) -> Int {
        guard let openerPos = brackets.indices.last else {
            buffer += "]"
            return i + 1
        }
        let opener = brackets[openerPos]
        if !opener.active {
            brackets.remove(at: openerPos)
            buffer += "]"
            return i + 1
        }
        let n = chars.count
        var dest: String?
        var title: String?
        var next = i + 1
        if i + 1 < n && chars[i + 1] == "(" {
            if let parsed = parseInlineLink(from: i + 2) {
                dest = parsed.dest
                title = parsed.title
                next = parsed.end
            }
        }
        if dest == nil {
            var label: String?
            var afterRef = i + 1
            if i + 1 < n && chars[i + 1] == "[" {
                if let close = chars[(i + 2)...].firstIndex(of: "]") {
                    let l = String(chars[(i + 2)..<close])
                    label = l.isEmpty ? String(chars[opener.sourceIndex..<i]) : l
                    afterRef = close + 1
                }
            } else {
                label = String(chars[opener.sourceIndex..<i])
            }
            if let label, let ref = refs[DocsHTML.collapseWhitespace(label).trimmingCharacters(in: .whitespaces).lowercased()] {
                dest = ref.url
                title = ref.title
                next = afterRef
            }
        }
        guard let destination = dest else {
            brackets.remove(at: openerPos)
            buffer += "]"
            return i + 1
        }
        flush()
        processEmphasis(bottom: opener.nodeIndex + 1)
        let inner = Array(nodes[(opener.nodeIndex + 1)...])
        let innerHTML = render(inner)
        nodes.removeSubrange(opener.nodeIndex...)
        brackets.removeSubrange(openerPos...)
        let safeDest = destination.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("javascript:") ? "#" : destination
        let titleAttr = title.map { " title=\"\(DocsHTML.escapeAttr(HTMLTextExtractor.decodeEntities($0)))\"" } ?? ""
        if opener.isImage {
            let alt = HTMLTextExtractor.plainText(fromHTML: "<body>" + innerHTML)
            nodes.append(.text("<img src=\"\(DocsHTML.escapeAttr(safeDest))\" alt=\"\(DocsHTML.escapeAttr(alt))\"\(titleAttr)/>"))
        } else {
            nodes.append(.text("<a href=\"\(DocsHTML.escapeAttr(safeDest))\"\(titleAttr)>\(innerHTML)</a>"))
            for k in brackets.indices where !brackets[k].isImage { brackets[k].active = false }
        }
        return next
    }

    func parseInlineLink(from start: Int) -> (dest: String, title: String?, end: Int)? {
        let n = chars.count
        var j = start
        while j < n && chars[j].isWhitespace { j += 1 }
        var dest = ""
        if j < n && chars[j] == "<" {
            j += 1
            while j < n && chars[j] != ">" && chars[j] != "\n" {
                if chars[j] == "\\" && j + 1 < n { j += 1 }
                dest.append(chars[j])
                j += 1
            }
            guard j < n && chars[j] == ">" else { return nil }
            j += 1
        } else {
            var depth = 0
            while j < n && !chars[j].isWhitespace {
                let c = chars[j]
                if c == "\\" && j + 1 < n && DocsMDInline.isASCIIPunct(chars[j + 1]) {
                    dest.append(chars[j + 1])
                    j += 2
                    continue
                }
                if c == "(" { depth += 1 }
                if c == ")" {
                    if depth == 0 { break }
                    depth -= 1
                }
                dest.append(c)
                j += 1
            }
        }
        while j < n && chars[j].isWhitespace { j += 1 }
        var title: String?
        if j < n && (chars[j] == "\"" || chars[j] == "'" || chars[j] == "(") {
            let closeChar: Character = chars[j] == "(" ? ")" : chars[j]
            var k = j + 1
            var t = ""
            while k < n && chars[k] != closeChar {
                if chars[k] == "\\" && k + 1 < n { k += 1 }
                t.append(chars[k])
                k += 1
            }
            guard k < n else { return nil }
            title = t
            j = k + 1
            while j < n && chars[j].isWhitespace { j += 1 }
        }
        guard j < n && chars[j] == ")" else { return nil }
        return (HTMLTextExtractor.decodeEntities(dest), title, j + 1)
    }

    mutating func processEmphasis(bottom: Int) {
        var closerIndex = bottom
        while closerIndex < nodes.count {
            guard case .delim(let closer) = nodes[closerIndex], closer.canClose, closer.active, closer.count > 0 else {
                closerIndex += 1
                continue
            }
            var matched = false
            var k = closerIndex - 1
            while k >= bottom {
                if case .delim(let opener) = nodes[k], opener.char == closer.char, opener.canOpen, opener.active, opener.count > 0 {
                    var ok = true
                    if closer.char != "~" && (opener.canClose || closer.canOpen) {
                        if (opener.originalCount + closer.originalCount) % 3 == 0 && !(opener.originalCount % 3 == 0 && closer.originalCount % 3 == 0) {
                            ok = false
                        }
                    }
                    if closer.char == "~" && opener.count != closer.count { ok = false }
                    if ok {
                        let use: Int
                        let tag: String
                        if closer.char == "~" {
                            use = closer.count
                            tag = "del"
                        } else {
                            use = (opener.count >= 2 && closer.count >= 2) ? 2 : 1
                            tag = use == 2 ? "strong" : "em"
                        }
                        opener.count -= use
                        closer.count -= use
                        opener.openTags = "<\(tag)>" + opener.openTags
                        closer.closeTags += "</\(tag)>"
                        var m = k + 1
                        while m < closerIndex {
                            if case .delim(let d) = nodes[m] { d.active = false }
                            m += 1
                        }
                        matched = true
                        break
                    }
                }
                k -= 1
            }
            if !matched || closer.count == 0 {
                closerIndex += 1
            }
        }
    }

    func render(_ list: [DocsMDNode]) -> String {
        var out = ""
        for node in list {
            switch node {
            case .text(let s):
                out += s
            case .delim(let d):
                out += d.closeTags
                out += String(repeating: d.char, count: d.count)
                out += d.openTags
            case .bracket(let isImage, _):
                out += isImage ? "![" : "["
            }
        }
        return out
    }
}
