import Foundation

nonisolated enum BooksXMLNode {
    case element(BooksXMLElement)
    case text(String)
}

nonisolated final class BooksXMLElement: @unchecked Sendable {
    let name: String
    let qualifiedName: String
    let attributes: [String: String]
    fileprivate(set) var children: [BooksXMLNode] = []

    init(qualifiedName: String, attributes: [String: String]) {
        self.qualifiedName = qualifiedName
        self.name = BooksXMLElement.localName(qualifiedName)
        self.attributes = attributes
    }

    static func localName(_ qualified: String) -> String {
        if let colon = qualified.lastIndex(of: ":") {
            return String(qualified[qualified.index(after: colon)...]).lowercased()
        }
        return qualified.lowercased()
    }

    func attr(_ key: String) -> String? {
        if let v = attributes[key] { return v }
        let target = key.lowercased()
        let targetLocal = BooksXMLElement.localName(key)
        var fallback: String?
        for (k, v) in attributes {
            let lower = k.lowercased()
            if lower == target { return v }
            if fallback == nil, BooksXMLElement.localName(k) == targetLocal { fallback = v }
        }
        return fallback
    }

    var elements: [BooksXMLElement] {
        children.compactMap { node in
            if case .element(let e) = node { return e }
            return nil
        }
    }

    func child(_ name: String) -> BooksXMLElement? {
        let n = name.lowercased()
        for node in children {
            if case .element(let e) = node, e.name == n { return e }
        }
        return nil
    }

    func children(named name: String) -> [BooksXMLElement] {
        let n = name.lowercased()
        return elements.filter { $0.name == n }
    }

    func descendants(_ name: String) -> [BooksXMLElement] {
        let n = name.lowercased()
        var result: [BooksXMLElement] = []
        var stack: [BooksXMLElement] = [self]
        while let current = stack.popLast() {
            let kids = current.elements
            for kid in kids.reversed() { stack.append(kid) }
            if current !== self, current.name == n { result.append(current) }
        }
        return result
    }

    func firstDescendant(_ name: String) -> BooksXMLElement? {
        let n = name.lowercased()
        return firstDescendant { $0.name == n }
    }

    func firstDescendant(where predicate: (BooksXMLElement) -> Bool) -> BooksXMLElement? {
        var stack: [BooksXMLElement] = elements.reversed()
        while let current = stack.popLast() {
            if predicate(current) { return current }
            for kid in current.elements.reversed() { stack.append(kid) }
        }
        return nil
    }

    var text: String {
        var out = ""
        appendText(into: &out)
        return out
    }

    var collapsedText: String { BooksText.collapse(text) }

    private func appendText(into out: inout String) {
        for node in children {
            switch node {
            case .text(let t): out += t
            case .element(let e): e.appendText(into: &out)
            }
        }
    }
}

nonisolated final class BooksXMLTreeBuilder: NSObject, XMLParserDelegate {
    private(set) var root: BooksXMLElement?
    private var stack: [BooksXMLElement] = []
    private var pendingText = ""
    private(set) var failed = false
    private(set) var elementCount = 0
    private(set) var exceededLimit = false

    private func flushText() {
        guard !pendingText.isEmpty else { return }
        stack.last?.children.append(.text(pendingText))
        pendingText = ""
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard !Task.isCancelled, stack.count < 256, elementCount < 500_000 else {
            exceededLimit = true
            failed = true
            root = nil
            stack.removeAll()
            pendingText = ""
            parser.abortParsing()
            return
        }
        flushText()
        let element = BooksXMLElement(qualifiedName: elementName, attributes: attributeDict)
        elementCount += 1
        if let parent = stack.last {
            parent.children.append(.element(element))
        } else if root == nil {
            root = element
        } else {
            return
        }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        flushText()
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !stack.isEmpty else { return }
        pendingText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard !stack.isEmpty else { return }
        pendingText += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        failed = true
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        flushText()
    }

    func finish() {
        flushText()
        stack.removeAll()
    }
}

