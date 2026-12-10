import Foundation
import CoreGraphics

nonisolated final class DjVuFileBytes: @unchecked Sendable {
    let data: Data
    let key: String

    init(data: Data, key: String) {
        self.data = data.startIndex == 0 ? data : Data(data)
        self.key = key
    }

    convenience init(url: URL) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.alwaysMapped])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw DocumentError.notFound
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw DocumentError.accessDenied
        }
        self.init(data: data, key: url.standardizedFileURL.path)
    }

    var count: Int { data.count }

    func u8(_ offset: Int) -> Int {
        guard offset >= 0 && offset < data.count else { return 0 }
        return Int(data[offset])
    }

    func u32be(_ offset: Int) -> Int {
        guard offset >= 0 && offset + 4 <= data.count else { return 0 }
        return (Int(data[offset]) << 24) | (Int(data[offset + 1]) << 16) | (Int(data[offset + 2]) << 8) | Int(data[offset + 3])
    }

    func fourCC(_ offset: Int) -> String {
        guard offset >= 0 && offset + 4 <= data.count else { return "" }
        var scalars = String.UnicodeScalarView()
        for i in 0..<4 {
            scalars.append(Unicode.Scalar(data[offset + i]))
        }
        return String(scalars)
    }

    func bytes(_ start: Int, _ length: Int) -> [UInt8] {
        let lower = max(0, min(start, data.count))
        let upper = max(lower, min(start + length, data.count))
        return [UInt8](data[lower..<upper])
    }
}

nonisolated struct DjVuChunk: Sendable {
    let id: String
    let headerOffset: Int
    let start: Int
    let length: Int
    let formType: String?

    var end: Int { start + length }
}

nonisolated struct DjVuChunkRef: Sendable {
    let file: DjVuFileBytes
    let chunk: DjVuChunk

    var id: String { chunk.id }
    var cacheKey: String { "\(file.key)#\(chunk.start)" }

    func payload() -> [UInt8] {
        file.bytes(chunk.start, chunk.length)
    }
}

nonisolated enum DjVuIFF {
    static func readChunk(in file: DjVuFileBytes, at offset: Int, limit: Int) -> DjVuChunk? {
        guard offset >= 0, offset + 8 <= limit, offset + 8 <= file.count else { return nil }
        let id = file.fourCC(offset)
        guard id.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value < 0x7f }) else { return nil }
        let declared = file.u32be(offset + 4)
        let payloadStart = offset + 8
        let available = max(0, min(limit, file.count) - payloadStart)
        let length = min(declared, available)
        if id == "FORM" || id == "LIST" || id == "PROP" || id == "CAT " {
            guard length >= 4 else { return nil }
            let type = file.fourCC(payloadStart)
            return DjVuChunk(id: id, headerOffset: offset, start: payloadStart + 4, length: length - 4, formType: type)
        }
        return DjVuChunk(id: id, headerOffset: offset, start: payloadStart, length: length, formType: nil)
    }

    static func children(of form: DjVuChunk, in file: DjVuFileBytes) -> [DjVuChunk] {
        var result: [DjVuChunk] = []
        var offset = form.start
        let limit = min(form.end, file.count)
        let base = form.headerOffset
        while offset + 8 <= limit {
            guard let chunk = readChunk(in: file, at: offset, limit: limit) else { break }
            result.append(chunk)
            var next = chunk.end
            if (next - base) & 1 == 1 { next += 1 }
            guard next > offset else { break }
            offset = next
            if result.count > 1_000_000 { break }
        }
        return result
    }

    static func topForm(in file: DjVuFileBytes, at offset: Int = 0) -> DjVuChunk? {
        var position = offset
        if file.fourCC(position) == "AT&T" { position += 4 }
        guard file.fourCC(position) == "FORM" else { return nil }
        return readChunk(in: file, at: position, limit: file.count)
    }
}

nonisolated enum DjVuComponentKind: Sendable {
    case include
    case page
    case thumbnails
    case sharedAnnotations
}

nonisolated struct DjVuComponent: Sendable {
    let id: String
    let name: String
    let title: String
    let kind: DjVuComponentKind
    let offset: Int
    let size: Int
}

