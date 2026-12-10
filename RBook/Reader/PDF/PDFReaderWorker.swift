import Foundation
import UIKit
import PDFKit
import NaturalLanguage

nonisolated struct PDFReaderBox<Value>: @unchecked Sendable {
    let value: Value
}

nonisolated struct PDFReaderRawMatch: Sendable {
    var pageIndex: Int
    var location: Int
    var length: Int
    var offset: Double
    var snippetBefore: String
    var match: String
    var snippetAfter: String
    var pageLabel: String?
}

nonisolated struct PDFReaderSentence: Sendable {
    var pageIndex: Int
    var start: Int
    var end: Int
    var ordinal: Int
    var text: String
    var offset: Double
    var language: String?
}

nonisolated final class PDFReaderDocumentWorker: @unchecked Sendable {
    private let url: URL
    private let lock = NSRecursiveLock()
    private let stateLock = NSLock()
    private var document: PDFDocument?
    private var password: String?
    private var openFailed = false
    private var searchToken = 0
    private var useGeneration = 0
    private var resetGeneration = 0
    private var documentGeneration = 0
    private static let idleLifetime: Double = 45

    init(url: URL) {
        self.url = url
    }

    func setPassword(_ value: String?) {
        stateLock.withLock {
            password = value
            resetGeneration &+= 1
        }
    }

    func releaseDocument() {
        let generation = stateLock.withLock {
            resetGeneration &+= 1
            return resetGeneration
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.release(resetGeneration: generation)
        }
    }

    private func release(resetGeneration generation: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard stateLock.withLock({ resetGeneration == generation }) else { return }
        document = nil
        openFailed = false
        documentGeneration = generation
    }

    func releaseWhenIdle() {
        let generation = stateLock.withLock { useGeneration }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.idleLifetime) { [weak self] in
            self?.release(ifUnusedSince: generation)
        }
    }

    private func release(ifUnusedSince generation: Int) {
        lock.lock()
        if stateLock.withLock({ useGeneration == generation }) {
            document = nil
            openFailed = false
        }
        lock.unlock()
    }

    func withDocument<T>(_ body: (PDFDocument) -> T?) -> T? {
        lock.lock()
        defer { lock.unlock() }
        let state = stateLock.withLock {
            useGeneration &+= 1
            return (resetGeneration, password)
        }
        if documentGeneration != state.0 {
            document = nil
            openFailed = false
            documentGeneration = state.0
        }
        if document == nil && !openFailed {
            document = PDFDocument(url: url)
            if document == nil { openFailed = true }
        }
        guard let doc = document else { return nil }
        if doc.isLocked {
            guard let password = state.1, doc.unlock(withPassword: password) else { return nil }
        }
        return body(doc)
    }

    func nextSearchToken() -> Int {
        stateLock.withLock {
            searchToken &+= 1
            return searchToken
        }
    }

    func isCurrentSearch(_ token: Int) -> Bool {
        stateLock.withLock { token == searchToken }
    }

    @concurrent func search(_ query: String, token: Int, maxResults: Int) async -> [PDFReaderRawMatch] {
        var results: [PDFReaderRawMatch] = []
        var previous: PDFSelection?
        var searchDocument: ObjectIdentifier?
        var lastPage = -1
        var lastLocation = -1
        var lastLength = 0
        var cachedPageIndex = -1
        var cachedString: NSString = ""
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        while results.count < maxResults {
            if Task.isCancelled || !isCurrentSearch(token) { return [] }
            let step: PDFReaderRawMatch?? = withDocument { doc -> PDFReaderRawMatch?? in
                let identity = ObjectIdentifier(doc)
                if let searchDocument, searchDocument != identity {
                    previous = nil
                    cachedPageIndex = -1
                    if lastPage >= 0, let page = doc.page(at: lastPage), lastLocation >= 0, lastLocation + max(1, lastLength) <= page.numberOfCharacters {
                        previous = page.selection(for: NSRange(location: lastLocation, length: max(1, lastLength)))
                    }
                }
                searchDocument = identity
                guard let found = doc.findString(query, fromSelection: previous, withOptions: options) else { return .some(nil) }
                previous = found
                guard let page = found.pages.first else { return .some(nil) }
                let pageIndex = doc.index(for: page)
                guard pageIndex != NSNotFound else { return .some(nil) }
                let range = found.range(at: 0, on: page)
                guard range.location != NSNotFound else { return .some(nil) }
                if pageIndex < lastPage || (pageIndex == lastPage && range.location <= lastLocation) { return .some(nil) }
                lastPage = pageIndex
                lastLocation = range.location
                lastLength = range.length
                if cachedPageIndex != pageIndex {
                    cachedPageIndex = pageIndex
                    cachedString = (page.string ?? "") as NSString
                }
                let box = page.bounds(for: .cropBox)
                let rect = found.bounds(for: page)
                var offset = 0.0
                if box.height > 0, !rect.isNull {
                    offset = Double(max(0, min(0.999, (box.maxY - rect.maxY) / box.height)))
                }
                let snippet = PDFReaderText.snippet(in: cachedString, range: range, radius: 40)
                var label = page.label
                if label == String(pageIndex + 1) { label = nil }
                return .some(PDFReaderRawMatch(pageIndex: pageIndex, location: range.location, length: range.length, offset: offset, snippetBefore: snippet.before, match: snippet.match.isEmpty ? (found.string ?? query) : snippet.match, snippetAfter: snippet.after, pageLabel: label))
            }
            guard let step, let match = step else { break }
            results.append(match)
            if results.count % 64 == 0 { await Task.yield() }
        }
        releaseWhenIdle()
        return results
    }

    @concurrent func pageNumbering() async -> PDFReaderPageNumbering {
        let result = withDocument { doc in
            PDFReaderPageNumberDetector.detect(in: doc, isCancelled: { Task.isCancelled })
        } ?? .none
        releaseDocument()
        return result
    }

    @concurrent func sentences(fromPage startPage: Int, textOffset: Int, maxCount: Int) async -> [PDFReaderSentence] {
        var output: [PDFReaderSentence] = []
        var page = max(0, startPage)
        var emptyPagesInRow = 0
        let total = withDocument { $0.pageCount } ?? 0
        while page < total && output.count < maxCount && emptyPagesInRow < 40 {
            if Task.isCancelled { break }
            let pageIndex = page
            let minOffset = pageIndex == startPage ? max(0, textOffset) : 0
            let items: [PDFReaderSentence] = withDocument { doc -> [PDFReaderSentence]? in
                guard let pdfPage = doc.page(at: pageIndex), let raw = pdfPage.string, !raw.isEmpty else { return [] }
                let box = pdfPage.bounds(for: .cropBox)
                let language = NLLanguageRecognizer.dominantLanguage(for: raw)?.rawValue
                let tokenizer = NLTokenizer(unit: .sentence)
                tokenizer.string = raw
                var list: [PDFReaderSentence] = []
                var ordinal = 0
                tokenizer.enumerateTokens(in: raw.startIndex..<raw.endIndex) { range, _ in
                    let ns = NSRange(range, in: raw)
                    ordinal += 1
                    guard ns.location + ns.length > minOffset else { return true }
                    let cleaned = PDFReaderText.speakable(String(raw[range]))
                    guard cleaned.contains(where: { $0.isLetter || $0.isNumber }) else { return true }
                    var offset = 0.0
                    if box.height > 0, let sel = pdfPage.selection(for: ns) {
                        let rect = sel.bounds(for: pdfPage)
                        if !rect.isNull { offset = Double(max(0, min(0.999, (box.maxY - rect.maxY) / box.height))) }
                    }
                    list.append(PDFReaderSentence(pageIndex: pageIndex, start: ns.location, end: ns.location + ns.length, ordinal: ordinal, text: cleaned, offset: offset, language: language))
                    return true
                }
                return list
            } ?? []
            if items.isEmpty {
                emptyPagesInRow += 1
            } else {
                emptyPagesInRow = 0
                if let last = output.last, let first = items.first, last.pageIndex == pageIndex - 1, PDFReaderText.continuesSentence(previous: last.text, next: first.text) {
                    output[output.count - 1].text = PDFReaderText.join(last.text, first.text)
                    output.append(contentsOf: items.dropFirst())
                } else {
                    output.append(contentsOf: items)
                }
            }
            page += 1
            await Task.yield()
        }
        releaseWhenIdle()
        return Array(output.prefix(maxCount))
    }

    @concurrent func thumbnail(at index: Int, maxSize: CGSize) async -> PDFReaderBox<UIImage>? {
        let image: UIImage? = withDocument { doc in
            guard let page = doc.page(at: index) else { return nil }
            let box = page.bounds(for: .cropBox)
            guard box.width > 0, box.height > 0, maxSize.width > 0, maxSize.height > 0 else { return nil }
            let rotated = page.rotation % 180 != 0
            let w = rotated ? box.height : box.width
            let h = rotated ? box.width : box.height
            let scale = min(maxSize.width / w, maxSize.height / h)
            let size = CGSize(width: max(1, floor(w * scale)), height: max(1, floor(h * scale)))
            return page.thumbnail(of: size, for: .cropBox)
        }
        releaseWhenIdle()
        return image.map { PDFReaderBox(value: $0) }
    }

    @concurrent func contentBounds(for indices: [Int]) async -> [Int: CGRect] {
        var output: [Int: CGRect] = [:]
        for index in indices {
            if Task.isCancelled { break }
            let rect: CGRect? = withDocument { doc in
                guard let page = doc.page(at: index), let cgPage = page.pageRef else { return nil }
                return PDFReaderContentAnalyzer.contentRect(of: cgPage, box: page.bounds(for: .cropBox))
            }
            if let rect { output[index] = rect }
        }
        releaseWhenIdle()
        return output
    }

    @concurrent func imageRegions(for index: Int) async -> [CGRect] {
        let rects = withDocument { doc -> [CGRect]? in
            guard let page = doc.page(at: index), let cgPage = page.pageRef else { return [] }
            return PDFReaderImageScanner.imageRects(in: cgPage)
        } ?? []
        releaseWhenIdle()
        return rects
    }
}

