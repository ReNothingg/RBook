import Foundation

nonisolated struct KF8Builder {
    let book: MOBIBook
    let header: MOBIHeader

    struct Skeleton {
        var fragCount: Int
        var start: Int
        var length: Int
    }

    struct Fragment {
        var insertPos: Int
        var selector: String
        var start: Int
        var length: Int
    }

    struct Part {
        var start: Int
        var end: Int
        var bytes: [UInt8]
        var filename: String
    }

    struct AnchorTag {
        var start: Int
        var end: Int
        var isBody: Bool
        var id: String?
        var aid: String?
    }

    static let posRegex = try? NSRegularExpression(pattern: "kindle:pos:fid:([0-9A-Va-v]{4}):off:([0-9A-Va-v]{10})", options: [])
    static let embedRegex = try? NSRegularExpression(pattern: "kindle:embed:([0-9A-Va-v]{4})(\\?mime=[^)\"'\\s>]*)?", options: [])
    static let flowRegex = try? NSRegularExpression(pattern: "kindle:flow:([0-9A-Va-v]{4})(\\?mime=([^)\"'\\s>]*))?", options: [])

    func flows(_ raw: [UInt8]) -> [[UInt8]] {
        var out: [[UInt8]] = []
        if let fi = header.fdstIndex {
            let f = book.db.record(fi)
            if MOBIBytes.ascii(f, 0, 4) == "FDST" {
                let entriesStart = MOBIBytes.u32(f, 4)
                let count = MOBIBytes.u32(f, 8)
                for i in 0..<min(count, 100_000) {
                    let s = MOBIBytes.u32(f, entriesStart + i * 8)
                    let e = MOBIBytes.u32(f, entriesStart + i * 8 + 4)
                    guard s <= e, e <= raw.count else { break }
                    out.append(Array(raw[s..<e]))
                }
            }
        }
        if out.isEmpty { out = [raw] }
        return out
    }

    func build(metadata: BookMetadata, rtl: Bool) throws -> ReflowableDocument {
        let raw = try book.textBytes(header)
        guard !raw.isEmpty else { throw DocumentError.corrupted("Empty KF8 text.") }
        let allFlows = flows(raw)
        let text = allFlows[0]
        guard let skelIndex = header.skeletonIndex, let fragIndex = header.fragmentIndex else {
            throw DocumentError.corrupted("Missing KF8 skeleton index.")
        }
        let skelData = MOBIIndex.read(book.db, index: skelIndex)
        let fragData = MOBIIndex.read(book.db, index: fragIndex)
        let skeletons = skelData.entries.map { e in
            let six = e.tags[6] ?? []
            return Skeleton(fragCount: e.tags[1]?.first ?? 0, start: six.first ?? 0, length: six.count > 1 ? six[1] : 0)
        }
        let fragments = fragData.entries.map { e -> Fragment in
            let insert = Int(e.textString.trimmingCharacters(in: .whitespaces)) ?? 0
            var selector = ""
            if let off = e.tags[2]?.first, let bytes = fragData.cncx[off] { selector = String(decoding: bytes, as: UTF8.self) }
            let six = e.tags[6] ?? []
            return Fragment(insertPos: insert, selector: selector, start: six.first ?? 0, length: six.count > 1 ? six[1] : 0)
        }
        guard !skeletons.isEmpty else { throw DocumentError.corrupted("Empty KF8 skeleton table.") }
        var parts: [Part] = []
        var fragPtr = 0
        for (k, skel) in skeletons.enumerated() {
            var baseptr = skel.start + skel.length
            guard skel.start >= 0, skel.length >= 0, baseptr <= text.count else { throw DocumentError.corrupted("Invalid KF8 skeleton.") }
            var skeleton = Array(text[skel.start..<baseptr])
            for _ in 0..<skel.fragCount {
                guard fragPtr < fragments.count else { break }
                let f = fragments[fragPtr]
                guard f.length >= 0, baseptr + f.length <= text.count else { throw DocumentError.corrupted("Invalid KF8 fragment.") }
                let slice = text[baseptr..<(baseptr + f.length)]
                var insert = f.insertPos - skel.start
                if insert < 0 || insert > skeleton.count || !KF8Builder.isTagBoundary(skeleton, insert) {
                    insert = KF8Builder.locate(selector: f.selector, in: skeleton) ?? KF8Builder.bodyEnd(skeleton)
                }
                skeleton.insert(contentsOf: slice, at: insert)
                baseptr += f.length
                fragPtr += 1
            }
            parts.append(Part(start: skel.start, end: baseptr, bytes: skeleton, filename: String(format: "part%04d.html", k)))
        }
        var anchors: [[AnchorTag]] = parts.map { KF8Builder.anchorIndex($0.bytes) }
        var linkedAids: [Set<String>] = Array(repeating: [], count: parts.count)

        func resolve(fid: Int, off: Int) -> (part: Int, id: String?)? {
            guard fid >= 0, fid < fragments.count else { return nil }
            let pos = fragments[fid].insertPos + off
            var partIndex = parts.firstIndex { pos >= $0.start && pos < $0.end }
            if partIndex == nil {
                if let last = parts.indices.last, pos == parts[last].end { partIndex = last }
            }
            guard let pi = partIndex else { return nil }
            let npos = pos - parts[pi].start
            let bytes = parts[pi].bytes
            var limit = min(max(npos, 0), bytes.count)
            var k = limit
            while k < bytes.count && k < limit + 4096 {
                if bytes[k] == 0x3C { break }
                if bytes[k] == 0x3E {
                    limit = k + 1
                    break
                }
                k += 1
            }
            let tags = anchors[pi]
            var lo = 0, hi = tags.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if tags[mid].end <= limit { lo = mid + 1 } else { hi = mid }
            }
            var j = lo - 1
            while j >= 0 {
                let t = tags[j]
                if t.isBody { return (pi, nil) }
                if let id = t.id { return (pi, id) }
                if let aid = t.aid {
                    linkedAids[pi].insert(aid)
                    return (pi, "aid-" + aid)
                }
                j -= 1
            }
            return (pi, nil)
        }

        var linkTargets: [String: (Int, String?)] = [:]
        for part in parts {
            let s = String(decoding: part.bytes, as: UTF8.self)
            guard let re = KF8Builder.posRegex else { break }
            let ns = s as NSString
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                let key = ns.substring(with: m.range)
                if linkTargets[key] != nil { continue }
                guard let fid = MOBIBytes.fromBase32(Substring(ns.substring(with: m.range(at: 1)))),
                      let off = MOBIBytes.fromBase32(Substring(ns.substring(with: m.range(at: 2)))),
                      let target = resolve(fid: fid, off: off) else { continue }
                linkTargets[key] = target
            }
        }

        var ncxTOC: [(title: String, level: Int, part: Int, id: String?)] = []
        if let ncxIndex = header.ncxIndex {
            let ncx = MOBIIndex.read(book.db, index: ncxIndex)
            var levels: [Int] = []
            for e in ncx.entries {
                guard let six = e.tags[6], six.count >= 2, let target = resolve(fid: six[0], off: six[1]) else { continue }
                var label = ""
                if let off = e.tags[3]?.first, let bytes = ncx.cncx[off] { label = header.decode(bytes) }
                let title = DocsHTML.plainTitle(HTMLTextExtractor.decodeEntities(label))
                guard !title.isEmpty else { continue }
                let level = e.tags[4]?.first ?? 0
                levels.append(level)
                ncxTOC.append((title, level, target.part, target.id))
            }
            let minLevel = levels.min() ?? 0
            for i in ncxTOC.indices { ncxTOC[i].level = max(0, ncxTOC[i].level - minLevel) }
        }

        var flowTypes: [Int: String] = [:]
        var files: [String: Data] = [:]
        var types: [String: String] = [:]
        var chapters: [ReflowChapter] = []
        var headingSources: [DocsChapterSource] = []
        for (pi, part) in parts.enumerated() {
            let html = rewritePart(part, index: pi, linked: linkedAids[pi], linkTargets: linkTargets, parts: parts, language: metadata.language, flowTypes: &flowTypes)
            files[part.filename] = Data(html.utf8)
            types[part.filename] = "text/html"
            let title = ncxTOC.first { $0.part == pi }?.title
            chapters.append(ReflowChapter(index: pi, href: part.filename, title: title))
            if ncxTOC.isEmpty {
                let headings = DocsHTMLParser.headings(in: html, levels: ["h1": 1, "h2": 2, "h3": 3])
                headingSources.append(DocsChapterSource(title: headings.first?.title, body: "", headings: headings, leadingHeadingID: DocsHTMLParser.leadingHeadingID(DocsMarkup.extractElementContent(html, tag: "body")?.content ?? "")))
            }
        }
        anchors = []
        for (i, flow) in allFlows.enumerated() where i > 0 {
            let mime = flowTypes[i] ?? (KF8Builder.looksLikeSVG(flow) ? "image/svg+xml" : "text/css")
            let path = KF8Builder.flowPath(i, mime: mime)
            var content = String(decoding: flow, as: UTF8.self)
            content = replaceResources(content, fromSubdirectory: true)
            files[path] = Data(content.utf8)
            types[path] = mime
        }
        var toc: [TOCEntry] = []
        if !ncxTOC.isEmpty {
            for e in ncxTOC {
                toc.append(TOCEntry(id: toc.count, title: e.title, level: e.level, index: e.part, fragment: e.id))
            }
        } else {
            var minLevel = Int.max
            for s in headingSources { for h in s.headings { minLevel = min(minLevel, h.level) } }
            var last = -1
            for (pi, s) in headingSources.enumerated() {
                for h in s.headings {
                    var level = h.level - minLevel
                    level = max(0, min(level, last + 1))
                    last = level
                    toc.append(TOCEntry(id: toc.count, title: h.title, level: level, index: pi, fragment: h.id == s.leadingHeadingID ? nil : h.id))
                }
                if chapters[pi].title == nil, let t = s.title {
                    chapters[pi] = ReflowChapter(index: pi, href: chapters[pi].href, title: t)
                }
            }
        }
        let provider = MOBIResourceProvider(db: book.db, resourceBase: book.resourceBase, files: files, types: types)
        return ReflowableDocument(metadata: metadata, chapters: chapters, toc: toc, resources: provider, extraCSS: DocsHTML.baseCSS, isRightToLeft: rtl, language: metadata.language)
    }

    static func looksLikeSVG(_ b: [UInt8]) -> Bool {
        let head = String(decoding: b.prefix(512), as: UTF8.self)
        return head.contains("<svg")
    }

    static func flowPath(_ i: Int, mime: String) -> String {
        if mime.contains("svg") { return String(format: "flows/flow%04d.svg", i) }
        if mime.contains("css") { return String(format: "styles/flow%04d.css", i) }
        return String(format: "flows/flow%04d.txt", i)
    }

    static func isTagBoundary(_ b: [UInt8], _ pos: Int) -> Bool {
        var k = pos
        var tailGT = -1, tailLT = -1
        while k < b.count && k < pos + 65536 {
            if b[k] == 0x3E && tailGT < 0 { tailGT = k }
            if b[k] == 0x3C && tailLT < 0 { tailLT = k }
            if tailGT >= 0 && tailLT >= 0 { break }
            k += 1
        }
        var headGT = -1, headLT = -1
        k = pos - 1
        while k >= 0 && k >= pos - 65536 {
            if b[k] == 0x3E && headGT < 0 { headGT = k }
            if b[k] == 0x3C && headLT < 0 { headLT = k }
            if headGT >= 0 && headLT >= 0 { break }
            k -= 1
        }
        if tailGT < tailLT && tailGT >= 0 { return false }
        if tailGT >= 0 && tailLT < 0 { return false }
        if headGT < headLT { return false }
        return true
    }

    static func locate(selector: String, in b: [UInt8]) -> Int? {
        guard let r = selector.range(of: "aid='") ?? selector.range(of: "aid=\"") else { return nil }
        let aid = selector[r.upperBound...].prefix(while: { $0 != "'" && $0 != "\"" })
        guard !aid.isEmpty else { return nil }
        for quote in ["\"", "'"] {
            let needle = Array("aid=\(quote)\(aid)\(quote)".utf8)
            guard needle.count <= b.count else { continue }
            var i = 0
            while i <= b.count - needle.count {
                if b[i] == needle[0] && Array(b[i..<(i + needle.count)]) == needle {
                    var k = i + needle.count
                    while k < b.count && b[k] != 0x3E { k += 1 }
                    return k < b.count ? k + 1 : nil
                }
                i += 1
            }
        }
        return nil
    }

    static func bodyEnd(_ b: [UInt8]) -> Int {
        let needle = Array("</body".utf8)
        guard b.count >= needle.count else { return b.count }
        var i = b.count - needle.count
        while i >= 0 {
            if (b[i] == 0x3C) && Array(b[i..<(i + needle.count)]).map({ $0 | 0x20 }) == needle.map({ $0 | 0x20 }) { return i }
            i -= 1
        }
        return b.count
    }

    static func anchorIndex(_ bytes: [UInt8]) -> [AnchorTag] {
        var scanner = DocsMarkupScanner(bytes: bytes)
        var out: [AnchorTag] = []
        while let token = scanner.next() {
            guard case .tag(let t, let r) = token, !t.isEnd else { continue }
            if t.name == "meta" { continue }
            let id = t.attr("id") ?? t.attr("name")
            let aid = t.attr("aid")
            let isBody = t.name == "body"
            if isBody || (id != nil && !(id ?? "").isEmpty) || aid != nil {
                out.append(AnchorTag(start: r.lowerBound, end: r.upperBound, isBody: isBody, id: (id?.isEmpty ?? true) ? nil : id, aid: aid))
            }
        }
        return out
    }

    func rewritePart(_ part: Part, index: Int, linked: Set<String>, linkTargets: [String: (Int, String?)], parts: [Part], language: String?, flowTypes: inout [Int: String]) -> String {
        var headingCounter = 0
        var used = Set(DocsMarkup.ids(in: String(decoding: part.bytes, as: UTF8.self)))
        var sawHead = false
        var rewritten = DocsMarkup.rewrite(part.bytes) { tag in
            switch tag.name {
            case "script", "noscript", "iframe", "object", "embed":
                return .remove
            default:
                break
            }
            if tag.isEnd { return .keep }
            if tag.name == "head" {
                sawHead = true
                var t = tag
                t.selfClosing = false
                return .replace(t.serialize() + "<meta charset=\"utf-8\"/>" + (tag.selfClosing ? "</head>" : ""))
            }
            if tag.name == "body" && !sawHead {
                sawHead = true
                var t = tag
                t.removeAttrs { $0.hasPrefix("on") || $0 == "aid" }
                return .replace("<head><meta charset=\"utf-8\"/></head>" + t.serialize())
            }
            if tag.name == "html", (tag.attr("lang") ?? tag.attr("xml:lang") ?? "").isEmpty, let language, !language.isEmpty {
                tag.setAttr("lang", DocsHTML.escapeAttr(language))
                return .modified
            }
            if tag.name == "meta", let equiv = tag.attr("http-equiv"), equiv.lowercased() == "content-type" { return .unwrap }
            if tag.name == "meta", tag.hasAttr("charset") { return .unwrap }
            var modified = false
            if let aid = tag.attr("aid") {
                tag.removeAttr("aid")
                modified = true
                if linked.contains(aid) && (tag.attr("id") ?? "").isEmpty {
                    tag.setAttr("id", "aid-" + aid)
                }
            }
            let before = tag.attributes.count
            tag.removeAttrs { $0.hasPrefix("on") }
            if tag.attributes.count != before { modified = true }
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
            if tag.selfClosing && !tag.isVoid { modified = true }
            return modified ? .modified : .keep
        }
        if let re = KF8Builder.posRegex {
            let ns = rewritten as NSString
            let matches = re.matches(in: rewritten, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var out = ""
                var last = 0
                for m in matches {
                    out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    let key = ns.substring(with: m.range)
                    if let (pi, id) = linkTargets[key] {
                        let file = pi == index ? "" : parts[pi].filename
                        if let id {
                            out += "\(file)#\(id)"
                        } else {
                            out += file.isEmpty ? "#" : file
                        }
                    } else {
                        out += "#"
                    }
                    last = m.range.location + m.range.length
                }
                out += ns.substring(from: last)
                rewritten = out
            }
        }
        if let re = KF8Builder.flowRegex {
            let ns = rewritten as NSString
            for m in re.matches(in: rewritten, range: NSRange(location: 0, length: ns.length)) {
                if let n = MOBIBytes.fromBase32(Substring(ns.substring(with: m.range(at: 1)))), m.range(at: 3).location != NSNotFound {
                    let mime = ns.substring(with: m.range(at: 3)).removingPercentEncoding ?? ns.substring(with: m.range(at: 3))
                    flowTypes[n] = mime
                }
            }
        }
        rewritten = replaceResources(rewritten, fromSubdirectory: false)
        if !sawHead { rewritten = "<meta charset=\"utf-8\"/>" + rewritten }
        return "<!DOCTYPE html>\n" + rewritten
    }

    func replaceResources(_ s: String, fromSubdirectory: Bool) -> String {
        var result = s
        let prefix = fromSubdirectory ? "../" : ""
        if let re = KF8Builder.embedRegex {
            let ns = result as NSString
            let matches = re.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var out = ""
                var last = 0
                for m in matches {
                    out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    if let n = MOBIBytes.fromBase32(Substring(ns.substring(with: m.range(at: 1)))), let path = book.imagePath(resourceIndex: n) {
                        out += prefix + path
                    } else {
                        out += prefix + "images/missing"
                    }
                    last = m.range.location + m.range.length
                }
                out += ns.substring(from: last)
                result = out
            }
        }
        if let re = KF8Builder.flowRegex {
            let ns = result as NSString
            let matches = re.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var out = ""
                var last = 0
                for m in matches {
                    out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                    if let n = MOBIBytes.fromBase32(Substring(ns.substring(with: m.range(at: 1)))) {
                        var mime = "text/css"
                        if m.range(at: 3).location != NSNotFound {
                            mime = ns.substring(with: m.range(at: 3)).removingPercentEncoding ?? mime
                        }
                        out += prefix + KF8Builder.flowPath(n, mime: mime)
                    }
                    last = m.range.location + m.range.length
                }
                out += ns.substring(from: last)
                result = out
            }
        }
        return result
    }
}
