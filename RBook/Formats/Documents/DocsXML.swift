import Foundation

nonisolated enum DocsXMLNode {
    case element(DocsXMLElement)
    case text(String)
}

nonisolated final class DocsXMLElement {
    let qName: String
    let name: String
    let attributes: [String: String]
    var children: [DocsXMLNode] = []

    init(qName: String, attributes: [String: String]) {
        self.qName = qName
        if let colon = qName.lastIndex(of: ":") {
            self.name = String(qName[qName.index(after: colon)...])
        } else {
            self.name = qName
        }
        self.attributes = attributes
    }

    func attr(_ key: String) -> String? {
        if let v = attributes[key] { return v }
        let local: Substring
        if let colon = key.lastIndex(of: ":") {
            local = key[key.index(after: colon)...]
        } else {
            local = Substring(key)
        }
        for (k, v) in attributes {
            if let colon = k.lastIndex(of: ":") {
                if k[k.index(after: colon)...] == local { return v }
            } else if k == local {
                return v
            }
        }
        return nil
    }

    var elements: [DocsXMLElement] {
        var out: [DocsXMLElement] = []
        out.reserveCapacity(children.count)
        for c in children {
            if case .element(let e) = c { out.append(e) }
        }
        return out
    }

    func first(_ name: String) -> DocsXMLElement? {
        for c in children {
            if case .element(let e) = c, e.name == name { return e }
        }
        return nil
    }

    func all(_ name: String) -> [DocsXMLElement] {
        var out: [DocsXMLElement] = []
        for c in children {
            if case .element(let e) = c, e.name == name { out.append(e) }
        }
        return out
    }

    func path(_ names: String...) -> DocsXMLElement? {
        var current: DocsXMLElement? = self
        for n in names {
            current = current?.first(n)
            if current == nil { return nil }
        }
        return current
    }

    func firstDescendant(_ name: String) -> DocsXMLElement? {
        for c in children {
            if case .element(let child) = c {
                if child.name == name { return child }
                if let found = child.firstDescendant(name) { return found }
            }
        }
        return nil
    }

    func descendants(_ name: String) -> [DocsXMLElement] {
        var out: [DocsXMLElement] = []
        collect(name, into: &out)
        return out
    }

    private func collect(_ name: String, into out: inout [DocsXMLElement]) {
        for c in children {
            if case .element(let child) = c {
                if child.name == name { out.append(child) }
                child.collect(name, into: &out)
            }
        }
    }

    var textContent: String {
        var s = ""
        appendText(to: &s)
        return s
    }

    private func appendText(to s: inout String) {
        for c in children {
            switch c {
            case .text(let t): s += t
            case .element(let e): e.appendText(to: &s)
            }
        }
    }
}

nonisolated final class DocsXMLTreeBuilder: NSObject, XMLParserDelegate {
    static let maxDepth = 160
    private var stack: [DocsXMLElement] = []
    private var root: DocsXMLElement?
    private var pendingText = ""
    private var overflowDepth = 0
    private var elementCount = 0

    static func parse(_ data: Data) -> DocsXMLElement? {
        guard !data.isEmpty else { return nil }
        let builder = DocsXMLTreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        _ = parser.parse()
        builder.flushText()
        return builder.root
    }

    private func flushText() {
        guard !pendingText.isEmpty else { return }
        if let top = stack.last {
            top.children.append(.text(pendingText))
        }
        pendingText = ""
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        guard !Task.isCancelled, elementCount < 500_000 else {
            root = nil
            stack.removeAll()
            parser.abortParsing()
            return
        }
        elementCount += 1
        if overflowDepth > 0 || stack.count >= DocsXMLTreeBuilder.maxDepth {
            overflowDepth += 1
            return
        }
        flushText()
        let element = DocsXMLElement(qName: qName ?? elementName, attributes: attributeDict)
        if let top = stack.last {
            top.children.append(.element(element))
        } else if root == nil {
            root = element
        } else {
            return
        }
        stack.append(element)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if overflowDepth > 0 {
            overflowDepth -= 1
            return
        }
        flushText()
        if !stack.isEmpty { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !stack.isEmpty, overflowDepth == 0 else { return }
        pendingText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard !stack.isEmpty, overflowDepth == 0 else { return }
        pendingText += String(decoding: CDATABlock, as: UTF8.self)
    }
}
