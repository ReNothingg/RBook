import Foundation
import CoreFoundation

nonisolated enum BooksText {
    static func collapse(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        var pendingSpace = false
        for c in s {
            if c.isWhitespace || c == "\u{00A0}" {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" ") }
                pendingSpace = false
                out.append(c)
            }
        }
        return out
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s else { return nil }
        let c = collapse(s)
        return c.isEmpty ? nil : c
    }

    static func year(from s: String?) -> String? {
        guard let s else { return nil }
        let scalars = Array(s.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if isDigit(scalars[i]) {
                var j = i
                while j < scalars.count, isDigit(scalars[j]) { j += 1 }
                if j - i == 4 {
                    let candidate = String(String.UnicodeScalarView(scalars[i..<j]))
                    if let y = Int(candidate), y >= 1000, y <= 2200 { return candidate }
                }
                i = j
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func isDigit(_ c: Unicode.Scalar) -> Bool {
        c.value >= 0x30 && c.value <= 0x39
    }

    static func normalizedISBN(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        for prefix in ["urn:isbn:", "isbn:", "isbn"] where lower.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
            break
        }
        let cleaned = s.filter { $0.isASCII && ($0.isNumber || $0 == "X" || $0 == "x") }.uppercased()
        if cleaned.count == 13, cleaned.hasPrefix("978") || cleaned.hasPrefix("979"), cleaned.allSatisfy(\.isNumber) { return cleaned }
        if cleaned.count == 10, cleaned.dropLast().allSatisfy(\.isNumber) { return cleaned }
        return nil
    }

    static func uniqueOrdered(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items {
            let c = collapse(item)
            guard !c.isEmpty else { continue }
            let key = c.lowercased()
            if seen.insert(key).inserted { out.append(c) }
        }
        return out
    }

    static func splitList(_ s: String, separators: Set<Character> = [",", ";"]) -> [String] {
        s.split(whereSeparator: { separators.contains($0) }).map { collapse(String($0)) }.filter { !$0.isEmpty }
    }

    static func number(from s: String?) -> Double? {
        guard let s = nonEmpty(s) else { return nil }
        let normalized = s.replacingOccurrences(of: ",", with: ".")
        if let d = Double(normalized), d.isFinite { return d }
        var digits = ""
        var seenDot = false
        for c in normalized {
            if c.isASCII && c.isNumber {
                digits.append(c)
            } else if c == ".", !seenDot, !digits.isEmpty {
                seenDot = true
                digits.append(c)
            } else if !digits.isEmpty {
                break
            }
        }
        if digits.hasSuffix(".") { digits.removeLast() }
        return Double(digits)
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 16)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                if c.value < 0x20 && c.value != 0x09 && c.value != 0x0A && c.value != 0x0D { continue }
                out.unicodeScalars.append(c)
            }
        }
        return out
    }

    static func percentEncodePath(_ s: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "#?;")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func percentEncodeFragment(_ s: String) -> String {
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "#\"<>")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    static func htmlDocument(title: String?, language: String?, body: String) -> String {
        let lang = language.map { " lang=\"\(escape($0))\"" } ?? ""
        let t = escape(title ?? "")
        return "<!DOCTYPE html><html\(lang)><head><meta charset=\"utf-8\"><title>\(t)</title></head><body>\(body)</body></html>"
    }
}

