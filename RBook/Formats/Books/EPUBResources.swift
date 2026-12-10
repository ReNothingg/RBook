import Foundation
import CryptoKit

nonisolated enum BooksEPUBObfuscation: Sendable {
    case idpf
    case adobe
}

nonisolated struct BooksEPUBProtection: Sendable {
    static let idpfAlgorithm = "http://www.idpf.org/2008/embedding"
    static let adobeAlgorithm = "http://ns.adobe.com/pdf/enc#rc"

    private(set) var hasDRM = false
    private(set) var encryptedPaths = Set<String>()
    private(set) var obfuscated: [String: BooksEPUBObfuscation] = [:]

    init(archive: ZipArchive) {
        if archive.contains("META-INF/rights.xml") || archive.contains("META-INF/sinf.xml") {
            hasDRM = true
        }
        guard let data = archive.data(at: "META-INF/encryption.xml"), let root = BooksXML.parse(data) else { return }
        for encrypted in root.descendants("encrypteddata") {
            let algorithm = (encrypted.firstDescendant("encryptionmethod")?.attr("Algorithm") ?? "").trimmingCharacters(in: .whitespaces)
            let uri = encrypted.firstDescendant("cipherreference")?.attr("URI") ?? ""
            let path = ZipPath.normalize(uri).lowercased()
            switch algorithm.lowercased() {
            case BooksEPUBProtection.idpfAlgorithm:
                if !path.isEmpty { obfuscated[path] = .idpf }
            case BooksEPUBProtection.adobeAlgorithm:
                if !path.isEmpty { obfuscated[path] = .adobe }
            default:
                hasDRM = true
                if !path.isEmpty { encryptedPaths.insert(path) }
            }
        }
    }

    func isEncrypted(path: String) -> Bool {
        let key = ZipPath.normalize(path).lowercased()
        return encryptedPaths.contains(key) || (hasDRM && encryptedPaths.isEmpty)
    }
}

nonisolated private enum BooksEPUBChapterVerdict {
    case original(mime: String)
    case replaced(Data, mime: String)
}

