import Foundation

nonisolated struct DocsTag {
    var name: String
    var isEnd: Bool
    var selfClosing: Bool
    var attributes: [(name: String, value: String?)]

    static let voidElements: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr", "basefont", "frame", "keygen"]

    var isVoid: Bool { DocsTag.voidElements.contains(name) }

    func attr(_ key: String) -> String? {
        for a in attributes where a.name.caseInsensitiveCompare(key) == .orderedSame {
            return a.value ?? ""
        }
        return nil
    }

    func hasAttr(_ key: String) -> Bool {
        attributes.contains { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }

    mutating func setAttr(_ key: String, _ value: String?) {
        if let i = attributes.firstIndex(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) {
            attributes[i].value = value
        } else {
            attributes.append((key, value))
        }
    }

    mutating func removeAttr(_ key: String) {
        attributes.removeAll { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }

    mutating func removeAttrs(where predicate: (String) -> Bool) {
        attributes.removeAll { predicate($0.name.lowercased()) }
    }

    func serialize(expandSelfClosing: Bool = true) -> String {
        if isEnd { return "</\(name)>" }
        var s = "<\(name)"
        for a in attributes {
            s += " "
            s += a.name
            if let v = a.value {
                s += "=\""
                s += v.contains("\"") ? v.replacingOccurrences(of: "\"", with: "&quot;") : v
                s += "\""
            }
        }
        if selfClosing {
            if isVoid {
                s += "/>"
            } else if expandSelfClosing {
                s += "></\(name)>"
            } else {
                s += "/>"
            }
        } else {
            s += ">"
        }
        return s
    }
}

nonisolated enum DocsMarkupToken {
    case text(Range<Int>)
    case tag(DocsTag, Range<Int>)
    case comment(Range<Int>)
    case declaration(Range<Int>)
}

nonisolated struct DocsMarkupScanner {
    let bytes: [UInt8]
    private(set) var pos: Int = 0
    private var rawTextEnd: String?

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    init(_ string: String) {
        self.bytes = Array(string.utf8)
    }

    func string(_ r: Range<Int>) -> String {
        String(decoding: bytes[r], as: UTF8.self)
    }

    private static func isNameStart(_ c: UInt8) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
    }

    private static func isNameChar(_ c: UInt8) -> Bool {
        isNameStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x3A || c == 0x2D || c == 0x5F || c == 0x2E
    }

    private static func isSpace(_ c: UInt8) -> Bool {
        c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C
    }

    private func find(_ needle: [UInt8], from start: Int, caseInsensitive: Bool = false) -> Int? {
        let n = bytes.count, m = needle.count
        guard m > 0, n >= m else { return nil }
        var i = start
        let first = needle[0]
        while i <= n - m {
            let c = bytes[i]
            let match0 = caseInsensitive ? (c | 0x20) == (first | 0x20) : c == first
            if match0 {
                var ok = true
                var k = 1
                while k < m {
                    let a = bytes[i + k], b = needle[k]
                    if caseInsensitive ? ((a | 0x20) != (b | 0x20)) : (a != b) {
                        ok = false
                        break
                    }
                    k += 1
                }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    mutating func next() -> DocsMarkupToken? {
        let n = bytes.count
        guard pos < n else { return nil }
        if let endName = rawTextEnd {
            rawTextEnd = nil
            let needle = Array("</\(endName)".utf8)
            let end = find(needle, from: pos, caseInsensitive: true) ?? n
            if end > pos {
                let r = pos..<end
                pos = end
                return .text(r)
            }
        }
        let start = pos
        if bytes[pos] != 0x3C {
            var i = pos + 1
            while i < n && bytes[i] != 0x3C { i += 1 }
            pos = i
            return .text(start..<i)
        }
        guard pos + 1 < n else {
            pos = n
            return .text(start..<n)
        }
        let c1 = bytes[pos + 1]
        if c1 == 0x21 {
            if pos + 3 < n && bytes[pos + 2] == 0x2D && bytes[pos + 3] == 0x2D {
                let end = find([0x2D, 0x2D, 0x3E], from: pos + 4).map { $0 + 3 } ?? n
                pos = end
                return .comment(start..<end)
            }
            if let cdata = find(Array("<![CDATA[".utf8), from: pos), cdata == pos {
                let end = find(Array("]]>".utf8), from: pos + 9).map { $0 + 3 } ?? n
                pos = end
                return .declaration(start..<end)
            }
            var i = pos + 2
            while i < n && bytes[i] != 0x3E { i += 1 }
            pos = min(n, i + 1)
            return .declaration(start..<pos)
        }
        if c1 == 0x3F {
            let end = find([0x3F, 0x3E], from: pos + 2).map { $0 + 2 } ?? (find([0x3E], from: pos + 2).map { $0 + 1 } ?? n)
            pos = end
            return .declaration(start..<end)
        }
        var isEnd = false
        var i = pos + 1
        if c1 == 0x2F {
            isEnd = true
            i += 1
        }
        guard i < n, DocsMarkupScanner.isNameStart(bytes[i]) else {
            var j = pos + 1
            while j < n && bytes[j] != 0x3C { j += 1 }
            pos = j
            return .text(start..<j)
        }
        let nameStart = i
        while i < n && DocsMarkupScanner.isNameChar(bytes[i]) { i += 1 }
        let name = String(decoding: bytes[nameStart..<i], as: UTF8.self).lowercased()
        var attributes: [(name: String, value: String?)] = []
        var selfClosing = false
        while i < n {
            while i < n && DocsMarkupScanner.isSpace(bytes[i]) { i += 1 }
            guard i < n else { break }
            let c = bytes[i]
            if c == 0x3E {
                i += 1
                break
            }
            if c == 0x2F {
                if i + 1 < n && bytes[i + 1] == 0x3E {
                    selfClosing = true
                    i += 2
                    break
                }
                i += 1
                continue
            }
            if c == 0x3C {
                break
            }
            let aStart = i
            while i < n && !DocsMarkupScanner.isSpace(bytes[i]) && bytes[i] != 0x3D && bytes[i] != 0x3E && bytes[i] != 0x2F && bytes[i] != 0x3C {
                if bytes[i] == 0x22 || bytes[i] == 0x27 {
                    i += 1
                    continue
                }
                i += 1
            }
            if i == aStart {
                i += 1
                continue
            }
            let aName = String(decoding: bytes[aStart..<i], as: UTF8.self)
            while i < n && DocsMarkupScanner.isSpace(bytes[i]) { i += 1 }
            if i < n && bytes[i] == 0x3D {
                i += 1
                while i < n && DocsMarkupScanner.isSpace(bytes[i]) { i += 1 }
                if i < n && (bytes[i] == 0x22 || bytes[i] == 0x27) {
                    let q = bytes[i]
                    let vStart = i + 1
                    var j = vStart
                    while j < n && bytes[j] != q { j += 1 }
                    attributes.append((aName, String(decoding: bytes[vStart..<min(j, n)], as: UTF8.self)))
                    i = min(n, j + 1)
                } else {
                    let vStart = i
                    while i < n && !DocsMarkupScanner.isSpace(bytes[i]) && bytes[i] != 0x3E {
                        if bytes[i] == 0x2F && i + 1 < n && bytes[i + 1] == 0x3E { break }
                        i += 1
                    }
                    attributes.append((aName, String(decoding: bytes[vStart..<i], as: UTF8.self)))
                }
            } else {
                attributes.append((aName, nil))
            }
        }
        pos = i
        let tag = DocsTag(name: name, isEnd: isEnd, selfClosing: selfClosing, attributes: attributes)
        if !isEnd && !selfClosing && (name == "script" || name == "style" || name == "textarea" || name == "xmp") {
            rawTextEnd = name
        }
        return .tag(tag, start..<i)
    }
}

nonisolated enum DocsRewriteAction {
    case keep
    case modified
    case unwrap
    case remove
    case replace(String)
}

nonisolated enum DocsMarkup {
    static func rewrite(_ bytes: [UInt8], dropComments: Bool = true, transform: (inout DocsTag) -> DocsRewriteAction) -> String {
        var scanner = DocsMarkupScanner(bytes: bytes)
        var out = ""
        out.reserveCapacity(bytes.count + bytes.count / 8)
        var skipName: String?
        var skipDepth = 0
        while let token = scanner.next() {
            if let s = skipName {
                if case .tag(let t, _) = token, t.name == s {
                    if t.isEnd {
                        skipDepth -= 1
                        if skipDepth == 0 { skipName = nil }
                    } else if !t.selfClosing {
                        skipDepth += 1
                    }
                }
                continue
            }
            switch token {
            case .text(let r):
                out += scanner.string(r)
            case .comment(let r):
                if !dropComments { out += scanner.string(r) }
            case .declaration(let r):
                let s = scanner.string(r)
                if s.hasPrefix("<![CDATA[") {
                    out += DocsHTML.escapeText(String(s.dropFirst(9).dropLast(3)))
                }
            case .tag(var tag, let r):
                switch transform(&tag) {
                case .keep:
                    if tag.selfClosing && !tag.isVoid {
                        out += tag.serialize()
                    } else {
                        out += scanner.string(r)
                    }
                case .modified:
                    out += tag.serialize()
                case .unwrap:
                    break
                case .remove:
                    if !tag.isEnd && !tag.selfClosing && !tag.isVoid {
                        skipName = tag.name
                        skipDepth = 1
                    }
                case .replace(let s):
                    out += s
                }
            }
        }
        return out
    }

    static func extractElementContent(_ html: String, tag: String) -> (open: DocsTag, content: String)? {
        var scanner = DocsMarkupScanner(html)
        var openTag: DocsTag?
        var contentStart = 0
        var depth = 0
        var lastTagEnd: Int?
        while let token = scanner.next() {
            if case .tag(let t, let r) = token, t.name == tag {
                if !t.isEnd {
                    if openTag == nil {
                        openTag = t
                        contentStart = r.upperBound
                        depth = 1
                    } else if !t.selfClosing {
                        depth += 1
                    }
                } else if openTag != nil {
                    depth -= 1
                    if depth == 0 {
                        lastTagEnd = r.lowerBound
                        break
                    }
                }
            }
        }
        guard let openTag else { return nil }
        let end = lastTagEnd ?? scanner.bytes.count
        guard end >= contentStart else { return nil }
        return (openTag, scanner.string(contentStart..<end))
    }

    static func ids(in html: String) -> [String] {
        var scanner = DocsMarkupScanner(html)
        var out: [String] = []
        while let token = scanner.next() {
            if case .tag(let t, _) = token, !t.isEnd {
                if let id = t.attr("id"), !id.isEmpty { out.append(id) }
                if t.name == "a", let name = t.attr("name"), !name.isEmpty { out.append(name) }
            }
        }
        return out
    }
}

nonisolated enum DocsHTMLSplitter {
    static let wrappers: Set<String> = ["body", "div", "section", "article", "main", "center", "font", "span", "header", "footer", "html"]
    static let blockEnds: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "table", "ul", "ol", "dl", "blockquote", "pre", "section", "article", "figure", "aside", "header", "footer", "center"]
    static let pClosers: Set<String> = ["p", "div", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "dl", "table", "blockquote", "pre", "hr", "section", "article", "figure", "aside", "header", "footer", "address", "fieldset", "form", "nav", "main", "center"]

    struct Options {
        var splitAtHeadings: Bool
        var headingLevels: Set<String>
        var minChunkBytes: Int
        var maxChunkBytes: Int
    }

    static func split(_ html: String, options: Options) -> [String] {
        let bytes = Array(html.utf8)
        if !options.splitAtHeadings && bytes.count <= options.maxChunkBytes { return [html] }
        var scanner = DocsMarkupScanner(bytes: bytes)
        var stack: [(name: String, tag: DocsTag)] = []
        var nonWrappers = 0
        var chunks: [String] = []
        var chunkStart = 0
        var prefix = ""
        var hasText = false
        let maxCutDepth = 256

        func push(_ name: String, _ tag: DocsTag) {
            stack.append((name, tag))
            if !wrappers.contains(name) { nonWrappers += 1 }
        }

        func popLast() {
            guard let e = stack.popLast() else { return }
            if !wrappers.contains(e.name) { nonWrappers -= 1 }
        }

        func pop(to index: Int) {
            while stack.count > index { popLast() }
        }

        func cut(at position: Int) {
            guard position > chunkStart, stack.count <= maxCutDepth else { return }
            var chunk = prefix
            chunk += String(decoding: bytes[chunkStart..<position], as: UTF8.self)
            for e in stack.reversed() { chunk += "</\(e.name)>" }
            chunks.append(chunk)
            var reopen = ""
            for e in stack {
                var t = e.tag
                t.removeAttr("id")
                t.removeAttr("name")
                t.selfClosing = false
                reopen += t.serialize()
            }
            prefix = reopen
            chunkStart = position
            hasText = false
        }

        while let token = scanner.next() {
            switch token {
            case .text(let r):
                if !hasText {
                    for i in r where bytes[i] > 0x20 {
                        hasText = true
                        break
                    }
                }
            case .tag(let t, let r):
                if t.isEnd {
                    var found: Int?
                    var k = stack.count - 1
                    while k >= 0 && k >= stack.count - 64 {
                        if stack[k].name == t.name {
                            found = k
                            break
                        }
                        k -= 1
                    }
                    if let idx = found {
                        pop(to: idx)
                        if blockEnds.contains(t.name) && nonWrappers == 0 {
                            let size = r.upperBound - chunkStart
                            if size >= options.maxChunkBytes && hasText {
                                cut(at: r.upperBound)
                            }
                        }
                    }
                } else {
                    if pClosers.contains(t.name), let last = stack.last, last.name == "p" {
                        popLast()
                    }
                    if t.name == "li", let last = stack.last, last.name == "li" { popLast() }
                    if t.name == "tr", let last = stack.last, last.name == "td" || last.name == "th" { popLast() }
                    if t.name == "tr", let last = stack.last, last.name == "tr" { popLast() }
                    if t.name == "td" || t.name == "th", let last = stack.last, last.name == "td" || last.name == "th" { popLast() }
                    if options.splitAtHeadings && options.headingLevels.contains(t.name) && nonWrappers == 0 {
                        if r.lowerBound - chunkStart >= options.minChunkBytes && hasText {
                            cut(at: r.lowerBound)
                        }
                    }
                    if !t.selfClosing && !t.isVoid {
                        push(t.name, t)
                    }
                    if t.name == "img" || t.name == "svg" || t.name == "image" { hasText = true }
                }
            default:
                break
            }
        }
        var last = prefix
        last += String(decoding: bytes[chunkStart..<bytes.count], as: UTF8.self)
        chunks.append(last)
        return chunks
    }
}