nonisolated enum BooksTextEncoding {
    static func bom(of data: Data) -> (encoding: String.Encoding, length: Int)? {
        let b = [UInt8](data.prefix(4))
        if b.count >= 3, b[0] == 0xEF, b[1] == 0xBB, b[2] == 0xBF { return (.utf8, 3) }
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xFE, b[2] == 0, b[3] == 0 { return (.utf32LittleEndian, 4) }
        if b.count >= 4, b[0] == 0, b[1] == 0, b[2] == 0xFE, b[3] == 0xFF { return (.utf32BigEndian, 4) }
        if b.count >= 2, b[0] == 0xFF, b[1] == 0xFE { return (.utf16LittleEndian, 2) }
        if b.count >= 2, b[0] == 0xFE, b[1] == 0xFF { return (.utf16BigEndian, 2) }
        if b.count >= 4, b[0] == 0x3C, b[1] == 0, b[2] == 0x3F, b[3] == 0 { return (.utf16LittleEndian, 0) }
        if b.count >= 4, b[0] == 0, b[1] == 0x3C, b[2] == 0, b[3] == 0x3F { return (.utf16BigEndian, 0) }
        return nil
    }

    static func isUTF16Family(_ data: Data) -> Bool {
        guard let b = bom(of: data) else { return false }
        return b.encoding != .utf8
    }

    static func declaredEncodingName(_ data: Data) -> String? {
        let head = data.prefix(512)
        let ascii = String(decoding: head, as: UTF8.self)
        guard ascii.hasPrefix("<?xml") || ascii.hasPrefix("\u{FEFF}<?xml") else {
            if let meta = ascii.range(of: "charset=[\"']?([A-Za-z0-9_\\-:.]+)", options: [.regularExpression, .caseInsensitive]) {
                let token = ascii[meta].split(separator: "=").last.map(String.init) ?? ""
                let name = token.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                return name.isEmpty ? nil : name
            }
            return nil
        }
        guard let end = ascii.range(of: "?>") else { return nil }
        let prolog = ascii[..<end.lowerBound]
        guard let r = prolog.range(of: "encoding\\s*=\\s*[\"'][^\"']+[\"']", options: .regularExpression) else { return nil }
        let part = prolog[r]
        guard let q1 = part.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        let rest = part[part.index(after: q1)...]
        guard let q2 = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) else { return nil }
        let name = String(rest[..<q2]).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func encoding(named rawName: String) -> String.Encoding? {
        let aliases: [String: String] = [
            "cp1251": "windows-1251", "win-1251": "windows-1251", "win1251": "windows-1251", "windows1251": "windows-1251",
            "cp1252": "windows-1252", "win-1252": "windows-1252", "cp866": "ibm866", "dos-866": "ibm866", "866": "ibm866",
            "utf8": "utf-8", "utf16": "utf-16", "koi8r": "koi8-r", "koi8u": "koi8-u", "latin1": "iso-8859-1",
            "cp1250": "windows-1250", "cp1253": "windows-1253", "cp1254": "windows-1254", "cp1257": "windows-1257",
            "x-cp1251": "windows-1251", "x-cp1252": "windows-1252", "unicode": "utf-16"
        ]
        var name = rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let alias = aliases[name] { name = alias }
        switch name {
        case "utf-8": return .utf8
        case "utf-16": return .utf16
        case "utf-16le": return .utf16LittleEndian
        case "utf-16be": return .utf16BigEndian
        case "us-ascii", "ascii": return .utf8
        default: break
        }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        let ns = CFStringConvertEncodingToNSStringEncoding(cf)
        return String.Encoding(rawValue: ns)
    }

    static let windows1251 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.windowsCyrillic.rawValue)))

    static func decode(_ data: Data, declared: String.Encoding?) -> String {
        if let b = bom(of: data) {
            let body = data.dropFirst(b.length)
            if let s = String(data: body, encoding: b.encoding) { return s }
        }
        if let declared, declared != .utf8, let s = String(data: data, encoding: declared) { return s }
        if let s = String(data: data, encoding: .utf8) { return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s }
        if let declared, let s = String(data: data, encoding: declared) { return s }
        if let s = String(data: data, encoding: windows1251) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    static func decodeXML(_ data: Data) -> String {
        let declared = declaredEncodingName(data).flatMap(encoding(named:))
        return decode(data, declared: declared)
    }

    static func replacingDeclaredEncoding(in s: String) -> String {
        guard s.hasPrefix("<?xml"), let end = s.range(of: "?>") else { return s }
        let prolog = String(s[..<end.upperBound])
        let fixed = prolog.replacingOccurrences(of: "encoding\\s*=\\s*[\"'][^\"']*[\"']", with: "encoding=\"utf-8\"", options: .regularExpression)
        if fixed == prolog { return s }
        return fixed + s[end.upperBound...]
    }

    static func fixingProlog(_ data: Data) -> Data {
        let head = [UInt8](data.prefix(512))
        guard head.count >= 5, head[0] == 0x3C, head[1] == 0x3F, head[2] == 0x78, head[3] == 0x6D, head[4] == 0x6C else { return data }
        var endIndex: Int?
        var i = 5
        while i + 1 < head.count {
            if head[i] == 0x3F && head[i + 1] == 0x3E {
                endIndex = i + 2
                break
            }
            i += 1
        }
        guard let endIndex else { return data }
        let prolog = String(decoding: head[0..<endIndex], as: UTF8.self)
        let fixed = replacingDeclaredEncoding(in: prolog)
        if fixed == prolog { return data }
        var out = Data(fixed.utf8)
        out.append(data.dropFirst(endIndex))
        return out
    }

    static func singleByteTable(for encoding: String.Encoding) -> [[UInt8]]? {
        var table: [[UInt8]] = []
        table.reserveCapacity(256)
        var failures = 0
        for b in 0..<256 {
            if b < 0x80 {
                table.append([UInt8(b)])
                continue
            }
            if let s = String(data: Data([UInt8(b)]), encoding: encoding), s.unicodeScalars.count == 1 {
                table.append(Array(s.utf8))
            } else {
                failures += 1
                table.append([0xEF, 0xBF, 0xBD])
            }
        }
        if let probe = String(data: Data([0x41, 0x42]), encoding: encoding), probe != "AB" { return nil }
        return failures <= 6 ? table : nil
    }

    static func transcodeToUTF8(_ data: Data, from encoding: String.Encoding) -> Data {
        if encoding == .utf8 { return data }
        if let table = singleByteTable(for: encoding) {
            var out = [UInt8]()
            out.reserveCapacity(data.count + data.count / 2)
            data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for b in raw {
                    if b < 0x80 {
                        out.append(b)
                    } else {
                        out.append(contentsOf: table[Int(b)])
                    }
                }
            }
            return Data(out)
        }
        if let s = String(data: data, encoding: encoding), let d = s.data(using: .utf8) { return d }
        return Data(decode(data, declared: encoding).utf8)
    }

    static func utf8XMLData(_ data: Data) -> Data {
        if let b = bom(of: data), b.encoding != .utf8 {
            let body = data.dropFirst(b.length)
            let converted = String(data: body, encoding: b.encoding)?.data(using: .utf8) ?? Data(decode(data, declared: b.encoding).utf8)
            return fixingProlog(converted)
        }
        var body = data
        if let b = bom(of: data), b.encoding == .utf8 { body = data.dropFirst(b.length) }
        let declared = declaredEncodingName(body).flatMap(encoding(named:))
        if declared == nil || declared == .utf8 {
            if isValidUTF8(body) { return Data(body) }
            return fixingProlog(transcodeToUTF8(body, from: windows1251))
        }
        if let declared, declared == .utf16 || declared == .utf16LittleEndian || declared == .utf16BigEndian || declared == .utf32 {
            if isValidUTF8(body) { return fixingProlog(Data(body)) }
        }
        return fixingProlog(transcodeToUTF8(body, from: declared ?? windows1251))
    }

    static func isValidUTF8(_ data: Data) -> Bool {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            let n = bytes.count
            var i = 0
            while i < n {
                let b = bytes[i]
                if b < 0x80 {
                    i += 1
                    continue
                }
                var need = 0
                var minValue: UInt32 = 0
                var value: UInt32 = 0
                if b & 0xE0 == 0xC0 {
                    need = 1
                    minValue = 0x80
                    value = UInt32(b & 0x1F)
                } else if b & 0xF0 == 0xE0 {
                    need = 2
                    minValue = 0x800
                    value = UInt32(b & 0x0F)
                } else if b & 0xF8 == 0xF0 {
                    need = 3
                    minValue = 0x10000
                    value = UInt32(b & 0x07)
                } else {
                    return false
                }
                guard i + need < n else { return false }
                for k in 1...need {
                    let c = bytes[i + k]
                    guard c & 0xC0 == 0x80 else { return false }
                    value = (value << 6) | UInt32(c & 0x3F)
                }
                if value < minValue || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) { return false }
                i += need + 1
            }
            return true
        }
    }
}

