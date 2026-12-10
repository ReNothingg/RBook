import Foundation
import Compression

nonisolated enum ZipPath {
    static func normalize(_ path: String) -> String {
        var p = path.removingPercentEncoding ?? path
        if let hash = p.firstIndex(of: "#") { p = String(p[..<hash]) }
        if let q = p.firstIndex(of: "?") { p = String(p[..<q]) }
        p = p.replacingOccurrences(of: "\\", with: "/")
        var parts: [String] = []
        for comp in p.split(separator: "/", omittingEmptySubsequences: true) {
            if comp == "." { continue }
            if comp == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(String(comp))
        }
        return parts.joined(separator: "/")
    }

    static func directory(of path: String) -> String {
        let n = normalize(path)
        guard let slash = n.lastIndex(of: "/") else { return "" }
        return String(n[..<slash])
    }

    static func resolve(_ relative: String, against basePath: String) -> String {
        if relative.hasPrefix("/") { return normalize(relative) }
        let dir = directory(of: basePath)
        return normalize(dir.isEmpty ? relative : dir + "/" + relative)
    }

    static func fragment(of href: String) -> String? {
        guard let hash = href.firstIndex(of: "#") else { return nil }
        let f = String(href[href.index(after: hash)...])
        return f.isEmpty ? nil : (f.removingPercentEncoding ?? f)
    }
}

