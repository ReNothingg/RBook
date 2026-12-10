import Foundation

nonisolated enum DocsHTMLParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.html]
    static let singleChapterLimit = 400 * 1024
    static let chapterPrefix = "__rbook_html_"

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let data = try DocsFile.readPrefix(url, maxBytes: 64 * 1024)
        let detection = detectEncoding(data, complete: false)
        let html = DocsTextEncoding.decode(data, detection: detection)
        return metadata(fromHTML: html)
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let data = try DocsFile.read(url)
        let detection = detectEncoding(data, complete: true)
        let html = DocsTextEncoding.decode(data, detection: detection)
        var meta = metadata(fromHTML: html)
        if meta.language == nil {
            let body = DocsMarkup.extractElementContent(String(html.prefix(200_000)), tag: "body")?.content ?? String(html.prefix(200_000))
            meta.language = DocsLanguage.detect(HTMLTextExtractor.plainText(fromHTML: "<body>" + body))
        }
        let fileName = url.lastPathComponent
        let document = build(html: html, metadata: meta, ownFileName: fileName, fallback: DocsDirectoryProvider(root: url.deletingLastPathComponent()))
        return .reflowable(document)
    }

    static func detectEncoding(_ data: Data, complete: Bool) -> DocsTextEncoding.Detection {
        if let bom = DocsTextEncoding.bom(data) { return bom }
        if let utf16 = DocsTextEncoding.detectUTF16(data) { return DocsTextEncoding.Detection(encoding: utf16, bomLength: 0) }
        let head = String(decoding: data.prefix(8192), as: UTF8.self)
        if let declared = declaredCharset(head), let enc = DocsTextEncoding.encoding(ianaName: declared) {
            if enc == .utf8 {
                let valid = data.withUnsafeBytes { raw -> Bool in
                    let buf = raw.bindMemory(to: UInt8.self)
                    return DocsTextEncoding.isValidUTF8(buf, allowTruncatedTail: !complete)
                }
                if valid { return DocsTextEncoding.Detection(encoding: .utf8, bomLength: 0) }
                return DocsTextEncoding.Detection(encoding: DocsTextEncoding.guessSingleByte(data), bomLength: 0)
            }
            if enc == .utf16 || enc == .utf16LittleEndian || enc == .utf16BigEndian {
                return DocsTextEncoding.detect(data, fullValidation: complete)
            }
            return DocsTextEncoding.Detection(encoding: enc, bomLength: 0)
        }
        return DocsTextEncoding.detect(data, fullValidation: complete)
    }

    static func declaredCharset(_ head: String) -> String? {
        let lower = head.lowercased()
        if lower.hasPrefix("<?xml"), let end = lower.range(of: "?>") {
            let prolog = lower[..<end.lowerBound]
            if let r = prolog.range(of: "encoding=") {
                let rest = prolog[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                let name = rest.prefix(while: { $0 != "\"" && $0 != "'" && $0 != " " && $0 != "?" })
                if !name.isEmpty { return String(name) }
            }
        }
        var scanner = DocsMarkupScanner(head)
        while let token = scanner.next() {
            guard case .tag(let t, _) = token, !t.isEnd else { continue }
            if t.name == "body" { break }
            guard t.name == "meta" else { continue }
            if let cs = t.attr("charset"), !cs.isEmpty { return cs }
            if let equiv = t.attr("http-equiv"), equiv.lowercased() == "content-type", let content = t.attr("content") {
                let lc = content.lowercased()
                if let r = lc.range(of: "charset=") {
                    let name = lc[r.upperBound...].prefix(while: { $0 != ";" && $0 != " " && $0 != "\"" && $0 != "'" })
                    if !name.isEmpty { return String(name) }
                }
            }
        }
        return nil
    }

    static func metadata(fromHTML html: String) -> BookMetadata {
        var meta = BookMetadata()
        var scanner = DocsMarkupScanner(html)
        var inTitle = false
        var titleText = ""
        var keywords: [String] = []
        while let token = scanner.next() {
            switch token {
            case .tag(let t, _):
                if t.name == "html", !t.isEnd {
                    if let lang = t.attr("lang") ?? t.attr("xml:lang"), !lang.isEmpty { meta.language = lang }
                } else if t.name == "title" {
                    inTitle = !t.isEnd
                } else if t.name == "meta", !t.isEnd {
                    let name = (t.attr("name") ?? t.attr("property") ?? t.attr("http-equiv") ?? "").lowercased()
                    let content = HTMLTextExtractor.decodeEntities(t.attr("content") ?? "")
                    guard let value = DocsFile.nonEmpty(content) else { continue }
                    switch name {
                    case "author", "dc.creator", "dc:creator", "dcterms.creator", "book:author", "citation_author":
                        for a in DocsFile.splitNames(value) where !meta.authors.contains(a) { meta.authors.append(a) }
                    case "description", "dc.description", "og:description":
                        if meta.summary == nil { meta.summary = value }
                    case "keywords", "dc.subject":
                        keywords.append(contentsOf: DocsFile.splitKeywords(value))
                    case "dc.language", "content-language", "language":
                        if meta.language == nil { meta.language = value }
                    case "dc.publisher", "publisher":
                        meta.publisher = value
                    case "dc.date", "date", "dcterms.created", "citation_publication_date":
                        meta.year = DocsFile.year(from: value)
                    case "dc.title", "og:title":
                        if titleText.isEmpty { titleText = value }
                    case "dc.identifier", "isbn":
                        meta.identifier = value
                    default:
                        break
                    }
                } else if t.name == "body" {
                    meta.title = DocsFile.nonEmpty(HTMLTextExtractor.decodeEntities(titleText))
                    meta.genres = keywords
                    return meta
                }
            case .text(let r):
                if inTitle { titleText += scanner.string(r) }
            default:
                break
            }
        }
        meta.title = DocsFile.nonEmpty(HTMLTextExtractor.decodeEntities(titleText))
        meta.genres = keywords
        return meta
    }

    static func build(html: String, metadata: BookMetadata, ownFileName: String?, fallback: any ResourceProvider) -> ReflowableDocument {
        var headExtra = ""
        if let head = DocsMarkup.extractElementContent(html, tag: "head") {
            headExtra = stylesheetMarkup(head.content)
        }
        var bodyClass: String?
        var bodyContent: String
        var rtl = DocsLanguage.isRightToLeft(metadata.language)
        if let root = DocsMarkup.extractElementContent(String(html.prefix(4096)), tag: "html"), let dir = root.open.attr("dir")?.lowercased() {
            rtl = dir == "rtl"
        }
        if let body = DocsMarkup.extractElementContent(html, tag: "body") {
            bodyContent = body.content
            bodyClass = body.open.attr("class")
            if let dir = body.open.attr("dir")?.lowercased() { rtl = dir == "rtl" }
        } else {
            bodyContent = html
            if let headEnd = html.range(of: "</head>", options: .caseInsensitive) {
                bodyContent = String(html[headEnd.upperBound...])
            }
        }
        let sanitized = sanitize(bodyContent, ownFileName: ownFileName)
        let chunks: [String]
        if sanitized.utf8.count < singleChapterLimit {
            chunks = [sanitized]
        } else {
            let h1Count = sanitized.components(separatedBy: "<h1").count - 1 + sanitized.components(separatedBy: "<H1").count - 1
            let levels: Set<String> = h1Count >= 2 ? ["h1"] : ["h1", "h2"]
            chunks = DocsHTMLSplitter.split(sanitized, options: .init(splitAtHeadings: true, headingLevels: levels, minChunkBytes: 16 * 1024, maxChunkBytes: 300 * 1024))
        }
        let sources = chunks.map { chunk -> DocsChapterSource in
            let headings = DocsHTMLParser.headings(in: chunk, levels: ["h1": 1, "h2": 2, "h3": 3])
            let leading = DocsHTMLParser.leadingHeadingID(chunk)
            return DocsChapterSource(title: headings.first?.title, body: chunk, headings: headings, leadingHeadingID: leading)
        }
        let built = DocsBookAssembler.build(chapters: sources, hrefPrefix: chapterPrefix, bookTitle: metadata.title, language: metadata.language, head: headExtra, bodyClass: bodyClass)
        let provider = DocsCompositeProvider(files: built.files, fallback: fallback)
        return ReflowableDocument(metadata: metadata, chapters: built.chapters, toc: built.toc, resources: provider, extraCSS: DocsHTML.baseCSS, isRightToLeft: rtl, language: metadata.language)
    }

    static func stylesheetMarkup(_ head: String) -> String {
        var out = ""
        var scanner = DocsMarkupScanner(head)
        var inStyle = false
        var styleOpen: DocsTag?
        while let token = scanner.next() {
            switch token {
            case .tag(let t, _):
                if t.name == "link", !t.isEnd {
                    let rel = (t.attr("rel") ?? "").lowercased()
                    if rel.contains("stylesheet"), let href = t.attr("href"), !href.lowercased().hasPrefix("javascript:") {
                        out += "<link rel=\"stylesheet\" href=\"\(DocsHTML.escapeAttr(HTMLTextExtractor.decodeEntities(href)))\"/>"
                    }
                } else if t.name == "style" {
                    if t.isEnd {
                        if inStyle { out += "</style>" }
                        inStyle = false
                    } else {
                        inStyle = true
                        styleOpen = t
                        var tag = t
                        tag.attributes = tag.attributes.filter { ["media", "type"].contains($0.name.lowercased()) }
                        out += tag.serialize()
                    }
                }
            case .text(let r):
                if inStyle { out += scanner.string(r) }
            default:
                break
            }
        }
        if inStyle, styleOpen != nil { out += "</style>" }
        return out
    }

    static func sanitize(_ body: String, ownFileName: String?) -> String {
        let ownLower = ownFileName?.lowercased()
        var headingCounter = 0
        var used = Set(DocsMarkup.ids(in: body))
        return DocsMarkup.rewrite(Array(body.utf8)) { tag in
            switch tag.name {
            case "script", "noscript", "iframe", "object", "embed", "frameset", "frame", "applet", "template":
                return .remove
            case "base", "meta", "link", "title", "head", "html", "body":
                return .unwrap
            case "style":
                return .keep
            default:
                break
            }
            if tag.isEnd { return .keep }
            var modified = false
            let before = tag.attributes.count
            tag.removeAttrs { $0.hasPrefix("on") || $0 == "contenteditable" }
            if tag.attributes.count != before { modified = true }
            for key in ["href", "src", "xlink:href", "action", "formaction"] {
                if let v = tag.attr(key), v.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("javascript:") {
                    tag.removeAttr(key)
                    modified = true
                }
            }
            if tag.name == "a" {
                if let href = tag.attr("href") {
                    var h = HTMLTextExtractor.decodeEntities(href)
                    if let own = ownLower, let hash = h.firstIndex(of: "#") {
                        let filePart = String(h[..<hash]).removingPercentEncoding ?? String(h[..<hash])
                        if filePart.lowercased() == own || filePart.lowercased() == "./" + own {
                            h = String(h[hash...])
                        }
                    }
                    tag.setAttr("href", DocsHTML.escapeAttr(h))
                    modified = true
                }
                if tag.attr("id") == nil, let name = tag.attr("name"), !name.isEmpty {
                    tag.setAttr("id", name)
                    modified = true
                }
            }
            if ["h1", "h2", "h3"].contains(tag.name) && (tag.attr("id") ?? "").isEmpty {
                var id: String
                repeat {
                    headingCounter += 1
                    id = "rb-h\(headingCounter)"
                } while used.contains(id)
                used.insert(id)
                tag.setAttr("id", id)
                modified = true
            }
            if let id = tag.attr("id") {
                let clean = DocsHTML.sanitizeID(HTMLTextExtractor.decodeEntities(id))
                tag.setAttr("id", DocsHTML.escapeAttr(clean))
                modified = true
            }
            return modified ? .modified : .keep
        }
    }

    static func headings(in html: String, levels: [String: Int]) -> [DocsHeading] {
        var scanner = DocsMarkupScanner(html)
        var out: [DocsHeading] = []
        var current: (level: Int, id: String, name: String)?
        var text = ""
        while let token = scanner.next() {
            switch token {
            case .tag(let t, _):
                if let cur = current {
                    if t.isEnd && t.name == cur.name {
                        let title = DocsHTML.plainTitle(HTMLTextExtractor.decodeEntities(text))
                        if !title.isEmpty {
                            out.append(DocsHeading(level: cur.level, title: title, id: cur.id))
                        }
                        current = nil
                    } else if t.name == "br" {
                        text += " "
                    } else if t.name == "img", let alt = t.attr("alt") {
                        text += " " + alt
                    }
                } else if !t.isEnd, let level = levels[t.name], let id = t.attr("id"), !id.isEmpty {
                    current = (level, id, t.name)
                    text = ""
                }
            case .text(let r):
                if current != nil { text += scanner.string(r) }
            default:
                break
            }
        }
        return out
    }

    static func leadingHeadingID(_ html: String) -> String? {
        var scanner = DocsMarkupScanner(html)
        while let token = scanner.next() {
            switch token {
            case .text(let r):
                if !scanner.string(r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            case .tag(let t, _):
                if t.isEnd { continue }
                if ["h1", "h2", "h3"].contains(t.name) { return t.attr("id") }
                if ["img", "svg", "table", "p", "ul", "ol", "pre", "blockquote"].contains(t.name) { return nil }
            default:
                continue
            }
        }
        return nil
    }
}