nonisolated final class BooksMemoryResourceProvider: ResourceProvider, @unchecked Sendable {
    private let storage: [String: Data]
    private let folded: [String: String]
    private let types: [String: String]

    init(storage: [String: Data], types: [String: String] = [:]) {
        var normalized: [String: Data] = [:]
        var folded: [String: String] = [:]
        var normalizedTypes: [String: String] = [:]
        for (k, v) in storage {
            let n = ZipPath.normalize(k)
            normalized[n] = v
            if folded[n.lowercased()] == nil { folded[n.lowercased()] = n }
        }
        for (k, v) in types { normalizedTypes[ZipPath.normalize(k)] = v }
        self.storage = normalized
        self.folded = folded
        self.types = normalizedTypes
    }

    private func key(for path: String) -> String? {
        let n = ZipPath.normalize(path)
        if storage[n] != nil { return n }
        if let f = folded[n.lowercased()] { return f }
        let raw = path.hasPrefix("/") ? String(path.dropFirst()) : path
        if storage[raw] != nil { return raw }
        return nil
    }

    func data(at path: String) -> Data? {
        guard let k = key(for: path) else { return nil }
        return storage[k]
    }

    func mimeType(at path: String) -> String {
        if let k = key(for: path), let t = types[k] { return t }
        return MimeTypes.mimeType(forPath: path)
    }

    var paths: [String] { Array(storage.keys) }
}