nonisolated final class ZipArchive: @unchecked Sendable {
    static let maximumEntrySize = 256 * 1024 * 1024
    private static let maximumEntries = 100_000
    struct Entry: Sendable, Hashable {
        let path: String
        let method: UInt16
        let flags: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let localHeaderOffset: UInt64

        var isDirectory: Bool { path.hasSuffix("/") }
        var isEncrypted: Bool { flags & 1 != 0 }
        var fileName: String { (path as NSString).lastPathComponent }
    }

    let data: Data
    let entries: [Entry]
    private let exact: [String: Int]
    private let folded: [String: Int]

    convenience init(url: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            throw DocumentError.notFound
        }
        try self.init(data: data)
    }

    init(data: Data) throws {
        self.data = data
        let parsed = try ZipArchive.parseCentralDirectory(data)
        self.entries = parsed
        var exact: [String: Int] = [:]
        var folded: [String: Int] = [:]
        for (i, e) in parsed.enumerated() {
            let n = ZipPath.normalize(e.path)
            if exact[n] == nil { exact[n] = i }
            let f = n.lowercased()
            if folded[f] == nil { folded[f] = i }
        }
        self.exact = exact
        self.folded = folded
    }

    static func isZip(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        return head[head.startIndex] == 0x50 && head[head.startIndex + 1] == 0x4B && (head[head.startIndex + 2] == 3 || head[head.startIndex + 2] == 5)
    }

    static func isZip(_ data: Data) -> Bool {
        data.count >= 4 && data[data.startIndex] == 0x50 && data[data.startIndex + 1] == 0x4B
    }

    var filePaths: [String] { entries.filter { !$0.isDirectory }.map(\.path) }

    func entry(at path: String) -> Entry? {
        let n = ZipPath.normalize(path)
        if let i = exact[n] { return entries[i] }
        if let i = folded[n.lowercased()] { return entries[i] }
        return nil
    }

    func contains(_ path: String) -> Bool { entry(at: path) != nil }

    func data(at path: String) -> Data? {
        guard let e = entry(at: path) else { return nil }
        return try? extract(e)
    }

    func extract(_ entry: Entry) throws -> Data {
        try Task.checkCancellation()
        if entry.isEncrypted { throw DocumentError.encrypted }
        guard entry.uncompressedSize <= UInt64(Self.maximumEntrySize),
              let base = Int(exactly: entry.localHeaderOffset),
              base >= 0, data.count >= 30, base <= data.count - 30,
              readUInt32(data, base) == 0x04034b50 else {
            throw DocumentError.corrupted("Invalid ZIP local header")
        }
        let nameLen = Int(readUInt16(data, base + 26))
        let extraLen = Int(readUInt16(data, base + 28))
        let start = base + 30 + nameLen + extraLen
        guard start <= data.count, entry.compressedSize <= UInt64(data.count - start) else { throw DocumentError.corrupted("Truncated ZIP entry") }
        let end = start + Int(entry.compressedSize)
        let slice = data.subdata(in: (data.startIndex + start)..<(data.startIndex + end))
        switch entry.method {
        case 0:
            guard slice.count == Int(entry.uncompressedSize) else { throw DocumentError.corrupted("Invalid ZIP entry size") }
            return slice
        case 8:
            let inflated = try ZipArchive.inflate(slice, expectedSize: Int(entry.uncompressedSize))
            guard inflated.count == Int(entry.uncompressedSize) else { throw DocumentError.corrupted("Invalid ZIP entry size") }
            return inflated
        default:
            throw DocumentError.unsupportedFormat("ZIP method \(entry.method)")
        }
    }

    static func inflate(_ input: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0, expectedSize <= maximumEntrySize else { throw DocumentError.corrupted("ZIP entry is too large") }
        if input.isEmpty {
            guard expectedSize == 0 else { throw DocumentError.corrupted("Truncated ZIP entry") }
            return Data()
        }
        let output = try streamInflate(input, limit: expectedSize > 0 ? expectedSize : maximumEntrySize)
        guard expectedSize == 0 || output.count == expectedSize else { throw DocumentError.corrupted("Invalid ZIP entry size") }
        return output
    }

    private static func streamInflate(_ input: Data, limit: Int) throws -> Data {
        var output = Data()
        let bufferSize = 64 * 1024
        let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { dstBuffer.deallocate() }
        var stream = compression_stream(dst_ptr: dstBuffer, dst_size: bufferSize, src_ptr: dstBuffer, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw DocumentError.corrupted("Inflate init failed")
        }
        defer { compression_stream_destroy(&stream) }
        try input.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            guard let srcBase = src.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = srcBase
            stream.src_size = input.count
            while true {
                try Task.checkCancellation()
                let remaining = stream.src_size
                stream.dst_ptr = dstBuffer
                stream.dst_size = bufferSize
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = bufferSize - stream.dst_size
                guard produced <= limit - output.count else { throw DocumentError.corrupted("ZIP entry is too large") }
                if produced > 0 { output.append(dstBuffer, count: produced) }
                if status == COMPRESSION_STATUS_END { break }
                if status == COMPRESSION_STATUS_ERROR { throw DocumentError.corrupted("Inflate failed") }
                if produced == 0 && stream.src_size == remaining { throw DocumentError.corrupted("Truncated ZIP entry") }
            }
        }
        return output
    }

    private static func parseCentralDirectory(_ data: Data) throws -> [Entry] {
        let count = data.count
        guard count >= 22 else { throw DocumentError.corrupted("Not a ZIP archive") }
        var eocd = -1
        let minPos = max(0, count - 65557)
        var pos = count - 22
        while pos >= minPos {
            if readUInt32(data, pos) == 0x06054b50 {
                eocd = pos
                break
            }
            pos -= 1
        }
        guard eocd >= 0 else { throw DocumentError.corrupted("ZIP directory not found") }
        var totalEntries = UInt64(readUInt16(data, eocd + 10))
        var cdSize = UInt64(readUInt32(data, eocd + 12))
        var cdOffset = UInt64(readUInt32(data, eocd + 16))
        if totalEntries == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
            let locator = eocd - 20
            if locator >= 0, readUInt32(data, locator) == 0x07064b50 {
                if let z64 = Int(exactly: readUInt64(data, locator + 8)), z64 >= 0, count >= 56, z64 <= count - 56, readUInt32(data, z64) == 0x06064b50 {
                    totalEntries = readUInt64(data, z64 + 32)
                    cdSize = readUInt64(data, z64 + 40)
                    cdOffset = readUInt64(data, z64 + 48)
                }
            }
        }
        guard totalEntries <= UInt64(maximumEntries), cdOffset <= UInt64(count), cdSize <= UInt64(count) - cdOffset else {
            throw DocumentError.corrupted("Invalid ZIP directory size")
        }
        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(totalEntries, 100_000)))
        var p = Int(cdOffset)
        let cdEnd = min(count, Int(cdOffset + cdSize))
        while p + 46 <= cdEnd, readUInt32(data, p) == 0x02014b50 {
            try Task.checkCancellation()
            guard entries.count < maximumEntries else { throw DocumentError.corrupted("Too many ZIP entries") }
            let flags = readUInt16(data, p + 8)
            let method = readUInt16(data, p + 10)
            let crc = readUInt32(data, p + 16)
            var compSize = UInt64(readUInt32(data, p + 20))
            var uncompSize = UInt64(readUInt32(data, p + 24))
            let nameLen = Int(readUInt16(data, p + 28))
            let extraLen = Int(readUInt16(data, p + 30))
            let commentLen = Int(readUInt16(data, p + 32))
            var localOffset = UInt64(readUInt32(data, p + 42))
            let nameStart = p + 46
            guard nameStart + nameLen + extraLen + commentLen <= cdEnd else { throw DocumentError.corrupted("Truncated ZIP directory") }
            let nameData = data.subdata(in: (data.startIndex + nameStart)..<(data.startIndex + nameStart + nameLen))
            let name = decodeName(nameData, utf8Flag: flags & 0x800 != 0)
            var e = nameStart + nameLen
            let extraEnd = min(count, e + extraLen)
            while e + 4 <= extraEnd {
                let tag = readUInt16(data, e)
                let size = Int(readUInt16(data, e + 2))
                let fieldEnd = e + 4 + size
                guard fieldEnd <= extraEnd else { throw DocumentError.corrupted("Invalid ZIP extra field") }
                if tag == 0x0001 {
                    var q = e + 4
                    if uncompSize == 0xFFFFFFFF, q + 8 <= fieldEnd { uncompSize = readUInt64(data, q); q += 8 }
                    if compSize == 0xFFFFFFFF, q + 8 <= fieldEnd { compSize = readUInt64(data, q); q += 8 }
                    if localOffset == 0xFFFFFFFF, q + 8 <= fieldEnd { localOffset = readUInt64(data, q); q += 8 }
                }
                e += 4 + size
            }
            entries.append(Entry(path: name, method: method, flags: flags, crc32: crc, compressedSize: compSize, uncompressedSize: uncompSize, localHeaderOffset: localOffset))
            p = nameStart + nameLen + extraLen + commentLen
        }
        guard UInt64(entries.count) == totalEntries else { throw DocumentError.corrupted("Incomplete ZIP directory") }
        return entries
    }

    private static func decodeName(_ data: Data, utf8Flag: Bool) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        let cp866 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosRussian.rawValue)))
        if let s = String(data: data, encoding: cp866) { return s }
        return String(decoding: data, as: UTF8.self)
    }
}

nonisolated final class ZipResourceProvider: ResourceProvider, @unchecked Sendable {
    let archive: ZipArchive
    private let cache = NSCache<NSString, NSData>()

    init(archive: ZipArchive) {
        self.archive = archive
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func data(at path: String) -> Data? {
        let key = ZipPath.normalize(path) as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        guard let d = archive.data(at: key as String) else { return nil }
        cache.setObject(d as NSData, forKey: key, cost: d.count)
        return d
    }
}

nonisolated func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
    guard offset >= 0, data.count >= 2, offset <= data.count - 2 else { return 0 }
    let i = data.startIndex + offset
    return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
}

nonisolated func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
    guard offset >= 0, data.count >= 4, offset <= data.count - 4 else { return 0 }
    let i = data.startIndex + offset
    return UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
}

nonisolated func readUInt64(_ data: Data, _ offset: Int) -> UInt64 {
    guard offset >= 0, data.count >= 8, offset <= data.count - 8 else { return 0 }
    return UInt64(readUInt32(data, offset)) | (UInt64(readUInt32(data, offset + 4)) << 32)
}