nonisolated final class BooksEPUBResourceProvider: ResourceProvider, @unchecked Sendable {
    private let archive: ZipArchive
    private let base: ZipResourceProvider
    private let overlay: [String: Data]
    private let markupChapters: Set<String>
    private let htmlChapters: Set<String>
    private let mediaTypes: [String: String]
    private let obfuscation: [String: BooksEPUBObfuscation]
    private let idpfKey: [UInt8]
    private let adobeKey: [UInt8]
    private let lock = NSLock()
    private var verdicts: [String: BooksEPUBChapterVerdict] = [:]
    private let fontCache = NSCache<NSString, NSData>()

    init(archive: ZipArchive, overlay: [String: Data], markupChapters: Set<String>, htmlChapters: Set<String>, mediaTypes: [String: String], obfuscation: [String: BooksEPUBObfuscation], uniqueIdentifier: String?, identifiers: [String]) {
        self.archive = archive
        self.base = ZipResourceProvider(archive: archive)
        var normalizedOverlay: [String: Data] = [:]
        for (k, v) in overlay { normalizedOverlay[ZipPath.normalize(k)] = v }
        self.overlay = normalizedOverlay
        self.markupChapters = markupChapters
        self.htmlChapters = htmlChapters
        self.mediaTypes = mediaTypes
        self.obfuscation = obfuscation
        if let uid = uniqueIdentifier {
            let stripped = uid.unicodeScalars.filter { $0 != " " && $0 != "\t" && $0 != "\r" && $0 != "\n" }
            let digest = Insecure.SHA1.hash(data: Data(String(String.UnicodeScalarView(stripped)).utf8))
            self.idpfKey = Array(digest)
        } else {
            self.idpfKey = []
        }
        var adobe: [UInt8] = []
        let uuidCandidates = identifiers.filter { $0.lowercased().hasPrefix("urn:uuid:") } + identifiers + [uniqueIdentifier].compactMap { $0 }
        for candidate in uuidCandidates {
            var hex = candidate.lowercased()
            if hex.hasPrefix("urn:uuid:") { hex = String(hex.dropFirst(9)) }
            hex = hex.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
            guard hex.count == 32 else { continue }
            var bytes: [UInt8] = []
            var index = hex.startIndex
            var ok = true
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                guard let b = UInt8(hex[index..<next], radix: 16) else { ok = false; break }
                bytes.append(b)
                index = next
            }
            if ok && bytes.count == 16 { adobe = bytes; break }
        }
        self.adobeKey = adobe
        fontCache.totalCostLimit = 24 * 1024 * 1024
    }

    func data(at path: String) -> Data? {
        let normalized = ZipPath.normalize(path)
        if let o = overlay[normalized] { return o }
        let key = normalized.lowercased()
        if markupChapters.contains(key) {
            return chapter(normalized: normalized, key: key)?.data
        }
        if htmlChapters.contains(key) {
            return chapter(normalized: normalized, key: key)?.data
        }
        if let kind = obfuscation[key] {
            if let cached = fontCache.object(forKey: key as NSString) { return cached as Data }
            guard let raw = archive.data(at: normalized) else { return nil }
            let decoded = deobfuscate(raw, kind: kind)
            fontCache.setObject(decoded as NSData, forKey: key as NSString, cost: decoded.count)
            return decoded
        }
        return base.data(at: normalized)
    }

    func mimeType(at path: String) -> String {
        let normalized = ZipPath.normalize(path)
        if overlay[normalized] != nil { return "application/xhtml+xml" }
        let key = normalized.lowercased()
        if markupChapters.contains(key) || htmlChapters.contains(key) {
            return chapter(normalized: normalized, key: key)?.mime ?? "application/xhtml+xml"
        }
        if let t = mediaTypes[key] {
            if t == "text/x-oeb1-document" { return "text/html" }
            if t == "application/x-font-ttf" || t == "application/font-sfnt" { return "font/ttf" }
            if t == "application/vnd.ms-opentype" || t == "application/x-font-otf" || t == "application/x-font-opentype" { return "font/otf" }
            if t == "application/font-woff" || t == "application/x-font-woff" { return "font/woff" }
            return t
        }
        return MimeTypes.mimeType(forPath: normalized)
    }

    private func chapter(normalized: String, key: String) -> (data: Data, mime: String)? {
        lock.lock()
        let verdict = verdicts[key]
        lock.unlock()
        if let verdict {
            switch verdict {
            case .original(let mime):
                guard let d = base.data(at: normalized) else { return nil }
                return (d, mime)
            case .replaced(let d, let mime):
                return (d, mime)
            }
        }
        guard let original = base.data(at: normalized) else { return nil }
        let computed: BooksEPUBChapterVerdict
        if htmlChapters.contains(key) {
            computed = .replaced(BooksEPUBResourceProvider.repairedHTML(original), mime: "text/html")
        } else if BooksXML.isWellFormed(original) {
            computed = .original(mime: "application/xhtml+xml")
        } else {
            let sanitized = BooksXML.sanitize(original)
            if BooksXML.isWellFormed(sanitized) {
                computed = .replaced(sanitized, mime: "application/xhtml+xml")
            } else {
                computed = .replaced(BooksEPUBResourceProvider.repairedHTML(original), mime: "text/html")
            }
        }
        lock.lock()
        verdicts[key] = computed
        lock.unlock()
        switch computed {
        case .original(let mime): return (original, mime)
        case .replaced(let d, let mime): return (d, mime)
        }
    }

    private func deobfuscate(_ data: Data, kind: BooksEPUBObfuscation) -> Data {
        let key: [UInt8]
        let length: Int
        switch kind {
        case .idpf:
            key = idpfKey
            length = 1040
        case .adobe:
            key = adobeKey
            length = 1024
        }
        guard !key.isEmpty, !data.isEmpty else { return data }
        var bytes = [UInt8](data)
        let limit = min(length, bytes.count)
        for i in 0..<limit { bytes[i] ^= key[i % key.count] }
        return Data(bytes)
    }

    static func repairedHTML(_ data: Data) -> Data {
        var text = BooksTextEncoding.decodeXML(data)
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        if text.hasPrefix("<?xml"), let end = text.range(of: "?>") {
            text = String(text[end.upperBound...])
        }
        let voidTags = "area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr"
        text = text.replacingOccurrences(
            of: "<(?!(?:\(voidTags))\\b)([A-Za-z][A-Za-z0-9:_-]*)(\\s[^<>]*?)?\\s*/>",
            with: "<$1$2></$1>",
            options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "(<meta[^>]*charset\\s*=\\s*[\"']?)[A-Za-z0-9_:.-]+",
            with: "$1utf-8",
            options: [.regularExpression, .caseInsensitive]
        )
        if text.range(of: "<meta[^>]*charset", options: [.regularExpression, .caseInsensitive]) == nil {
            if let head = text.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                text.insert(contentsOf: "<meta charset=\"utf-8\">", at: head.upperBound)
            } else {
                text = "<meta charset=\"utf-8\">" + text
            }
        }
        return Data(text.utf8)
    }
}