nonisolated enum BooksImageTypes {
    static let extensions: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "gif", "webp", "bmp", "heic", "heif", "avif", "tif", "tiff"]

    static func isImage(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }

    static func mimeType(sniffing data: Data, fallback: String?) -> String {
        let b = [UInt8](data.prefix(12))
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "image/jpeg" }
        if b.count >= 4, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "image/png" }
        if b.count >= 3, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return "image/gif" }
        if b.count >= 2, b[0] == 0x42, b[1] == 0x4D { return "image/bmp" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "image/webp" }
        if b.count >= 12, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 {
            let brand = String(decoding: b[8..<12], as: UTF8.self)
            if brand.hasPrefix("avi") { return "image/avif" }
            return "image/heic"
        }
        if b.count >= 5, String(decoding: b.prefix(5), as: UTF8.self) == "<?xml" || String(decoding: b.prefix(4), as: UTF8.self) == "<svg" { return "image/svg+xml" }
        if let fallback, !fallback.isEmpty { return fallback }
        return "application/octet-stream"
    }

    static func isRasterImageData(_ data: Data) -> Bool {
        let t = mimeType(sniffing: data, fallback: nil)
        return t.hasPrefix("image/") && t != "image/svg+xml"
    }

    static func isLikelyImageData(_ data: Data) -> Bool {
        let t = mimeType(sniffing: data, fallback: nil)
        return t.hasPrefix("image/")
    }
}

nonisolated enum BooksArchivePaths {
    static func isJunk(_ path: String) -> Bool {
        let p = path.replacingOccurrences(of: "\\", with: "/")
        let components = p.split(separator: "/")
        for c in components {
            if c == "__MACOSX" || c.hasPrefix(".") { return true }
        }
        let name = (p as NSString).lastPathComponent.lowercased()
        return name == "thumbs.db" || name == "desktop.ini"
    }

    static func naturalSorted(_ paths: [String]) -> [String] {
        paths.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

nonisolated enum BooksExtraction {
    static func extractedURL(for entry: ZipArchive.Entry, in archive: ZipArchive, sourceURL: URL) throws -> URL {
        let fingerprint = FileLocations.fingerprint(of: sourceURL)
        let folderName = fingerprint.isEmpty ? UUID().uuidString : fingerprint
        let directory = FileLocations.cache
            .appendingPathComponent("Extracted", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
        FileLocations.ensureDirectory(directory)
        var name = entry.fileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name.hasPrefix(".") { name = "book" + name }
        let destination = directory.appendingPathComponent(name)
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: destination.path),
           let size = (attrs[.size] as? NSNumber)?.uint64Value,
           size == entry.uncompressedSize || (entry.uncompressedSize == 0 && size > 0) {
            return destination
        }
        let data = try archive.extract(entry)
        guard !data.isEmpty else { throw DocumentError.corrupted("The archive entry is empty.") }
        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            throw DocumentError.corrupted("The archive could not be extracted.")
        }
        return destination
    }

    static func ensureReadable(_ url: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { throw DocumentError.notFound }
        guard fm.isReadableFile(atPath: url.path) else { throw DocumentError.accessDenied }
    }

    static func fileHead(_ url: URL, count: Int) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: count)) ?? Data()
    }

    static func isRAR(_ url: URL) -> Bool {
        let head = [UInt8](fileHead(url, count: 8))
        return head.count >= 7 && head[0] == 0x52 && head[1] == 0x61 && head[2] == 0x72 && head[3] == 0x21 && head[4] == 0x1A && head[5] == 0x07
    }
}