nonisolated enum PDFReaderText {
    static func snippet(in string: NSString, range: NSRange, radius: Int) -> (before: String, match: String, after: String) {
        let length = string.length
        guard range.location != NSNotFound, range.location + range.length <= length else { return ("", "", "") }
        let beforeStart = max(0, range.location - radius)
        let afterEnd = min(length, range.location + range.length + radius)
        var before = collapse(string.substring(with: NSRange(location: beforeStart, length: range.location - beforeStart)))
        var after = collapse(string.substring(with: NSRange(location: range.location + range.length, length: afterEnd - range.location - range.length)))
        if beforeStart > 0 { before = "…" + before.trimmingCharacters(in: .whitespaces) }
        if afterEnd < length { after = after.trimmingCharacters(in: .whitespaces) + "…" }
        let match = collapse(string.substring(with: range))
        return (before, match, after)
    }

    static func collapse(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var lastWasSpace = false
        for ch in text {
            if ch.isWhitespace || ch.isNewline {
                if !lastWasSpace { result.append(" ") }
                lastWasSpace = true
            } else {
                result.append(ch)
                lastWasSpace = false
            }
        }
        return result
    }

    static func speakable(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\u{00AD}", with: "")
        s = s.replacingOccurrences(of: "(\\p{L})[-\u{2010}]\\s*\\n\\s*(\\p{Ll})", with: "$1$2", options: .regularExpression)
        s = collapse(s)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func continuesSentence(previous: String, next: String) -> Bool {
        guard let last = previous.trimmingCharacters(in: .whitespaces).last else { return false }
        if ".!?…:;\"»”)]".contains(last) { return false }
        guard let first = next.first else { return false }
        return first.isLowercase
    }

    static func join(_ a: String, _ b: String) -> String {
        if a.hasSuffix("-") || a.hasSuffix("\u{2010}") {
            return String(a.dropLast()) + b
        }
        return a + " " + b
    }

    static func isWordCharacter(_ unit: unichar) -> Bool {
        if unit >= 0xD800 && unit <= 0xDFFF { return true }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        if CharacterSet.alphanumerics.contains(scalar) { return true }
        return unit == 0x27 || unit == 0x2019 || unit == 0x2D || unit == 0x5F
    }
}

nonisolated enum PDFReaderContentAnalyzer {
    static func contentRect(of page: CGPDFPage, box: CGRect) -> CGRect? {
        guard box.width > 1, box.height > 1 else { return nil }
        let target: CGFloat = 220
        let scale = target / max(box.width, box.height)
        let width = max(8, Int((box.width * scale).rounded()))
        let height = max(8, Int((box.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .low
        context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.clip(to: box)
        context.drawPDFPage(page)
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)
        let threshold: UInt8 = 228
        let rowNoise = max(1, width / 250)
        let colNoise = max(1, height / 250)
        var columnCounts = [Int](repeating: 0, count: width)
        var top = -1
        var bottom = -1
        for row in 0..<height {
            var count = 0
            let base = row * width
            for col in 0..<width where pixels[base + col] < threshold {
                count += 1
                columnCounts[col] += 1
            }
            if count >= rowNoise {
                if top < 0 { top = row }
                bottom = row
            }
        }
        guard top >= 0, bottom >= top else { return nil }
        guard let left = columnCounts.firstIndex(where: { $0 >= colNoise }), let right = columnCounts.lastIndex(where: { $0 >= colNoise }), right >= left else { return nil }
        let sx = box.width / CGFloat(width)
        let sy = box.height / CGFloat(height)
        let minX = box.minX + CGFloat(left) * sx
        let maxX = box.minX + CGFloat(right + 1) * sx
        let maxY = box.maxY - CGFloat(top) * sy
        let minY = box.maxY - CGFloat(bottom + 1) * sy
        var content = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let padX = max(6, box.width * 0.025)
        let padY = max(6, box.height * 0.025)
        content = content.insetBy(dx: -padX, dy: -padY).intersection(box)
        guard !content.isNull, content.width >= box.width * 0.2, content.height >= box.height * 0.2 else { return nil }
        if content.width * content.height > box.width * box.height * 0.94 { return nil }
        return content.integral.intersection(box)
    }
}

nonisolated final class PDFReaderImageScanner {
    private var ctmStack: [CGAffineTransform] = []
    private var ctm: CGAffineTransform = .identity
    private var rects: [CGRect] = []
    private var depth = 0
    private var operations = 0
    private let pageArea: CGFloat

    private init(pageArea: CGFloat) {
        self.pageArea = pageArea
    }

    static func imageRects(in page: CGPDFPage) -> [CGRect] {
        let media = page.getBoxRect(.mediaBox)
        let scanner = PDFReaderImageScanner(pageArea: max(1, media.width * media.height))
        let stream = CGPDFContentStreamCreateWithPage(page)
        scanner.scan(stream)
        CGPDFContentStreamRelease(stream)
        return scanner.merged()
    }

    private func merged() -> [CGRect] {
        var result: [CGRect] = []
        for rect in rects {
            if result.contains(where: { $0.contains(rect) }) { continue }
            result.removeAll { rect.contains($0) }
            result.append(rect)
        }
        return Array(result.prefix(64))
    }

    private func scan(_ stream: CGPDFContentStreamRef) {
        guard depth < 8 else { return }
        depth += 1
        defer { depth -= 1 }
        guard let table = CGPDFOperatorTableCreate() else { return }
        CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
            guard let info else { return }
            let me = Unmanaged<PDFReaderImageScanner>.fromOpaque(info).takeUnretainedValue()
            me.ctmStack.append(me.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in
            guard let info else { return }
            let me = Unmanaged<PDFReaderImageScanner>.fromOpaque(info).takeUnretainedValue()
            if let last = me.ctmStack.popLast() { me.ctm = last }
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            let me = Unmanaged<PDFReaderImageScanner>.fromOpaque(info).takeUnretainedValue()
            var values = [CGPDFReal](repeating: 0, count: 6)
            for i in stride(from: 5, through: 0, by: -1) {
                var v: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &v) else { return }
                values[i] = v
            }
            let m = CGAffineTransform(a: values[0], b: values[1], c: values[2], d: values[3], tx: values[4], ty: values[5])
            me.ctm = m.concatenating(me.ctm)
        }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
            guard let info else { return }
            let me = Unmanaged<PDFReaderImageScanner>.fromOpaque(info).takeUnretainedValue()
            me.operations += 1
            guard me.operations < 20000 else { return }
            var namePointer: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &namePointer), let namePointer else { return }
            let content = CGPDFScannerGetContentStream(scanner)
            guard let object = CGPDFContentStreamGetResource(content, "XObject", namePointer) else { return }
            var xStream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &xStream), let xStream, let dict = CGPDFStreamGetDictionary(xStream) else { return }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype else { return }
            let kind = String(cString: subtype)
            if kind == "Image" {
                me.recordImage(dict)
            } else if kind == "Form" {
                me.scanForm(xStream, dict: dict, parent: content)
            }
        }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        CGPDFScannerScan(scanner)
        CGPDFScannerRelease(scanner)
        CGPDFOperatorTableRelease(table)
    }

    private func recordImage(_ dict: CGPDFDictionaryRef) {
        var isMask: CGPDFBoolean = 0
        if CGPDFDictionaryGetBoolean(dict, "ImageMask", &isMask), isMask != 0 { return }
        var smask: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dict, "SMask", &smask) { return }
        var mask: CGPDFObjectRef?
        if CGPDFDictionaryGetObject(dict, "Mask", &mask) { return }
        let rect = CGRect(x: 0, y: 0, width: 1, height: 1).applying(ctm).standardized
        guard rect.width >= 16, rect.height >= 16, rect.width * rect.height >= pageArea * 0.006 else { return }
        rects.append(rect)
    }

    private func scanForm(_ stream: CGPDFStreamRef, dict: CGPDFDictionaryRef, parent: CGPDFContentStreamRef) {
        var matrix = CGAffineTransform.identity
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dict, "Matrix", &array), let array, CGPDFArrayGetCount(array) == 6 {
            var v = [CGPDFReal](repeating: 0, count: 6)
            for i in 0..<6 {
                var n: CGPDFReal = 0
                if CGPDFArrayGetNumber(array, i, &n) { v[i] = n }
            }
            matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
        }
        var resources: CGPDFDictionaryRef?
        _ = CGPDFDictionaryGetDictionary(dict, "Resources", &resources)
        let saved = ctm
        let savedStack = ctmStack
        ctm = matrix.concatenating(ctm)
        let child = CGPDFContentStreamCreateWithStream(stream, resources ?? dict, parent)
        scan(child)
        CGPDFContentStreamRelease(child)
        ctm = saved
        ctmStack = savedStack
    }
}
