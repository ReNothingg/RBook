import Foundation

nonisolated struct BooksFB2Chapter: Sendable {
    var title: String?
    var html: String
}

nonisolated struct BooksFB2TOCItem: Sendable {
    var title: String
    var level: Int
    var chapter: Int
    var fragment: String?
}

nonisolated enum BooksFB2Converter {
    enum Mode {
        case metadata
        case full
    }

    static let notesChapterMarker = -1
    static let chapterSplitUnits = 200_000
    static let paragraphSplitUnits = 600_000
    static let escapeSet = CharacterSet(charactersIn: "&<>")
    static let textSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{00A0}")).inverted

    static func run(_ xml: Data, mode: Mode) -> BooksFB2Builder {
        let builder = BooksFB2Builder(mode: mode)
        let parser = XMLParser(data: xml)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        let ok = parser.parse()
        builder.parseSucceeded = ok || builder.aborted
        builder.finishParsing()
        return builder
    }

    static func makeDocument(from raw: Data) throws -> ReflowableDocument {
        let xml = BooksTextEncoding.utf8XMLData(raw)
        var builder = run(xml, mode: .full)
        if !builder.parseSucceeded {
            let retry = run(BooksXML.sanitize(xml), mode: .full)
            if retry.contentSize >= builder.contentSize { builder = retry }
        }
        return try builder.makeDocument()
    }

    static func hrefForChapter(_ index: Int, notesIndex: Int?) -> String {
        if let notesIndex, index == notesIndex { return "notes.html" }
        return "chapter-\(index).html"
    }

    static let extraCSS = """
    .fb2-body-title { text-align: center; margin: 2em 0 1.5em; text-indent: 0; }
    .fb2-body-title h1 { margin: 0; }
    .fb2-title { text-align: center; text-indent: 0; hyphens: manual; -webkit-hyphens: manual; margin: 1.2em 0 0.8em; line-height: 1.25; }
    h1.fb2-title { font-size: 1.5em; }
    h2.fb2-title { font-size: 1.35em; }
    h3.fb2-title { font-size: 1.2em; }
    h4.fb2-title { font-size: 1.1em; }
    h5.fb2-title, h6.fb2-title { font-size: 1em; }
    .fb2-subtitle { text-align: center; text-indent: 0; font-weight: bold; margin: 1em 0 0.6em; }
    .fb2-epigraph { margin: 1em 0 1.2em 30%; padding: 0; font-style: italic; text-align: left; }
    .fb2-epigraph p { text-indent: 0; margin: 0.2em 0; }
    .fb2-epigraph .fb2-text-author { font-style: normal; }
    .fb2-text-author { text-align: right; text-indent: 0; font-weight: bold; margin: 0.3em 0 0.8em; }
    .fb2-cite { margin: 1em 1.5em; padding: 0 0 0 0.8em; border-left: 0.15em solid color-mix(in srgb, currentColor 35%, transparent); }
    .fb2-cite p { text-indent: 0; }
    .fb2-poem { margin: 1em 0 1em 8%; text-align: left; }
    .fb2-poem-title { font-weight: bold; text-indent: 0; margin: 0.5em 0; }
    .fb2-poem-title p { text-indent: 0; margin: 0; }
    .fb2-stanza { margin: 0.8em 0; }
    .fb2-v { text-indent: -1.5em; padding-left: 1.5em; margin: 0; text-align: left; }
    .fb2-date { text-align: right; text-indent: 0; font-style: italic; margin: 0.5em 0; }
    .fb2-annotation { font-style: italic; margin: 1em 0; }
    .fb2-annotation p { text-indent: 0; }
    .fb2-empty-line { height: 1em; margin: 0; }
    .fb2-image { text-align: center; text-indent: 0; margin: 1em 0; }
    .fb2-image img { max-width: 100%; max-height: 95vh; height: auto; object-fit: contain; }
    .fb2-inline-image { max-width: 100%; height: auto; vertical-align: middle; }
    .fb2-noteref { vertical-align: super; font-size: 0.7em; line-height: 0; text-decoration: none; padding: 0 0.1em; }
    .fb2-notes-title { text-align: center; text-indent: 0; font-size: 1.4em; margin: 1em 0; }
    .fb2-note { display: block; margin: 0 0 1em; }
    .fb2-note p { text-indent: 0; }
    .fb2-note-title { font-weight: bold; text-indent: 0; margin: 0.8em 0 0.2em; }
    .fb2-backlink { text-decoration: none; }
    .fb2-table { border-collapse: collapse; margin: 1em auto; max-width: 100%; text-indent: 0; }
    .fb2-table td, .fb2-table th { border: 0.06em solid color-mix(in srgb, currentColor 30%, transparent); padding: 0.25em 0.5em; vertical-align: top; text-indent: 0; }
    .fb2-table th { font-weight: bold; }
    .fb2-section-anchor { display: inline; }
    code { font-family: ui-monospace, Menlo, monospace; font-size: 0.9em; }
    """
}

