import Foundation

nonisolated struct ReflowChapterText: Sendable {
    let text: String
    let length: Int
    let anchors: [String: Int]
}

nonisolated enum ReflowTextExtractor {
    private static let lt: UInt16 = 0x3C
    private static let gt: UInt16 = 0x3E
    private static let amp: UInt16 = 0x26
    private static let slash: UInt16 = 0x2F
    private static let bang: UInt16 = 0x21
    private static let question: UInt16 = 0x3F
    private static let semicolon: UInt16 = 0x3B
    private static let hash: UInt16 = 0x23
    private static let cr: UInt16 = 0x0D
    private static let lf: UInt16 = 0x0A
    private static let dquote: UInt16 = 0x22
    private static let squote: UInt16 = 0x27
    private static let equals: UInt16 = 0x3D

    private static let skippedElements: Set<String> = ["script", "style", "noscript", "template", "xmp", "iframe", "noembed", "noframes"]

    static func isXMLMime(_ mime: String) -> Bool {
        let m = mime.lowercased()
        return m.contains("xhtml") || m.hasSuffix("/xml") || m.hasSuffix("+xml")
    }

    static func declaredCharset(in data: Data) -> String? {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        for key in ["encoding=", "charset="] {
            var searchRange = head.startIndex..<head.endIndex
            while let r = head.range(of: key, range: searchRange) {
                var i = r.upperBound
                while i < head.endIndex, head[i] == "\"" || head[i] == "'" || head[i] == " " { i = head.index(after: i) }
                var name = ""
                while i < head.endIndex {
                    let c = head[i]
                    if c.isLetter || c.isNumber || c == "-" || c == "_" || c == ":" || c == "." {
                        name.append(c)
                        i = head.index(after: i)
                    } else {
                        break
                    }
                }
                if !name.isEmpty { return name }
                searchRange = r.upperBound..<head.endIndex
            }
        }
        return nil
    }

    static func hasByteOrderMark(_ data: Data) -> Bool {
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF { return true }
        if data.count >= 2 {
            let a = data[data.startIndex], b = data[data.startIndex + 1]
            if (a == 0xFF && b == 0xFE) || (a == 0xFE && b == 0xFF) { return true }
        }
        return false
    }

    static func encoding(forIANAName name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    static func decode(_ data: Data) -> String {
        if data.count >= 3, data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        if data.count >= 2 {
            let a = data[data.startIndex], b = data[data.startIndex + 1]
            if a == 0xFF && b == 0xFE, let s = String(data: data, encoding: .utf16LittleEndian) {
                return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
            }
            if a == 0xFE && b == 0xFF, let s = String(data: data, encoding: .utf16BigEndian) {
                return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
            }
        }
        if let name = declaredCharset(in: data), let enc = encoding(forIANAName: name), enc != .utf8, enc != .ascii {
            if let s = String(data: data, encoding: enc) { return s }
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func extract(_ data: Data, isXML: Bool, ids: Set<String> = []) -> ReflowChapterText {
        extract(decode(data), isXML: isXML, ids: ids)
    }

    static func extract(_ string: String, isXML: Bool, ids: Set<String> = []) -> ReflowChapterText {
        let u = Array(string.utf16)
        let n = u.count
        var out: [UInt16] = []
        out.reserveCapacity(n / 2)
        var anchors: [String: Int] = [:]
        var i = bodyContentStart(u)
        let stop = isXML ? (findCaseInsensitive(u, from: i, "</body") ?? n) : n

        while i < stop {
            let c = u[i]
            if c == lt {
                if matches(u, i, "<!--") {
                    i = (find(u, from: i + 4, "-->") ?? n) + 3
                    continue
                }
                if matches(u, i, "<![CDATA[") {
                    let end = find(u, from: i + 9, "]]>") ?? n
                    if isXML {
                        appendNormalized(u, i + 9, end, into: &out)
                    }
                    i = end + 3
                    continue
                }
                if i + 1 < n, u[i + 1] == bang || u[i + 1] == question {
                    i = (find(u, from: i + 1, ">") ?? n) + 1
                    continue
                }
                var j = i + 1
                var closing = false
                if j < n, u[j] == slash {
                    closing = true
                    j += 1
                }
                let nameStart = j
                while j < n, isNameChar(u[j]) { j += 1 }
                if j == nameStart || !isNameStartChar(u[nameStart]) {
                    out.append(c)
                    i += 1
                    continue
                }
                let name = localName(u, nameStart, j)
                var k = j
                var quote: UInt16 = 0
                while k < n {
                    let ch = u[k]
                    if quote != 0 {
                        if ch == quote { quote = 0 }
                    } else if ch == dquote || ch == squote {
                        quote = ch
                    } else if ch == gt {
                        break
                    }
                    k += 1
                }
                let tagEnd = min(k, n - 1)
                if closing {
                    i = tagEnd + 1
                    continue
                }
                let selfClosing = k > 0 && k < n && u[k - 1] == slash
                if !ids.isEmpty {
                    if let id = attribute("id", in: u, j, tagEnd), ids.contains(id), anchors[id] == nil {
                        anchors[id] = out.count
                    } else if name == "a", let nm = attribute("name", in: u, j, tagEnd), ids.contains(nm), anchors[nm] == nil {
                        anchors[nm] = out.count
                    }
                }
                if skippedElements.contains(name) && !selfClosing {
                    if let close = findCaseInsensitive(u, from: tagEnd + 1, "</" + name) {
                        i = close
                    } else {
                        i = n
                    }
                    continue
                }
                i = tagEnd + 1
                if !isXML && (name == "pre" || name == "listing" || name == "textarea") {
                    if i < n, u[i] == lf {
                        i += 1
                    } else if i + 1 < n, u[i] == cr, u[i + 1] == lf {
                        i += 2
                    } else if i < n, u[i] == cr {
                        i += 1
                    }
                }
                continue
            }
            if c == amp {
                i = decodeEntity(u, i, isXML: isXML, into: &out)
                continue
            }
            if c == cr {
                out.append(lf)
                i += 1
                if i < n, u[i] == lf { i += 1 }
                continue
            }
            out.append(c)
            i += 1
        }
        let text = String(decoding: out, as: UTF16.self)
        return ReflowChapterText(text: text, length: out.count, anchors: anchors)
    }

    static func fragmentText(in data: Data, id: String) -> String? {
        let html = decode(data)
        return fragmentText(inHTML: html, id: id)
    }

    static func fragmentText(inHTML html: String, id: String) -> String? {
        guard !id.isEmpty else { return nil }
        let candidates = ["id=\"\(id)\"", "id='\(id)'", "name=\"\(id)\"", "name='\(id)'"]
        var hit: Range<String.Index>?
        for c in candidates {
            if let r = html.range(of: c), hit == nil || r.lowerBound < hit!.lowerBound {
                hit = r
            }
        }
        guard let attrRange = hit, let tagStart = html[..<attrRange.lowerBound].lastIndex(of: "<") else { return nil }
        let tagName = tagNameAt(html, tagStart)
        if tagName.range(of: "^h[1-6]$", options: .regularExpression) != nil { return nil }
        let blocks = ["p", "li", "aside", "div", "section", "dd", "dt", "blockquote", "td", "article", "footer", "note", "figcaption"]
        var contentRange = innerRange(html, from: tagStart, name: tagName)
        let ownText = contentRange.map { HTMLTextExtractor.plainText(fromHTML: "<body>" + html[$0] + "</body>") } ?? ""
        if !blocks.contains(tagName) || ownText.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
            var best: (start: String.Index, range: Range<String.Index>)?
            for b in blocks {
                var searchEnd = tagStart
                var attempts = 0
                while attempts < 24, let r = html.range(of: "<" + b, options: [.backwards, .caseInsensitive], range: html.startIndex..<searchEnd) {
                    attempts += 1
                    searchEnd = r.lowerBound
                    guard r.upperBound < html.endIndex else { continue }
                    let ch = html[r.upperBound]
                    guard ch == ">" || ch == " " || ch == "\n" || ch == "\t" || ch == "\r" else { continue }
                    if let inner = innerRange(html, from: r.lowerBound, name: b), inner.upperBound > tagStart {
                        if best == nil || r.lowerBound > best!.start {
                            best = (r.lowerBound, inner)
                        }
                        break
                    }
                }
            }
            if let best { contentRange = best.range }
        }
        guard let range = contentRange else { return nil }
        let text = HTMLTextExtractor.plainText(fromHTML: "<body>" + html[range] + "</body>")
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2500 else { return nil }
        return trimmed
    }

    private static func tagNameAt(_ html: String, _ tagStart: String.Index) -> String {
        let nameStart = html.index(after: tagStart)
        var nameEnd = nameStart
        while nameEnd < html.endIndex, html[nameEnd].isLetter || html[nameEnd].isNumber || html[nameEnd] == ":" || html[nameEnd] == "-" {
            nameEnd = html.index(after: nameEnd)
        }
        var name = String(html[nameStart..<nameEnd]).lowercased()
        if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
        return name
    }

    private static func innerRange(_ html: String, from start: String.Index, name: String) -> Range<String.Index>? {
        guard !name.isEmpty, let openEnd = html[start...].firstIndex(of: ">") else { return nil }
        let contentStart = html.index(after: openEnd)
        if openEnd > start, html[html.index(before: openEnd)] == "/" { return contentStart..<contentStart }
        var depth = 1
        var cursor = contentStart
        let open = "<" + name
        let close = "</" + name
        var steps = 0
        while cursor < html.endIndex, steps < 200_000 {
            steps += 1
            guard let next = html[cursor...].firstIndex(of: "<") else { return nil }
            let rest = html[next...]
            if rest.prefix(close.count).lowercased() == close {
                let afterIdx = html.index(next, offsetBy: close.count, limitedBy: html.endIndex) ?? html.endIndex
                if afterIdx == html.endIndex || html[afterIdx] == ">" || html[afterIdx].isWhitespace {
                    depth -= 1
                    if depth == 0 { return contentStart..<next }
                }
            } else if rest.prefix(open.count).lowercased() == open {
                let afterIdx = html.index(next, offsetBy: open.count, limitedBy: html.endIndex) ?? html.endIndex
                if afterIdx < html.endIndex, html[afterIdx] == ">" || html[afterIdx].isWhitespace,
                   let tagClose = html[afterIdx...].firstIndex(of: ">"), html[html.index(before: tagClose)] != "/" {
                    depth += 1
                }
            }
            cursor = html.index(after: next)
        }
        return nil
    }

    private static func bodyContentStart(_ u: [UInt16]) -> Int {
        var from = 0
        while let b = findCaseInsensitive(u, from: from, "<body") {
            let after = b + 5
            if after >= u.count { return u.count }
            let c = u[after]
            if c == gt || c == 0x20 || c == 0x09 || c == lf || c == cr || c == slash {
                var k = after
                var quote: UInt16 = 0
                while k < u.count {
                    let ch = u[k]
                    if quote != 0 {
                        if ch == quote { quote = 0 }
                    } else if ch == dquote || ch == squote {
                        quote = ch
                    } else if ch == gt {
                        break
                    }
                    k += 1
                }
                return min(k + 1, u.count)
            }
            from = after
        }
        if let h = findCaseInsensitive(u, from: 0, "</head") {
            return (find(u, from: h, ">") ?? h) + 1
        }
        return 0
    }

    private static func decodeEntity(_ u: [UInt16], _ start: Int, isXML: Bool, into out: inout [UInt16]) -> Int {
        let n = u.count
        var j = start + 1
        if j < n, u[j] == hash {
            j += 1
            var hex = false
            if j < n, u[j] == 0x78 || u[j] == 0x58 {
                hex = true
                j += 1
            }
            var value: UInt32 = 0
            let digitsStart = j
            while j < n, j - digitsStart < 8 {
                let ch = u[j]
                if ch >= 0x30 && ch <= 0x39 {
                    value = value &* (hex ? 16 : 10) &+ UInt32(ch - 0x30)
                } else if hex, ch >= 0x61 && ch <= 0x66 {
                    value = value &* 16 &+ UInt32(ch - 0x61 + 10)
                } else if hex, ch >= 0x41 && ch <= 0x46 {
                    value = value &* 16 &+ UInt32(ch - 0x41 + 10)
                } else {
                    break
                }
                j += 1
            }
            if j == digitsStart {
                out.append(amp)
                return start + 1
            }
            if j < n, u[j] == semicolon { j += 1 }
            appendScalar(remapNumeric(value, isXML: isXML), into: &out)
            return j
        }
        let nameStart = j
        while j < n, j - nameStart < 32, isAlnum(u[j]) { j += 1 }
        if j > nameStart {
            let name = String(decoding: u[nameStart..<j], as: UTF16.self)
            if j < n, u[j] == semicolon, let scalar = entityTable[name] {
                appendScalar(scalar, into: &out)
                return j + 1
            }
            if !isXML, let scalar = legacyEntities[name] {
                appendScalar(scalar, into: &out)
                return j
            }
        }
        out.append(amp)
        return start + 1
    }

    private static func remapNumeric(_ value: UInt32, isXML: Bool) -> UInt32 {
        if value == 0 || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) { return 0xFFFD }
        if !isXML, value >= 0x80, value <= 0x9F, let mapped = windows1252[value] { return mapped }
        if value == 0x0D { return 0x0D }
        return value
    }

    private static func appendScalar(_ value: UInt32, into out: inout [UInt16]) {
        guard let scalar = Unicode.Scalar(value) else {
            out.append(0xFFFD)
            return
        }
        out.append(contentsOf: String(Character(scalar)).utf16)
    }

    private static func appendNormalized(_ u: [UInt16], _ from: Int, _ to: Int, into out: inout [UInt16]) {
        var i = from
        let end = min(to, u.count)
        while i < end {
            let c = u[i]
            if c == cr {
                out.append(lf)
                i += 1
                if i < end, u[i] == lf { i += 1 }
                continue
            }
            out.append(c)
            i += 1
        }
    }

    private static func attribute(_ name: String, in u: [UInt16], _ from: Int, _ to: Int) -> String? {
        let key = Array(name.utf16)
        var i = from
        while i < to {
            while i < to, isSpace(u[i]) || u[i] == slash { i += 1 }
            let ns = i
            while i < to, !isSpace(u[i]), u[i] != equals, u[i] != gt, u[i] != slash { i += 1 }
            let attrName = Array(u[ns..<i])
            while i < to, isSpace(u[i]) { i += 1 }
            var value: [UInt16]?
            if i < to, u[i] == equals {
                i += 1
                while i < to, isSpace(u[i]) { i += 1 }
                if i < to, u[i] == dquote || u[i] == squote {
                    let q = u[i]
                    i += 1
                    let vs = i
                    while i < to, u[i] != q { i += 1 }
                    value = Array(u[vs..<min(i, to)])
                    i += 1
                } else {
                    let vs = i
                    while i < to, !isSpace(u[i]), u[i] != gt { i += 1 }
                    value = Array(u[vs..<i])
                }
            }
            if attrName.count == key.count, zip(attrName, key).allSatisfy({ lower($0) == $1 }) {
                if let value {
                    var decoded: [UInt16] = []
                    var k = 0
                    while k < value.count {
                        if value[k] == amp {
                            k = decodeEntity(value, k, isXML: false, into: &decoded)
                        } else {
                            decoded.append(value[k])
                            k += 1
                        }
                    }
                    return String(decoding: decoded, as: UTF16.self)
                }
                return ""
            }
            if ns == i { i += 1 }
        }
        return nil
    }

    private static func localName(_ u: [UInt16], _ from: Int, _ to: Int) -> String {
        var start = from
        for k in from..<to where u[k] == 0x3A { start = k + 1 }
        var scalars: [UInt16] = []
        scalars.reserveCapacity(to - start)
        for k in start..<to { scalars.append(lower(u[k])) }
        return String(decoding: scalars, as: UTF16.self)
    }

    private static func lower(_ c: UInt16) -> UInt16 {
        (c >= 0x41 && c <= 0x5A) ? c + 32 : c
    }

    private static func isSpace(_ c: UInt16) -> Bool {
        c == 0x20 || c == 0x09 || c == lf || c == cr || c == 0x0C
    }

    private static func isAlnum(_ c: UInt16) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
    }

    private static func isNameStartChar(_ c: UInt16) -> Bool {
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F || c > 0x7F
    }

    private static func isNameChar(_ c: UInt16) -> Bool {
        isAlnum(c) || c == 0x2D || c == 0x5F || c == 0x3A || c == 0x2E || c > 0x7F
    }

    private static func matches(_ u: [UInt16], _ at: Int, _ pattern: String) -> Bool {
        var k = at
        for p in pattern.utf16 {
            if k >= u.count || u[k] != p { return false }
            k += 1
        }
        return true
    }

    private static func find(_ u: [UInt16], from: Int, _ pattern: String) -> Int? {
        let p = Array(pattern.utf16)
        guard let first = p.first, from < u.count else { return nil }
        var i = max(0, from)
        let last = u.count - p.count
        while i <= last {
            if u[i] == first {
                var ok = true
                for k in 1..<p.count where u[i + k] != p[k] {
                    ok = false
                    break
                }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    private static func findCaseInsensitive(_ u: [UInt16], from: Int, _ pattern: String) -> Int? {
        let p = Array(pattern.lowercased().utf16)
        guard let first = p.first, from < u.count else { return nil }
        var i = max(0, from)
        let last = u.count - p.count
        while i <= last {
            if lower(u[i]) == first {
                var ok = true
                for k in 1..<p.count where lower(u[i + k]) != p[k] {
                    ok = false
                    break
                }
                if ok { return i }
            }
            i += 1
        }
        return nil
    }

    private static let windows1252: [UInt32: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
        0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018,
        0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC,
        0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178
    ]

    private static let legacyEntities: [String: UInt32] = [
        "amp": 38, "lt": 60, "gt": 62, "quot": 34, "nbsp": 160, "copy": 169, "reg": 174,
        "AMP": 38, "LT": 60, "GT": 62, "QUOT": 34, "COPY": 169, "REG": 174
    ]

    static let entityTable: [String: UInt32] = {
        var t: [String: UInt32] = [
            "quot": 34, "amp": 38, "apos": 39, "lt": 60, "gt": 62, "OElig": 338, "oelig": 339, "Scaron": 352,
            "scaron": 353, "Yuml": 376, "fnof": 402, "circ": 710, "tilde": 732, "ensp": 8194, "emsp": 8195,
            "thinsp": 8201, "zwnj": 8204, "zwj": 8205, "lrm": 8206, "rlm": 8207, "hyphen": 8208, "dash": 8208,
            "ndash": 8211, "mdash": 8212, "horbar": 8213, "lsquo": 8216, "rsquo": 8217, "rsquor": 8217,
            "sbquo": 8218, "ldquo": 8220, "rdquo": 8221, "rdquor": 8221, "bdquo": 8222, "dagger": 8224,
            "Dagger": 8225, "bull": 8226, "bullet": 8226, "hellip": 8230, "mldr": 8230, "permil": 8240,
            "prime": 8242, "Prime": 8243, "lsaquo": 8249, "rsaquo": 8250, "oline": 8254, "frasl": 8260,
            "euro": 8364, "image": 8465, "weierp": 8472, "numero": 8470, "real": 8476, "trade": 8482,
            "TRADE": 8482, "alefsym": 8501, "larr": 8592, "uarr": 8593, "rarr": 8594, "darr": 8595,
            "harr": 8596, "crarr": 8629, "lArr": 8656, "uArr": 8657, "rArr": 8658, "dArr": 8659, "hArr": 8660,
            "forall": 8704, "part": 8706, "exist": 8707, "empty": 8709, "nabla": 8711, "isin": 8712,
            "notin": 8713, "ni": 8715, "prod": 8719, "sum": 8721, "minus": 8722, "lowast": 8727, "radic": 8730,
            "prop": 8733, "infin": 8734, "ang": 8736, "and": 8743, "or": 8744, "cap": 8745, "cup": 8746,
            "int": 8747, "there4": 8756, "sim": 8764, "cong": 8773, "asymp": 8776, "ne": 8800, "equiv": 8801,
            "le": 8804, "ge": 8805, "sub": 8834, "sup": 8835, "nsub": 8836, "sube": 8838, "supe": 8839,
            "oplus": 8853, "otimes": 8855, "perp": 8869, "sdot": 8901, "lceil": 8968, "rceil": 8969,
            "lfloor": 8970, "rfloor": 8971, "lang": 10216, "rang": 10217, "loz": 9674, "spades": 9824,
            "clubs": 9827, "hearts": 9829, "diams": 9830, "starf": 9733, "star": 9734, "check": 10003,
            "cross": 10007, "frac13": 8531, "frac23": 8532, "frac15": 8533, "frac18": 8539, "half": 189,
            "NewLine": 10, "Tab": 9, "excl": 33, "num": 35, "dollar": 36, "percnt": 37, "lpar": 40,
            "rpar": 41, "ast": 42, "plus": 43, "comma": 44, "period": 46, "sol": 47, "colon": 58, "semi": 59,
            "equals": 61, "quest": 63, "commat": 64, "lsqb": 91, "lbrack": 91, "bsol": 92, "rsqb": 93,
            "rbrack": 93, "Hat": 94, "lowbar": 95, "grave": 96, "lcub": 123, "lbrace": 123, "verbar": 124,
            "vert": 124, "rcub": 125, "rbrace": 125, "nbhy": 8209, "ZeroWidthSpace": 8203, "NoBreak": 8288,
            "hairsp": 8202, "puncsp": 8200, "numsp": 8199, "emsp13": 8196, "emsp14": 8197, "nobreak": 8288,
            "laquo": 171, "raquo": 187, "shy": 173, "nbsp": 160, "copy": 169, "reg": 174, "deg": 176,
            "middot": 183, "centerdot": 183, "times": 215, "divide": 247, "plusmn": 177, "pm": 177,
            "sect": 167, "para": 182, "micro": 181, "iexcl": 161, "iquest": 191
        ]
        let latin1 = [
            "nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect", "uml", "copy", "ordf", "laquo",
            "not", "shy", "reg", "macr", "deg", "plusmn", "sup2", "sup3", "acute", "micro", "para", "middot",
            "cedil", "sup1", "ordm", "raquo", "frac14", "frac12", "frac34", "iquest", "Agrave", "Aacute",
            "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil", "Egrave", "Eacute", "Ecirc", "Euml",
            "Igrave", "Iacute", "Icirc", "Iuml", "ETH", "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml",
            "times", "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig", "agrave",
            "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil", "egrave", "eacute", "ecirc",
            "euml", "igrave", "iacute", "icirc", "iuml", "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde",
            "ouml", "divide", "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml"
        ]
        for (k, name) in latin1.enumerated() { t[name] = UInt32(160 + k) }
        let greekUpper = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Iota", "Kappa", "Lambda", "Mu", "Nu", "Xi", "Omicron", "Pi", "Rho", "", "Sigma", "Tau", "Upsilon", "Phi", "Chi", "Psi", "Omega"]
        for (k, name) in greekUpper.enumerated() where !name.isEmpty { t[name] = UInt32(913 + k) }
        let greekLower = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi", "rho", "sigmaf", "sigma", "tau", "upsilon", "phi", "chi", "psi", "omega"]
        for (k, name) in greekLower.enumerated() { t[name] = UInt32(945 + k) }
        t["thetasym"] = 977
        t["upsih"] = 978
        t["piv"] = 982
        return t
    }()
}
