import Foundation

nonisolated struct BooksRAREntry: Sendable, Hashable {
    let path: String
    let dataOffset: Int
    let packedSize: Int
    let unpackedSize: Int
    let isDirectory: Bool
    let isStored: Bool
    let isEncrypted: Bool
    let isSplit: Bool
    let isSolid: Bool

    var isReadable: Bool { isStored && !isEncrypted && !isSplit && !isDirectory && packedSize == unpackedSize }
}

nonisolated final class BooksRARArchive: @unchecked Sendable {
    let data: Data
    let version: Int
    let entries: [BooksRAREntry]
    let isSolid: Bool
    let isMultiVolume: Bool
    let hasEncryptedHeaders: Bool

    private static let signature4: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]
    private static let signature5: [UInt8] = [0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x01, 0x00]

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
        guard let (version, start) = BooksRARArchive.locateSignature(data) else {
            throw DocumentError.corrupted(String(localized: "Not a RAR archive."))
        }
        self.version = version
        if version == 5 {
            let parsed = BooksRARArchive.parseRAR5(data, start: start)
            entries = parsed.entries
            isSolid = parsed.solid
            isMultiVolume = parsed.volume
            hasEncryptedHeaders = parsed.encryptedHeaders
        } else {
            let parsed = BooksRARArchive.parseRAR4(data, start: start)
            entries = parsed.entries
            isSolid = parsed.solid
            isMultiVolume = parsed.volume
            hasEncryptedHeaders = parsed.encryptedHeaders
        }
    }

    static func isRAR(_ data: Data) -> Bool {
        locateSignature(data) != nil
    }

    private static func locateSignature(_ data: Data) -> (Int, Int)? {
        let bytes = [UInt8](data.prefix(8))
        if bytes.count >= 8, Array(bytes[0..<8]) == signature5 { return (5, 8) }
        if bytes.count >= 7, Array(bytes[0..<7]) == signature4 { return (4, 7) }
        let searchLimit = min(data.count, 1_048_576)
        guard searchLimit > 8 else { return nil }
        let head = data.prefix(searchLimit)
        let marker = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07])
        var from = head.startIndex
        while let r = head.range(of: marker, in: from..<head.endIndex) {
            let offset = r.lowerBound - data.startIndex
            if offset + 8 <= data.count {
                let b6 = data[data.startIndex + offset + 6]
                if b6 == 0x00 { return (4, offset + 7) }
                if b6 == 0x01, data[data.startIndex + offset + 7] == 0x00 { return (5, offset + 8) }
            }
            from = r.upperBound
        }
        return nil
    }

    func entryData(_ entry: BooksRAREntry) -> Data? {
        guard entry.isReadable else { return nil }
        let start = entry.dataOffset
        let end = start + entry.packedSize
        guard start >= 0, end <= data.count, start <= end else { return nil }
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + end))
    }

    func entryPrefix(_ entry: BooksRAREntry, maxLength: Int) -> Data? {
        guard entry.isReadable else { return nil }
        let start = entry.dataOffset
        let end = start + min(entry.packedSize, maxLength)
        guard start >= 0, end <= data.count, start <= end else { return nil }
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + end))
    }

    private struct ParseResult {
        var entries: [BooksRAREntry] = []
        var solid = false
        var volume = false
        var encryptedHeaders = false
    }

    private static func byte(_ data: Data, _ offset: Int) -> UInt8 {
        guard offset >= 0, offset < data.count else { return 0 }
        return data[data.startIndex + offset]
    }

    private static func parseRAR4(_ data: Data, start: Int) -> ParseResult {
        var result = ParseResult()
        var pos = start
        let count = data.count
        var iterations = 0
        while pos + 7 <= count, iterations < 1_000_000 {
            iterations += 1
            let type = byte(data, pos + 2)
            let flags = readUInt16(data, pos + 3)
            let headSize = Int(readUInt16(data, pos + 5))
            guard headSize >= 7, pos + headSize <= count else { break }
            var addSize = 0
            switch type {
            case 0x73:
                if flags & 0x0001 != 0 { result.volume = true }
                if flags & 0x0008 != 0 { result.solid = true }
                if flags & 0x0080 != 0 {
                    result.encryptedHeaders = true
                    return result
                }
            case 0x74:
                guard headSize >= 32 else { break }
                var packed = UInt64(readUInt32(data, pos + 7))
                var unpacked = UInt64(readUInt32(data, pos + 11))
                let method = byte(data, pos + 25)
                let nameSize = Int(readUInt16(data, pos + 26))
                var nameOffset = pos + 32
                if flags & 0x0100 != 0 {
                    packed |= UInt64(readUInt32(data, pos + 32)) << 32
                    unpacked |= UInt64(readUInt32(data, pos + 36)) << 32
                    nameOffset = pos + 40
                }
                guard packed < UInt64(Int.max / 2), unpacked < UInt64(Int.max / 2) else { return result }
                addSize = Int(packed)
                let nameEnd = min(nameOffset + nameSize, pos + headSize, count)
                let nameBytes = nameOffset < nameEnd ? [UInt8](data.subdata(in: (data.startIndex + nameOffset)..<(data.startIndex + nameEnd))) : []
                let name = decodeRAR4Name(nameBytes, unicode: flags & 0x0200 != 0)
                let isDirectory = (flags & 0x00E0) == 0x00E0
                let entry = BooksRAREntry(
                    path: name.replacingOccurrences(of: "\\", with: "/"),
                    dataOffset: pos + headSize,
                    packedSize: Int(packed),
                    unpackedSize: Int(unpacked),
                    isDirectory: isDirectory,
                    isStored: method == 0x30,
                    isEncrypted: flags & 0x0004 != 0,
                    isSplit: flags & 0x0003 != 0,
                    isSolid: flags & 0x0010 != 0
                )
                result.entries.append(entry)
            case 0x7B:
                return result
            default:
                if flags & 0x8000 != 0 {
                    addSize = Int(readUInt32(data, pos + 7))
                }
            }
            let next = pos + headSize + addSize
            guard next > pos else { break }
            pos = next
        }
        return result
    }

    private static func decodeRAR4Name(_ bytes: [UInt8], unicode: Bool) -> String {
        if unicode {
            if let zero = bytes.firstIndex(of: 0) {
                let ascii = Array(bytes[..<zero])
                let encoded = Array(bytes[(zero + 1)...])
                if let decoded = decodeRAR4Unicode(ascii: ascii, encoded: encoded), !decoded.isEmpty { return decoded }
                return String(decoding: ascii, as: UTF8.self)
            }
            return String(decoding: bytes, as: UTF8.self)
        }
        if let s = String(bytes: bytes, encoding: .utf8) { return s }
        let cp866 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosRussian.rawValue)))
        if let s = String(bytes: bytes, encoding: cp866) { return s }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func decodeRAR4Unicode(ascii: [UInt8], encoded: [UInt8]) -> String? {
        guard !encoded.isEmpty else { return nil }
        var out: [UInt16] = []
        let maxSize = 4096
        var encPos = 0
        let highByte = UInt16(encoded[encPos])
        encPos += 1
        var flags: UInt8 = 0
        var flagBits = 0
        while encPos < encoded.count && out.count < maxSize {
            if flagBits == 0 {
                flags = encoded[encPos]
                encPos += 1
                flagBits = 8
            }
            switch flags >> 6 {
            case 0:
                guard encPos < encoded.count else { break }
                out.append(UInt16(encoded[encPos]))
                encPos += 1
            case 1:
                guard encPos < encoded.count else { break }
                out.append(UInt16(encoded[encPos]) + (highByte << 8))
                encPos += 1
            case 2:
                guard encPos + 1 < encoded.count else {
                    encPos = encoded.count
                    break
                }
                out.append(UInt16(encoded[encPos]) | (UInt16(encoded[encPos + 1]) << 8))
                encPos += 2
            default:
                guard encPos < encoded.count else { break }
                var length = Int(encoded[encPos])
                encPos += 1
                if length & 0x80 != 0 {
                    guard encPos < encoded.count else { break }
                    let correction = encoded[encPos]
                    encPos += 1
                    length = (length & 0x7F) + 2
                    while length > 0 && out.count < maxSize {
                        let position = out.count
                        let base: UInt8 = position < ascii.count ? ascii[position] : 0
                        out.append(UInt16(base &+ correction) + (highByte << 8))
                        length -= 1
                    }
                } else {
                    length += 2
                    while length > 0 && out.count < maxSize {
                        let position = out.count
                        out.append(UInt16(position < ascii.count ? ascii[position] : 0))
                        length -= 1
                    }
                }
            }
            flags = flags << 2
            flagBits -= 2
        }
        while let last = out.last, last == 0 { out.removeLast() }
        return String(decoding: out, as: UTF16.self)
    }

    private static func readVInt(_ data: Data, _ pos: inout Int, limit: Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var i = 0
        while pos < limit && i < 10 {
            let b = byte(data, pos)
            pos += 1
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
            i += 1
        }
        return nil
    }

    private static func parseRAR5(_ data: Data, start: Int) -> ParseResult {
        var result = ParseResult()
        var pos = start
        let count = data.count
        var iterations = 0
        while pos + 7 <= count, iterations < 1_000_000 {
            iterations += 1
            var p = pos + 4
            guard let headerSize64 = readVInt(data, &p, limit: count), headerSize64 > 0, headerSize64 < 2_097_152 else { break }
            let headerStart = p
            let headerEnd = headerStart + Int(headerSize64)
            guard headerEnd <= count else { break }
            guard let type = readVInt(data, &p, limit: headerEnd), let headerFlags = readVInt(data, &p, limit: headerEnd) else { break }
            var extraSize: UInt64 = 0
            var dataSize: UInt64 = 0
            if headerFlags & 0x0001 != 0 { extraSize = readVInt(data, &p, limit: headerEnd) ?? 0 }
            if headerFlags & 0x0002 != 0 { dataSize = readVInt(data, &p, limit: headerEnd) ?? 0 }
            guard dataSize < UInt64(Int.max / 2), extraSize < headerSize64 + 1 else { break }
            switch type {
            case 1:
                let archiveFlags = readVInt(data, &p, limit: headerEnd) ?? 0
                if archiveFlags & 0x0001 != 0 { result.volume = true }
                if archiveFlags & 0x0004 != 0 { result.solid = true }
            case 2:
                guard let fileFlags = readVInt(data, &p, limit: headerEnd),
                      let unpacked = readVInt(data, &p, limit: headerEnd),
                      readVInt(data, &p, limit: headerEnd) != nil else { break }
                if fileFlags & 0x0002 != 0 { p += 4 }
                if fileFlags & 0x0004 != 0 { p += 4 }
                guard let compression = readVInt(data, &p, limit: headerEnd),
                      readVInt(data, &p, limit: headerEnd) != nil,
                      let nameLength = readVInt(data, &p, limit: headerEnd) else { break }
                let nameEnd = min(p + Int(min(nameLength, 65_536)), headerEnd)
                let name = p < nameEnd ? String(decoding: data.subdata(in: (data.startIndex + p)..<(data.startIndex + nameEnd)), as: UTF8.self) : ""
                var encrypted = false
                if extraSize > 0 {
                    var e = headerEnd - Int(extraSize)
                    while e < headerEnd {
                        guard let recordSize = readVInt(data, &e, limit: headerEnd), recordSize > 0 else { break }
                        let recordStart = e
                        if let recordType = readVInt(data, &e, limit: headerEnd), recordType == 0x01 { encrypted = true }
                        e = recordStart + Int(min(recordSize, UInt64(headerEnd - recordStart)))
                    }
                }
                let method = (compression >> 7) & 0x07
                let entry = BooksRAREntry(
                    path: name.replacingOccurrences(of: "\\", with: "/"),
                    dataOffset: headerEnd,
                    packedSize: Int(dataSize),
                    unpackedSize: fileFlags & 0x0008 != 0 ? Int(dataSize) : Int(min(unpacked, UInt64(Int.max / 2))),
                    isDirectory: fileFlags & 0x0001 != 0,
                    isStored: method == 0,
                    isEncrypted: encrypted,
                    isSplit: headerFlags & 0x0018 != 0,
                    isSolid: compression & 0x0040 != 0
                )
                result.entries.append(entry)
            case 4:
                result.encryptedHeaders = true
                return result
            case 5:
                return result
            default:
                break
            }
            let next = headerEnd + Int(dataSize)
            guard next > pos else { break }
            pos = next
        }
        return result
    }
}