nonisolated final class BooksFB2Builder: NSObject, XMLParserDelegate {
    private enum CaptureTarget {
        case bookTitle
        case authorPart(String)
        case genre
        case language
        case keywords
        case date
        case publisher
        case year
        case isbn
    }

    private enum BodyKind {
        case main
        case notes
    }

    private enum HeadingKind {
        case section(level: Int, anchor: String)
        case bodyTitle
        case notesTitle
        case noteTitle
        case nested
    }

    private struct HeadingState {
        var close: String
        var kind: HeadingKind
        var text: String
        var paragraphs: Int
    }

    private enum Closer {
        case none
        case tag(String)
        case inline(String)
        case block(String)
        case heading
        case section
        case noteSection
        case body
        case binary
        case notesBodyWrapper
    }

    let mode: BooksFB2Converter.Mode
    var parseSucceeded = false
    private(set) var aborted = false
    private(set) var descriptionCompleted = false

    private(set) var metadata = BookMetadata()
    private(set) var coverID: String?
    private var stack: [String] = []
    private var inDescription = false
    private var descriptionSection: String?
    private var capture: CaptureTarget?
    private var captureText = ""
    private var authorParts: [String: String] = [:]
    private var inAuthor = false
    private var authors: [String] = []
    private var genres: [String] = []
    private var keywordList: [String] = []
    private var inAnnotation = false
    private var annotationText = ""
    private var titleInfoDate: String?
    private var publishYear: String?
    private var publishSeries: String?
    private var publishSeriesIndex: Double?
    private var isbn: String?

    private var closers: [Closer] = []
    private var bodyKind: BodyKind?
    private var bodyCount = 0
    private var sectionDepth = 0
    private var blockDepth = 0
    private var inlineDepth = 0
    private var chapters: [BooksFB2Chapter] = []
    private var html = NSMutableString()
    private var currentTitle: String?
    private var currentHasContent = false
    private var topLevelTitle: String?
    private var notesHTML = NSMutableString()
    private var notesTitle: String?
    private var notesHasContent = false
    private var tocItems: [BooksFB2TOCItem] = []
    private var idChapter: [String: Int] = [:]
    private var linkTargets: [String] = []
    private var linkIsNote: [Bool] = []
    private var firstReference: Set<String> = []
    private var pendingAnchor: String?
    private var pendingAnchorExplicit = false
    private var sectionCounter = 0
    private var heading: HeadingState?
    private var currentNoteID: String?
    private var binaries: [String: Data] = [:]
    private var binaryTypes: [String: String] = [:]
    private var binaryID: String?
    private var binaryType: String?
    private var binaryBuffer = ""

    init(mode: BooksFB2Converter.Mode) {
        self.mode = mode
    }

    var contentSize: Int {
        chapters.reduce(0) { $0 + ($1.html as NSString).length } + html.length + notesHTML.length
    }

    private static func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") { return String(name[name.index(after: colon)...]).lowercased() }
        return name.lowercased()
    }

    private static func attribute(_ attributes: [String: String], _ key: String) -> String? {
        if let v = attributes[key] { return v }
        for (k, v) in attributes where localName(k) == key { return v }
        return nil
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = BooksFB2Builder.localName(elementName)
        let parent = stack.last
        stack.append(name)
        if inDescription {
            descriptionStart(name, parent: parent, attributes: attributeDict)
            return
        }
        if name == "description" && !descriptionCompleted && bodyKind == nil {
            inDescription = true
            return
        }
        guard mode == .full else { return }
        if name == "binary" {
            binaryID = BooksFB2Builder.attribute(attributeDict, "id")
            binaryType = BooksFB2Builder.attribute(attributeDict, "content-type")
            binaryBuffer = ""
            closers.append(.binary)
            return
        }
        if name == "body" && bodyKind == nil {
            startBody(attributeDict)
            return
        }
        guard bodyKind != nil else {
            closers.append(.none)
            return
        }
        contentStart(name, parent: parent, attributes: attributeDict)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = BooksFB2Builder.localName(elementName)
        if !stack.isEmpty { stack.removeLast() }
        if inDescription {
            if name == "description" {
                finishDescription()
                if mode == .metadata {
                    aborted = true
                    parser.abortParsing()
                }
                return
            }
            descriptionEnd(name)
            return
        }
        guard mode == .full, let closer = closers.popLast() else { return }
        switch closer {
        case .none:
            break
        case .tag(let t):
            emit(t)
        case .inline(let t):
            emit(t)
            inlineDepth = max(0, inlineDepth - 1)
        case .block(let t):
            emit(t)
            blockDepth = max(0, blockDepth - 1)
        case .heading:
            endHeading()
        case .section:
            if pendingAnchorExplicit, let anchor = pendingAnchor {
                emit("<span id=\"\(BooksText.escape(anchor))\" class=\"fb2-section-anchor\"></span>")
            }
            pendingAnchor = nil
            pendingAnchorExplicit = false
            sectionDepth = max(0, sectionDepth - 1)
        case .noteSection:
            emit("</aside>")
            currentNoteID = nil
            sectionDepth = max(0, sectionDepth - 1)
        case .notesBodyWrapper:
            emit("</section>")
            bodyKind = nil
        case .body:
            closeChapter()
            bodyKind = nil
        case .binary:
            finishBinary()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if binaryID != nil {
            binaryBuffer += string
            return
        }
        if inDescription {
            if capture != nil { captureText += string }
            if inAnnotation { annotationText += string }
            return
        }
        guard mode == .full, bodyKind != nil else { return }
        let ns = string as NSString
        let needsEscape = ns.rangeOfCharacter(from: BooksFB2Converter.escapeSet).location != NSNotFound
        emit(needsEscape ? BooksText.escape(string) : string)
        if heading != nil { heading?.text += string }
        if !currentContentMarked, ns.rangeOfCharacter(from: BooksFB2Converter.textSet).location != NSNotFound { markContent() }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
    }

    func finishParsing() {
        if inDescription { finishDescription() }
    }

    private var currentContentMarked: Bool {
        bodyKind == .notes ? notesHasContent : currentHasContent
    }

    private func descriptionStart(_ name: String, parent: String?, attributes: [String: String]) {
        if parent == "description" {
            descriptionSection = name
            return
        }
        let section = descriptionSection
        if section == "title-info" {
            switch name {
            case "book-title" where parent == "title-info":
                beginCapture(.bookTitle)
            case "author" where parent == "title-info":
                inAuthor = true
                authorParts = [:]
            case "first-name", "middle-name", "last-name", "nickname":
                if inAuthor && parent == "author" { beginCapture(.authorPart(name)) }
            case "genre" where parent == "title-info":
                beginCapture(.genre)
            case "sequence" where parent == "title-info":
                if metadata.series == nil, let n = BooksText.nonEmpty(BooksFB2Builder.attribute(attributes, "name")) {
                    metadata.series = n
                    metadata.seriesIndex = BooksText.number(from: BooksFB2Builder.attribute(attributes, "number"))
                }
            case "lang" where parent == "title-info":
                beginCapture(.language)
            case "keywords" where parent == "title-info":
                beginCapture(.keywords)
            case "date" where parent == "title-info":
                if let v = BooksFB2Builder.attribute(attributes, "value") { titleInfoDate = v }
                beginCapture(.date)
            case "annotation" where parent == "title-info":
                inAnnotation = true
                annotationText = ""
            case "image" where parent == "coverpage":
                if coverID == nil, let href = BooksFB2Builder.attribute(attributes, "href") {
                    let id = href.hasPrefix("#") ? String(href.dropFirst()) : href
                    if !id.isEmpty { coverID = id }
                }
            case "empty-line":
                if inAnnotation { annotationText += "\n" }
            default:
                break
            }
        } else if section == "publish-info" {
            switch name {
            case "publisher": beginCapture(.publisher)
            case "year": beginCapture(.year)
            case "isbn": beginCapture(.isbn)
            case "sequence":
                if publishSeries == nil, let n = BooksText.nonEmpty(BooksFB2Builder.attribute(attributes, "name")) {
                    publishSeries = n
                    publishSeriesIndex = BooksText.number(from: BooksFB2Builder.attribute(attributes, "number"))
                }
            default: break
            }
        }
    }

    private func beginCapture(_ target: CaptureTarget) {
        capture = target
        captureText = ""
    }

    private func descriptionEnd(_ name: String) {
        if let target = capture {
            var matches = false
            switch target {
            case .bookTitle: matches = name == "book-title"
            case .authorPart(let part): matches = name == part
            case .genre: matches = name == "genre"
            case .language: matches = name == "lang"
            case .keywords: matches = name == "keywords"
            case .date: matches = name == "date"
            case .publisher: matches = name == "publisher"
            case .year: matches = name == "year"
            case .isbn: matches = name == "isbn"
            }
            if matches {
                let value = BooksText.collapse(captureText)
                switch target {
                case .bookTitle: if !value.isEmpty, metadata.title == nil { metadata.title = value }
                case .authorPart(let part): if !value.isEmpty { authorParts[part] = value }
                case .genre: if !value.isEmpty { genres.append(BooksFB2Genres.displayName(for: value)) }
                case .language: if !value.isEmpty, metadata.language == nil { metadata.language = value }
                case .keywords: keywordList.append(contentsOf: BooksText.splitList(value))
                case .date: if titleInfoDate == nil, !value.isEmpty { titleInfoDate = value }
                case .publisher: if !value.isEmpty, metadata.publisher == nil { metadata.publisher = value }
                case .year: if publishYear == nil { publishYear = BooksText.year(from: value) }
                case .isbn: if isbn == nil, !value.isEmpty { isbn = BooksText.normalizedISBN(value) ?? value }
                }
                capture = nil
                captureText = ""
            }
        }
        switch name {
        case "author" where inAuthor:
            inAuthor = false
            let full = ["first-name", "middle-name", "last-name"].compactMap { authorParts[$0] }.joined(separator: " ")
            let composed = BooksText.collapse(full)
            if !composed.isEmpty {
                authors.append(composed)
            } else if let nick = authorParts["nickname"], !nick.isEmpty {
                authors.append(nick)
            }
        case "annotation" where inAnnotation && descriptionSection == "title-info" && stack.last == "title-info":
            inAnnotation = false
        case "p", "v", "subtitle", "text-author":
            if inAnnotation { annotationText += "\n\n" }
        case "title-info", "publish-info", "document-info", "src-title-info", "custom-info":
            if stack.last == "description" { descriptionSection = nil }
        default:
            break
        }
    }

    private func finishDescription() {
        inDescription = false
        descriptionCompleted = true
        descriptionSection = nil
        capture = nil
        metadata.authors = BooksText.uniqueOrdered(authors)
        metadata.genres = BooksText.uniqueOrdered(genres + keywordList)
        let summary = annotationText
            .components(separatedBy: "\n")
            .map { BooksText.collapse($0) }
            .reduce(into: [String]()) { result, line in
                if line.isEmpty {
                    if let last = result.last, !last.isEmpty { result.append("") }
                } else {
                    result.append(line)
                }
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n\n+", with: "\n\n", options: .regularExpression)
        metadata.summary = summary.isEmpty ? nil : summary
        metadata.year = publishYear ?? BooksText.year(from: titleInfoDate)
        metadata.identifier = isbn
        if metadata.series == nil, let s = publishSeries {
            metadata.series = s
            metadata.seriesIndex = publishSeriesIndex
        }
    }

    private func emit(_ s: String) {
        if bodyKind == .notes {
            notesHTML.append(s)
        } else {
            html.append(s)
        }
    }

    private func markContent() {
        if bodyKind == .notes {
            notesHasContent = true
        } else {
            currentHasContent = true
        }
    }

    private var currentChapterIndex: Int {
        bodyKind == .notes ? BooksFB2Converter.notesChapterMarker : chapters.count
    }

    private func register(_ id: String) {
        guard !id.isEmpty, idChapter[id] == nil else { return }
        idChapter[id] = currentChapterIndex
    }

    private func idAttribute(_ attributes: [String: String]) -> String {
        guard let id = BooksFB2Builder.attribute(attributes, "id"), !id.isEmpty else { return "" }
        register(id)
        return " id=\"\(BooksText.escape(id))\""
    }

    private func flushPendingAnchor() {
        guard let anchor = pendingAnchor else { return }
        if pendingAnchorExplicit {
            emit("<span id=\"\(BooksText.escape(anchor))\" class=\"fb2-section-anchor\"></span>")
        }
        pendingAnchor = nil
        pendingAnchorExplicit = false
    }

    private func closeChapter() {
        guard bodyKind != .notes else { return }
        if currentHasContent {
            chapters.append(BooksFB2Chapter(title: currentTitle ?? topLevelTitle, html: html as String))
        }
        html = NSMutableString()
        currentTitle = nil
        currentHasContent = false
    }

    private func startBody(_ attributes: [String: String]) {
        bodyCount += 1
        let name = BooksFB2Builder.attribute(attributes, "name")?.lowercased()
        let notesNames: Set<String> = ["notes", "comments", "footnotes", "endnotes", "note"]
        let isNotes = (name.map { notesNames.contains($0) } ?? false) || (bodyCount > 1 && name != nil && !(name?.isEmpty ?? true))
        sectionDepth = 0
        blockDepth = 0
        inlineDepth = 0
        pendingAnchor = nil
        pendingAnchorExplicit = false
        if isNotes {
            bodyKind = .notes
            emit("<section class=\"fb2-notes-body\">")
            closers.append(.notesBodyWrapper)
        } else {
            bodyKind = .main
            if bodyCount > 1 { closeChapter() }
            topLevelTitle = nil
            closers.append(.body)
        }
    }

    private func contentStart(_ name: String, parent: String?, attributes: [String: String]) {
        switch name {
        case "section":
            startSection(attributes)
        case "title":
            startTitle(parent: parent)
        case "p":
            if heading != nil && parent == "title" {
                if var h = heading {
                    if h.paragraphs > 0 {
                        emit("<br/>")
                        let trimmed = h.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let last = trimmed.last, ".!?:;…".contains(last) {
                            h.text = trimmed + " "
                        } else if !trimmed.isEmpty {
                            h.text = trimmed + ". "
                        }
                    }
                    h.paragraphs += 1
                    heading = h
                }
                closers.append(.none)
                return
            }
            if bodyKind == .main && blockDepth == 0 && heading == nil && html.length >= BooksFB2Converter.paragraphSplitUnits {
                closeChapter()
            }
            flushPendingAnchor()
            let id = idAttribute(attributes)
            emit("<p\(id)>")
            inlineDepth += 1
            closers.append(.inline("</p>"))
        case "v":
            openInlineBlock("p", cssClass: "fb2-v", attributes: attributes)
        case "subtitle":
            openInlineBlock("p", cssClass: "fb2-subtitle", attributes: attributes)
        case "text-author":
            openInlineBlock("p", cssClass: "fb2-text-author", attributes: attributes)
        case "date":
            openInlineBlock("p", cssClass: "fb2-date", attributes: attributes)
        case "epigraph":
            openBlock("blockquote", cssClass: "fb2-epigraph", attributes: attributes)
        case "cite":
            openBlock("blockquote", cssClass: "fb2-cite", attributes: attributes)
        case "poem":
            openBlock("div", cssClass: "fb2-poem", attributes: attributes)
        case "stanza":
            flushPendingAnchor()
            emit("<div class=\"fb2-stanza\"\(idAttribute(attributes))>")
            closers.append(.tag("</div>"))
        case "annotation":
            openBlock("div", cssClass: "fb2-annotation", attributes: attributes)
        case "empty-line":
            if heading != nil {
                emit("<br/>")
            } else {
                flushPendingAnchor()
                emit("<div class=\"fb2-empty-line\"></div>")
            }
            closers.append(.none)
        case "image":
            emitImage(attributes)
            closers.append(.none)
        case "a":
            startLink(attributes)
        case "emphasis":
            emit("<em>")
            closers.append(.tag("</em>"))
        case "strong":
            emit("<strong>")
            closers.append(.tag("</strong>"))
        case "strikethrough":
            emit("<del>")
            closers.append(.tag("</del>"))
        case "sub":
            emit("<sub>")
            closers.append(.tag("</sub>"))
        case "sup":
            emit("<sup>")
            closers.append(.tag("</sup>"))
        case "code":
            emit("<code>")
            closers.append(.tag("</code>"))
        case "style":
            emit("<span class=\"fb2-style\">")
            closers.append(.tag("</span>"))
        case "table":
            flushPendingAnchor()
            emit("<table class=\"fb2-table\"\(idAttribute(attributes))>")
            blockDepth += 1
            markContent()
            closers.append(.block("</table>"))
        case "tr":
            emit("<tr>")
            closers.append(.tag("</tr>"))
        case "td", "th":
            var attrs = idAttribute(attributes)
            for key in ["colspan", "rowspan"] {
                if let v = BooksFB2Builder.attribute(attributes, key), let n = Int(v.trimmingCharacters(in: .whitespaces)), n > 1 {
                    attrs += " \(key)=\"\(n)\""
                }
            }
            var styles: [String] = []
            if let align = BooksFB2Builder.attribute(attributes, "align")?.lowercased(), ["left", "right", "center", "justify"].contains(align) {
                styles.append("text-align: \(align)")
            }
            if let valign = BooksFB2Builder.attribute(attributes, "valign")?.lowercased(), ["top", "middle", "bottom", "baseline"].contains(valign) {
                styles.append("vertical-align: \(valign)")
            }
            if !styles.isEmpty { attrs += " style=\"\(styles.joined(separator: "; "))\"" }
            emit("<\(name)\(attrs)>")
            inlineDepth += 1
            closers.append(.inline("</\(name)>"))
        default:
            closers.append(.none)
        }
    }

    private func openInlineBlock(_ tag: String, cssClass: String, attributes: [String: String]) {
        if bodyKind == .main && blockDepth == 0 && heading == nil && html.length >= BooksFB2Converter.paragraphSplitUnits {
            closeChapter()
        }
        flushPendingAnchor()
        emit("<\(tag) class=\"\(cssClass)\"\(idAttribute(attributes))>")
        inlineDepth += 1
        closers.append(.inline("</\(tag)>"))
    }

    private func openBlock(_ tag: String, cssClass: String, attributes: [String: String]) {
        flushPendingAnchor()
        emit("<\(tag) class=\"\(cssClass)\"\(idAttribute(attributes))>")
        blockDepth += 1
        closers.append(.block("</\(tag)>"))
    }

    private func startSection(_ attributes: [String: String]) {
        sectionDepth += 1
        sectionCounter += 1
        let explicit = BooksFB2Builder.attribute(attributes, "id").flatMap { $0.isEmpty ? nil : $0 }
        if bodyKind == .notes {
            if sectionDepth == 1 {
                flushPendingAnchor()
                let id = explicit ?? "fb2-note-\(sectionCounter)"
                register(id)
                currentNoteID = id
                emit("<aside id=\"\(BooksText.escape(id))\" class=\"fb2-note\" epub:type=\"footnote\" role=\"doc-footnote\">")
                markContent()
                closers.append(.noteSection)
                return
            }
        } else {
            if sectionDepth == 1 {
                closeChapter()
                topLevelTitle = nil
            } else if blockDepth == 0 && html.length >= BooksFB2Converter.chapterSplitUnits {
                closeChapter()
            }
        }
        flushPendingAnchor()
        pendingAnchor = explicit ?? "fb2-section-\(sectionCounter)"
        pendingAnchorExplicit = explicit != nil
        closers.append(.section)
    }

    private func startTitle(parent: String?) {
        if parent == "section" {
            if bodyKind == .notes && sectionDepth == 1 {
                var close = "</p>"
                emit("<p class=\"fb2-note-title\">")
                if let note = currentNoteID, firstReference.contains(note) {
                    let n = linkTargets.count
                    linkTargets.append("ref-" + note)
                    linkIsNote.append(false)
                    emit("<a class=\"fb2-backlink\" href=\"\u{1}\(n)\u{2}\">")
                    close = "</a></p>"
                }
                heading = HeadingState(close: close, kind: .noteTitle, text: "", paragraphs: 0)
                closers.append(.heading)
                return
            }
            let anchor = pendingAnchor ?? "fb2-section-\(sectionCounter)"
            pendingAnchor = nil
            pendingAnchorExplicit = false
            register(anchor)
            if bodyKind == .notes {
                let level = min(sectionDepth + 1, 6)
                emit("<h\(level) id=\"\(BooksText.escape(anchor))\" class=\"fb2-title\">")
                heading = HeadingState(close: "</h\(level)>", kind: .nested, text: "", paragraphs: 0)
            } else {
                let level = min(max(sectionDepth, 1), 6)
                emit("<h\(level) id=\"\(BooksText.escape(anchor))\" class=\"fb2-title\">")
                heading = HeadingState(close: "</h\(level)>", kind: .section(level: max(sectionDepth - 1, 0), anchor: anchor), text: "", paragraphs: 0)
            }
            markContent()
            closers.append(.heading)
            return
        }
        if parent == "body" {
            flushPendingAnchor()
            if bodyKind == .notes {
                emit("<h1 class=\"fb2-notes-title\">")
                heading = HeadingState(close: "</h1>", kind: .notesTitle, text: "", paragraphs: 0)
            } else {
                emit("<header class=\"fb2-body-title\"><h1 class=\"fb2-title\">")
                heading = HeadingState(close: "</h1></header>", kind: .bodyTitle, text: "", paragraphs: 0)
                markContent()
            }
            closers.append(.heading)
            return
        }
        flushPendingAnchor()
        emit("<div class=\"fb2-poem-title\">")
        closers.append(.tag("</div>"))
    }

    private func endHeading() {
        guard let h = heading else { return }
        emit(h.close)
        heading = nil
        let text = BooksText.collapse(h.text)
        switch h.kind {
        case .section(let level, let anchor):
            guard !text.isEmpty else { return }
            tocItems.append(BooksFB2TOCItem(title: text, level: level, chapter: chapters.count, fragment: level == 0 ? nil : anchor))
            if currentTitle == nil { currentTitle = text }
            if level == 0 { topLevelTitle = text }
        case .bodyTitle:
            if currentTitle == nil && !text.isEmpty { currentTitle = text }
        case .notesTitle:
            if notesTitle == nil && !text.isEmpty { notesTitle = text }
        case .noteTitle, .nested:
            break
        }
    }

    private func emitImage(_ attributes: [String: String]) {
        guard let href = BooksFB2Builder.attribute(attributes, "href"), !href.isEmpty else { return }
        let src: String
        if href.hasPrefix("#") {
            src = "images/" + BooksText.percentEncodePath(String(href.dropFirst()))
        } else if href.lowercased().hasPrefix("http") || href.lowercased().hasPrefix("data:") {
            src = href
        } else {
            src = "images/" + BooksText.percentEncodePath(href)
        }
        let alt = BooksFB2Builder.attribute(attributes, "alt") ?? BooksFB2Builder.attribute(attributes, "title") ?? ""
        let titleAttr = BooksFB2Builder.attribute(attributes, "title").map { " title=\"\(BooksText.escape($0))\"" } ?? ""
        let id = idAttribute(attributes)
        if inlineDepth > 0 || heading != nil {
            emit("<img class=\"fb2-inline-image\"\(id) src=\"\(BooksText.escape(src))\" alt=\"\(BooksText.escape(alt))\"\(titleAttr)/>")
        } else {
            flushPendingAnchor()
            emit("<div class=\"fb2-image\"\(id)><img src=\"\(BooksText.escape(src))\" alt=\"\(BooksText.escape(alt))\"\(titleAttr)/></div>")
        }
        markContent()
    }

    private func startLink(_ attributes: [String: String]) {
        let href = (BooksFB2Builder.attribute(attributes, "href") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let type = (BooksFB2Builder.attribute(attributes, "type") ?? "").lowercased()
        if href.hasPrefix("#") && href.count > 1 {
            let raw = String(href.dropFirst())
            let target = raw.removingPercentEncoding ?? raw
            let n = linkTargets.count
            linkTargets.append(target)
            linkIsNote.append(type == "note")
            var refAttr = ""
            if bodyKind == .main && !firstReference.contains(target) {
                firstReference.insert(target)
                let refID = "ref-" + target
                register(refID)
                refAttr = " id=\"\(BooksText.escape(refID))\""
            }
            emit("<a href=\"\u{1}\(n)\u{2}\"\(refAttr) \u{3}\(n)\u{2}>")
        } else if !href.isEmpty {
            emit("<a href=\"\(BooksText.escape(href))\" class=\"fb2-external\">")
        } else {
            emit("<a>")
        }
        closers.append(.tag("</a>"))
    }

    private func finishBinary() {
        defer {
            binaryID = nil
            binaryType = nil
            binaryBuffer = ""
        }
        guard let id = binaryID, !id.isEmpty, binaries["images/" + id] == nil,
              let data = Data(base64Encoded: binaryBuffer, options: .ignoreUnknownCharacters), !data.isEmpty else { return }
        let key = "images/" + id
        binaries[key] = data
        binaryTypes[key] = BooksImageTypes.mimeType(sniffing: data, fallback: binaryType)
    }

    func makeDocument() throws -> ReflowableDocument {
        if bodyKind == .main { closeChapter() }
        var all = chapters
        var notesIndex: Int?
        if notesHasContent {
            notesIndex = all.count
            all.append(BooksFB2Chapter(title: notesTitle ?? String(localized: "Notes"), html: notesHTML as String))
        }
        guard !all.isEmpty else {
            throw DocumentError.corrupted(String(localized: "The FB2 file has no readable text."))
        }
        let language = metadata.language
        var storage: [String: Data] = [:]
        var types: [String: String] = [:]
        var reflowChapters: [ReflowChapter] = []
        for (i, chapter) in all.enumerated() {
            let href = BooksFB2Converter.hrefForChapter(i, notesIndex: notesIndex)
            let resolved = resolveMarkers(chapter.html, chapterIndex: i, notesIndex: notesIndex)
            let cssClass = i == notesIndex ? "fb2-notes" : "fb2-chapter"
            let body = "<section class=\"\(cssClass)\">\(resolved)</section>"
            let document = BooksText.htmlDocument(title: chapter.title ?? metadata.title, language: language, body: body)
            storage[href] = Data(document.utf8)
            types[href] = "text/html"
            reflowChapters.append(ReflowChapter(index: i, href: href, title: chapter.title, isLinear: true))
        }
        for (k, v) in binaries {
            storage[k] = v
            if let t = binaryTypes[k] { types[k] = t }
        }
        var toc = tocItems.map { item in
            TOCEntry(id: 0, title: item.title, level: item.level, index: item.chapter, fragment: item.fragment)
        }
        if let notesIndex {
            toc.append(TOCEntry(id: 0, title: all[notesIndex].title ?? String(localized: "Notes"), level: 0, index: notesIndex))
        }
        toc = toc.enumerated().map { TOCEntry(id: $0.offset, title: $0.element.title, level: $0.element.level, index: $0.element.index, fragment: $0.element.fragment) }
        var meta = metadata
        if let coverID, let data = binaries["images/" + coverID] {
            meta.coverImageData = data
        }
        return ReflowableDocument(
            metadata: meta,
            chapters: reflowChapters,
            toc: toc,
            resources: BooksMemoryResourceProvider(storage: storage, types: types),
            extraCSS: BooksFB2Converter.extraCSS,
            isRightToLeft: false,
            language: language
        )
    }

    private func resolveMarkers(_ html: String, chapterIndex: Int, notesIndex: Int?) -> String {
        var source = html
        return source.withUTF8 { buffer -> String in
            guard buffer.contains(where: { $0 == 0x01 || $0 == 0x03 }) else { return html }
            var out = [UInt8]()
            out.reserveCapacity(buffer.count + 1024)
            var i = 0
            let n = buffer.count
            while i < n {
                let c = buffer[i]
                guard c == 0x01 || c == 0x03 else {
                    out.append(c)
                    i += 1
                    continue
                }
                var j = i + 1
                var number = 0
                var valid = true
                while j < n, buffer[j] != 0x02 {
                    let d = buffer[j]
                    if d >= 0x30 && d <= 0x39 && number < 100_000_000 {
                        number = number * 10 + Int(d - 0x30)
                    } else {
                        valid = false
                    }
                    j += 1
                }
                i = j + 1
                guard valid, number < linkTargets.count else { continue }
                let target = linkTargets[number]
                var chapter = idChapter[target]
                if chapter == BooksFB2Converter.notesChapterMarker { chapter = notesIndex }
                let replacement: String
                if c == 0x01 {
                    let fragment = "#" + BooksText.percentEncodeFragment(target)
                    if let chapter, chapter != chapterIndex {
                        replacement = BooksText.escape(BooksFB2Converter.hrefForChapter(chapter, notesIndex: notesIndex) + fragment)
                    } else {
                        replacement = BooksText.escape(fragment)
                    }
                } else {
                    let isNote = linkIsNote[number] || (notesIndex != nil && chapter == notesIndex && chapterIndex != notesIndex)
                    replacement = isNote ? "class=\"fb2-noteref\" role=\"doc-noteref\" epub:type=\"noteref\"" : "class=\"fb2-link\""
                }
                out.append(contentsOf: Array(replacement.utf8))
            }
            return String(decoding: out, as: UTF8.self)
        }
    }
}