nonisolated enum BooksXML {
    static func parse(_ data: Data) -> BooksXMLElement? {
        guard !data.isEmpty else { return nil }
        let first = run(data)
        if first.exceededLimit { return nil }
        if !first.failed, first.root != nil { return first.root }
        let sanitized = sanitize(data)
        let second = run(sanitized)
        if second.exceededLimit { return nil }
        if !second.failed, second.root != nil { return second.root }
        if second.elementCount >= first.elementCount { return second.root ?? first.root }
        return first.root ?? second.root
    }

    static func isWellFormed(_ data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        let delegate = BooksXMLValidator()
        parser.delegate = delegate
        let ok = parser.parse()
        return ok && !delegate.failed
    }

    private static func run(_ data: Data) -> BooksXMLTreeBuilder {
        let builder = BooksXMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        _ = parser.parse()
        builder.finish()
        return builder
    }

    static func sanitize(_ data: Data) -> Data {
        var bytes = [UInt8](BooksTextEncoding.utf8XMLData(data))
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { bytes.removeFirst(3) }
        removeDoctype(&bytes)
        return Data(sanitizeBytes(bytes))
    }

    private static func removeDoctype(_ bytes: inout [UInt8]) {
        let marker: [UInt8] = Array("<!doctype".utf8)
        let limit = min(bytes.count, 4096)
        guard limit >= marker.count else { return }
        var start: Int?
        var i = 0
        while i + marker.count <= limit {
            var match = true
            for k in 0..<marker.count {
                var c = bytes[i + k]
                if c >= 0x41 && c <= 0x5A { c += 0x20 }
                if c != marker[k] {
                    match = false
                    break
                }
            }
            if match {
                start = i
                break
            }
            i += 1
        }
        guard let start else { return }
        var depth = 0
        var j = start + marker.count
        while j < bytes.count {
            let c = bytes[j]
            if c == 0x5B {
                depth += 1
            } else if c == 0x5D {
                depth -= 1
            } else if c == 0x3E && depth <= 0 {
                bytes.removeSubrange(start...j)
                return
            }
            j += 1
        }
    }

    static func sanitizeBytes(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 64)
        let n = bytes.count
        var i = 0
        let amp: [UInt8] = Array("&amp;".utf8)
        while i < n {
            let b = bytes[i]
            if b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0D {
                i += 1
                continue
            }
            if b == 0xEF, i + 2 < n, bytes[i + 1] == 0xBF, bytes[i + 2] == 0xBE || bytes[i + 2] == 0xBF {
                i += 3
                continue
            }
            if b == 0x26 {
                var j = i + 1
                while j < n, j - i <= 32 {
                    let d = bytes[j]
                    let isName = (d >= 0x30 && d <= 0x39) || (d >= 0x41 && d <= 0x5A) || (d >= 0x61 && d <= 0x7A) || d == 0x23 || d == 0x5F || d == 0x2D || d == 0x2E
                    if !isName { break }
                    j += 1
                }
                if j < n, bytes[j] == 0x3B, j > i + 1 {
                    let name = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                    if name.hasPrefix("#") {
                        let body = name.dropFirst()
                        let code: UInt32?
                        if body.hasPrefix("x") || body.hasPrefix("X") {
                            code = UInt32(body.dropFirst(), radix: 16)
                        } else {
                            code = UInt32(body)
                        }
                        if let code, isValidXMLChar(code) {
                            out.append(contentsOf: bytes[i...j])
                        }
                        i = j + 1
                        continue
                    }
                    if name == "amp" || name == "lt" || name == "gt" || name == "quot" || name == "apos" {
                        out.append(contentsOf: bytes[i...j])
                        i = j + 1
                        continue
                    }
                    if let code = BooksHTMLEntities.table[name] ?? BooksHTMLEntities.table[name.lowercased()] {
                        out.append(contentsOf: Array("&#\(code);".utf8))
                        i = j + 1
                        continue
                    }
                }
                out.append(contentsOf: amp)
                i += 1
                continue
            }
            out.append(b)
            i += 1
        }
        return out
    }

    static func isValidXMLChar(_ code: UInt32) -> Bool {
        if code == 0x9 || code == 0xA || code == 0xD { return true }
        if code >= 0x20 && code <= 0xD7FF { return true }
        if code >= 0xE000 && code <= 0xFFFD { return true }
        if code >= 0x10000 && code <= 0x10FFFF { return true }
        return false
    }
}

nonisolated final class BooksXMLValidator: NSObject, XMLParserDelegate {
    private(set) var failed = false

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        failed = true
    }
}