nonisolated struct DjVuDirectory: Sendable {
    let isBundled: Bool
    let components: [DjVuComponent]

    static func parse(_ payload: [UInt8]) throws -> DjVuDirectory {
        guard payload.count >= 3 else { throw DocumentError.corrupted("The DjVu directory is empty.") }
        let flags = Int(payload[0])
        let bundled = flags & 0x80 != 0
        let version = flags & 0x7f
        let count = (Int(payload[1]) << 8) | Int(payload[2])
        var position = 3
        var offsets = [Int](repeating: 0, count: count)
        var sizes = [Int](repeating: 0, count: count)
        if bundled {
            let entry = version == 0 ? 7 : 4
            guard payload.count >= position + entry * count else {
                throw DocumentError.corrupted("The DjVu directory is truncated.")
            }
            for i in 0..<count {
                offsets[i] = (Int(payload[position]) << 24) | (Int(payload[position + 1]) << 16) | (Int(payload[position + 2]) << 8) | Int(payload[position + 3])
                position += 4
                if version == 0 {
                    sizes[i] = (Int(payload[position]) << 16) | (Int(payload[position + 1]) << 8) | Int(payload[position + 2])
                    position += 3
                }
            }
        }
        guard count > 0 else { return DjVuDirectory(isBundled: bundled, components: []) }
        let rest = try DjVuBZZ.decode(payload, start: position)
        var cursor = 0
        func read8() -> Int {
            guard cursor < rest.count else { return 0 }
            defer { cursor += 1 }
            return Int(rest[cursor])
        }
        if version > 0 {
            for i in 0..<count {
                let b0 = read8(), b1 = read8(), b2 = read8()
                sizes[i] = (b0 << 16) | (b1 << 8) | b2
            }
        }
        var fileFlags = [Int](repeating: 0, count: count)
        for i in 0..<count {
            var f = read8()
            if version == 0 {
                var converted = (f & 1) != 0 ? 1 : 0
                if f & 2 != 0 { converted |= 0x80 }
                if f & 4 != 0 { converted |= 0x40 }
                f = converted
            }
            fileFlags[i] = f
        }
        func readString() -> String {
            let begin = min(cursor, rest.count)
            var end = begin
            while end < rest.count && rest[end] != 0 { end += 1 }
            cursor = end + 1
            return DjVuText.decodeString(rest[begin..<end])
        }
        var components: [DjVuComponent] = []
        components.reserveCapacity(count)
        for i in 0..<count {
            let f = fileFlags[i]
            let id = readString()
            let name = f & 0x80 != 0 ? readString() : id
            let title = f & 0x40 != 0 ? readString() : id
            let kind: DjVuComponentKind
            switch f & 0x3f {
            case 1: kind = .page
            case 2: kind = .thumbnails
            case 3: kind = .sharedAnnotations
            default: kind = .include
            }
            components.append(DjVuComponent(id: id, name: name, title: title, kind: kind, offset: offsets[i], size: sizes[i]))
        }
        return DjVuDirectory(isBundled: bundled, components: components)
    }
}

nonisolated struct DjVuPageInfo: Sendable {
    var width: Int
    var height: Int
    var version: Int = 26
    var dpi: Int = 300
    var gamma: Double = 2.2
    var rotation: Int = 0

    static func parse(_ bytes: [UInt8]) -> DjVuPageInfo? {
        guard bytes.count >= 5 else { return nil }
        let width = (Int(bytes[0]) << 8) | Int(bytes[1])
        let height = (Int(bytes[2]) << 8) | Int(bytes[3])
        guard width > 0 && height > 0 else { return nil }
        var info = DjVuPageInfo(width: width, height: height)
        info.version = Int(bytes[4])
        if bytes.count >= 6 && bytes[5] != 0xff {
            info.version = (Int(bytes[5]) << 8) | Int(bytes[4])
        }
        if bytes.count >= 8 && bytes[7] != 0xff {
            info.dpi = (Int(bytes[7]) << 8) | Int(bytes[6])
        }
        if bytes.count >= 9 {
            info.gamma = Double(bytes[8]) / 10.0
        }
        if info.gamma < 0.3 { info.gamma = 0.3 }
        if info.gamma > 5.0 { info.gamma = 5.0 }
        if info.dpi < 25 || info.dpi > 6000 { info.dpi = 300 }
        if bytes.count >= 10 && info.version >= 22 {
            switch bytes[9] & 0x07 {
            case 6: info.rotation = 1
            case 2: info.rotation = 2
            case 5: info.rotation = 3
            default: info.rotation = 0
            }
        }
        return info
    }

    var displaySize: CGSize {
        rotation % 2 == 1 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}

nonisolated struct DjVuPageParts: Sendable {
    var info: DjVuPageInfo?
    var mask: DjVuChunkRef?
    var mmrMask: DjVuChunkRef?
    var dictionary: DjVuChunkRef?
    var background44: [DjVuChunkRef] = []
    var foreground44: [DjVuChunkRef] = []
    var backgroundJPEG: DjVuChunkRef?
    var foregroundJPEG: DjVuChunkRef?
    var backgroundJ2K: DjVuChunkRef?
    var foregroundJ2K: DjVuChunkRef?
    var foregroundPalette: DjVuChunkRef?
    var text: DjVuChunkRef?
    var annotations: [DjVuChunkRef] = []
    var isPhotoForm = false
}