nonisolated enum BooksHTMLEntities {
    static let table: [String: Int] = {
        var t: [String: Int] = [:]
        let latin1 = ["nbsp", "iexcl", "cent", "pound", "curren", "yen", "brvbar", "sect", "uml", "copy", "ordf", "laquo", "not", "shy", "reg", "macr", "deg", "plusmn", "sup2", "sup3", "acute", "micro", "para", "middot", "cedil", "sup1", "ordm", "raquo", "frac14", "frac12", "frac34", "iquest", "Agrave", "Aacute", "Acirc", "Atilde", "Auml", "Aring", "AElig", "Ccedil", "Egrave", "Eacute", "Ecirc", "Euml", "Igrave", "Iacute", "Icirc", "Iuml", "ETH", "Ntilde", "Ograve", "Oacute", "Ocirc", "Otilde", "Ouml", "times", "Oslash", "Ugrave", "Uacute", "Ucirc", "Uuml", "Yacute", "THORN", "szlig", "agrave", "aacute", "acirc", "atilde", "auml", "aring", "aelig", "ccedil", "egrave", "eacute", "ecirc", "euml", "igrave", "iacute", "icirc", "iuml", "eth", "ntilde", "ograve", "oacute", "ocirc", "otilde", "ouml", "divide", "oslash", "ugrave", "uacute", "ucirc", "uuml", "yacute", "thorn", "yuml"]
        for (i, name) in latin1.enumerated() { t[name] = 160 + i }
        let greekUpper = ["Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Iota", "Kappa", "Lambda", "Mu", "Nu", "Xi", "Omicron", "Pi", "Rho"]
        for (i, name) in greekUpper.enumerated() { t[name] = 913 + i }
        let greekUpper2 = ["Sigma", "Tau", "Upsilon", "Phi", "Chi", "Psi", "Omega"]
        for (i, name) in greekUpper2.enumerated() { t[name] = 931 + i }
        let greekLower = ["alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "nu", "xi", "omicron", "pi", "rho", "sigmaf", "sigma", "tau", "upsilon", "phi", "chi", "psi", "omega"]
        for (i, name) in greekLower.enumerated() { t[name] = 945 + i }
        let extra: [String: Int] = [
            "OElig": 338, "oelig": 339, "Scaron": 352, "scaron": 353, "Yuml": 376, "fnof": 402, "circ": 710, "tilde": 732,
            "thetasym": 977, "upsih": 978, "piv": 982, "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205,
            "lrm": 8206, "rlm": 8207, "ndash": 8211, "mdash": 8212, "lsquo": 8216, "rsquo": 8217, "sbquo": 8218, "ldquo": 8220,
            "rdquo": 8221, "bdquo": 8222, "dagger": 8224, "Dagger": 8225, "bull": 8226, "hellip": 8230, "permil": 8240, "prime": 8242,
            "Prime": 8243, "lsaquo": 8249, "rsaquo": 8250, "oline": 8254, "frasl": 8260, "euro": 8364, "image": 8465, "weierp": 8472,
            "real": 8476, "trade": 8482, "alefsym": 8501, "larr": 8592, "uarr": 8593, "rarr": 8594, "darr": 8595, "harr": 8596,
            "crarr": 8629, "lArr": 8656, "uArr": 8657, "rArr": 8658, "dArr": 8659, "hArr": 8660, "forall": 8704, "part": 8706,
            "exist": 8707, "empty": 8709, "nabla": 8711, "isin": 8712, "notin": 8713, "ni": 8715, "prod": 8719, "sum": 8721,
            "minus": 8722, "lowast": 8727, "radic": 8730, "prop": 8733, "infin": 8734, "ang": 8736, "and": 8743, "or": 8744,
            "cap": 8745, "cup": 8746, "int": 8747, "there4": 8756, "sim": 8764, "cong": 8773, "asymp": 8776, "ne": 8800,
            "equiv": 8801, "le": 8804, "ge": 8805, "sub": 8834, "sup": 8835, "nsub": 8836, "sube": 8838, "supe": 8839,
            "oplus": 8853, "otimes": 8855, "perp": 8869, "sdot": 8901, "lceil": 8968, "rceil": 8969, "lfloor": 8970, "rfloor": 8971,
            "lang": 9001, "rang": 9002, "loz": 9674, "spades": 9824, "clubs": 9827, "hearts": 9829, "diams": 9830,
            "nbhy": 8209, "hyphen": 8208, "numero": 8470, "apos": 39
        ]
        for (k, v) in extra { t[k] = v }
        return t
    }()
}
