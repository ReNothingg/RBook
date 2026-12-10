import Foundation

nonisolated enum DjVuText {
    static func decodeString<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        let array = Array(bytes)
        if let utf8 = String(validating: array, as: UTF8.self) {
            return utf8
        }
        if let cp1251 = String(data: Data(array), encoding: .windowsCP1251) {
            return cp1251
        }
        return String(decoding: array, as: UTF8.self)
    }

    static func payload(of ref: DjVuChunkRef) -> [UInt8]? {
        let raw = ref.payload()
        if ref.id.hasSuffix("z") {
            return try? DjVuBZZ.decode(raw)
        }
        return raw
    }

    static func hiddenText(from ref: DjVuChunkRef) -> String? {
        guard let bytes = payload(of: ref) else { return nil }
        return hiddenText(fromPayload: bytes)
    }

    static func hiddenText(fromPayload bytes: [UInt8]) -> String? {
        guard bytes.count >= 3 else { return nil }
        let length = (Int(bytes[0]) << 16) | (Int(bytes[1]) << 8) | Int(bytes[2])
        let end = min(bytes.count, 3 + length)
        guard end > 3 else { return nil }
        let text = Array(bytes[3..<end])
        var breaks = [UInt8](repeating: 0, count: text.count + 1)
        if 3 + length < bytes.count && bytes[3 + length] == DjVuTextZones.version {
            var parser = DjVuTextZones(bytes: bytes, position: 4 + length, textLength: text.count)
            parser.markBreaks(into: &breaks)
        }
        return compose(text: text, breaks: breaks)
    }

    private static func compose(text: [UInt8], breaks: [UInt8]) -> String? {
        var out: [UInt8] = []
        out.reserveCapacity(text.count + text.count / 4)
        var pending: UInt8 = 0
        for i in 0..<text.count {
            let c = text[i]
            if c & 0xC0 != 0x80 && breaks[i] > pending {
                pending = breaks[i]
            }
            switch c {
            case 0x0B, 0x1D, 0x1F:
                pending = max(pending, 3)
            case 0x0A, 0x0D:
                pending = max(pending, 2)
            case 0x20, 0x09:
                pending = max(pending, 1)
            case 0x00..<0x20, 0x7F:
                continue
            default:
                if c & 0xC0 != 0x80 {
                    if !out.isEmpty {
                        switch pending {
                        case 1: out.append(0x20)
                        case 2: out.append(0x0A)
                        case 3: out.append(contentsOf: [0x0A, 0x0A])
                        default: break
                        }
                    }
                    pending = 0
                }
                out.append(c)
            }
        }
        guard !out.isEmpty else { return nil }
        let string = decodeString(out)
        return normalizeHiddenText(string)
    }

    static func normalizeHiddenText(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        var pendingNewlines = 0
        var pendingSpace = false
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x0A, 0x0B, 0x1D, 0x1F, 0x0D:
                pendingNewlines = min(2, pendingNewlines + (scalar.value == 0x0A || scalar.value == 0x0D ? 1 : 2))
                pendingSpace = false
            case 0x20, 0x09, 0xA0:
                pendingSpace = true
            case 0x00..<0x20, 0x7F:
                continue
            default:
                if !scalars.isEmpty {
                    if pendingNewlines > 0 {
                        for _ in 0..<pendingNewlines { scalars.append("\n") }
                    } else if pendingSpace {
                        scalars.append(" ")
                    }
                }
                pendingNewlines = 0
                pendingSpace = false
                scalars.append(scalar)
            }
        }
        let text = String(scalars)
        return text.isEmpty ? nil : text
    }
}

nonisolated struct DjVuTextZones {
    static let version: UInt8 = 1
    private static let maxZones = 2_000_000
    private static let maxDepth = 16

    private struct Zone {
        var type: Int
        var start: Int
        var length: Int
    }

    private let bytes: [UInt8]
    private var position: Int
    private let textLength: Int
    private var zones = 0

    init(bytes: [UInt8], position: Int, textLength: Int) {
        self.bytes = bytes
        self.position = position
        self.textLength = textLength
    }

    mutating func markBreaks(into breaks: inout [UInt8]) {
        _ = decodeZone(parent: nil, previous: nil, depth: 0, breaks: &breaks)
    }

    private mutating func read(_ count: Int) -> Int? {
        guard position + count <= bytes.count else { return nil }
        var value = 0
        for i in 0..<count { value = (value << 8) | Int(bytes[position + i]) }
        position += count
        return value
    }

    private mutating func decodeZone(parent: Zone?, previous: Zone?, depth: Int, breaks: inout [UInt8]) -> Zone? {
        zones += 1
        guard zones <= Self.maxZones, depth <= Self.maxDepth,
              let type = read(1), (1...7).contains(type),
              read(8) != nil,
              let rawStart = read(2), let length = read(3), let childCount = read(3) else {
            return nil
        }
        var start = rawStart - 0x8000
        if let previous {
            start += previous.start + previous.length
        } else if let parent {
            start += parent.start
        }
        let zone = Zone(type: type, start: start, length: length)
        let valid = start >= 0 && length >= 0 && start + length <= textLength
        var last: Zone?
        var remaining = childCount
        while remaining > 0 {
            guard let child = decodeZone(parent: zone, previous: last, depth: depth + 1, breaks: &breaks) else { return nil }
            last = child
            remaining -= 1
        }
        if valid {
            let strength: UInt8
            switch type {
            case 2, 3, 4: strength = 3
            case 5: strength = 2
            case 6: strength = 1
            default: strength = 0
            }
            if strength > 0 {
                if breaks[start] < strength { breaks[start] = strength }
                if breaks[start + length] < strength { breaks[start + length] = strength }
            }
        }
        return zone
    }
}

nonisolated indirect enum DjVuSExpression: Sendable {
    case symbol(String)
    case string(String)
    case list([DjVuSExpression])

    var symbolValue: String? {
        if case .symbol(let s) = self { return s }
        return nil
    }

    var textValue: String? {
        switch self {
        case .symbol(let s), .string(let s): return s
        case .list: return nil
        }
    }

    var items: [DjVuSExpression]? {
        if case .list(let l) = self { return l }
        return nil
    }
}

nonisolated struct DjVuSExpressionParser {
    private let bytes: [UInt8]
    private var position = 0
    private var nodes = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    static func parse(_ bytes: [UInt8]) -> [DjVuSExpression] {
        var parser = DjVuSExpressionParser(bytes)
        var result: [DjVuSExpression] = []
        while let expr = parser.next(depth: 0) {
            result.append(expr)
        }
        return result
    }

    private mutating func skipSpace() {
        while position < bytes.count {
            let c = bytes[position]
            if c == 0x3B {
                while position < bytes.count && bytes[position] != 0x0A { position += 1 }
            } else if c <= 0x20 {
                position += 1
            } else {
                return
            }
        }
    }

    private mutating func next(depth: Int) -> DjVuSExpression? {
        nodes += 1
        guard nodes < 200_000 else { return nil }
        skipSpace()
        guard position < bytes.count else { return nil }
        let c = bytes[position]
        switch c {
        case 0x28:
            position += 1
            var list: [DjVuSExpression] = []
            while true {
                skipSpace()
                guard position < bytes.count else { return .list(list) }
                if bytes[position] == 0x29 {
                    position += 1
                    return .list(list)
                }
                guard depth < 64, let item = next(depth: depth + 1) else {
                    skipBalanced()
                    return .list(list)
                }
                list.append(item)
            }
        case 0x29:
            position += 1
            return next(depth: depth)
        case 0x22:
            position += 1
            return .string(readString())
        default:
            let start = position
            while position < bytes.count {
                let b = bytes[position]
                if b <= 0x20 || b == 0x28 || b == 0x29 || b == 0x22 { break }
                position += 1
            }
            return .symbol(DjVuText.decodeString(bytes[start..<position]))
        }
    }

    private mutating func skipBalanced() {
        var level = 1
        while position < bytes.count && level > 0 {
            if bytes[position] == 0x28 { level += 1 }
            if bytes[position] == 0x29 { level -= 1 }
            position += 1
        }
    }

    private mutating func readString() -> String {
        var out: [UInt8] = []
        while position < bytes.count {
            let c = bytes[position]
            position += 1
            if c == 0x22 { break }
            if c == 0x5C && position < bytes.count {
                let e = bytes[position]
                position += 1
                switch e {
                case UInt8(ascii: "n"): out.append(0x0A)
                case UInt8(ascii: "t"): out.append(0x09)
                case UInt8(ascii: "r"): out.append(0x0D)
                case UInt8(ascii: "b"): out.append(0x08)
                case UInt8(ascii: "f"): out.append(0x0C)
                case UInt8(ascii: "v"): out.append(0x0B)
                case UInt8(ascii: "a"): out.append(0x07)
                case UInt8(ascii: "0")...UInt8(ascii: "7"):
                    var value = Int(e - UInt8(ascii: "0"))
                    var digits = 1
                    while digits < 3 && position < bytes.count, bytes[position] >= UInt8(ascii: "0"), bytes[position] <= UInt8(ascii: "7") {
                        value = value * 8 + Int(bytes[position] - UInt8(ascii: "0"))
                        position += 1
                        digits += 1
                    }
                    out.append(UInt8(truncatingIfNeeded: value))
                default:
                    out.append(e)
                }
            } else {
                out.append(c)
            }
        }
        return DjVuText.decodeString(out)
    }
}

nonisolated enum DjVuAnnotations {
    static func metadata(from refs: [DjVuChunkRef]) -> [String: String] {
        var result: [String: String] = [:]
        for ref in refs {
            guard let bytes = DjVuText.payload(of: ref), !bytes.isEmpty else { continue }
            let pairs = ref.id.hasPrefix("MET") ? parseMetaChunk(bytes) : parseAnnotation(bytes)
            for (key, value) in pairs where result[key] == nil {
                result[key] = value
            }
        }
        return result
    }

    static func parseAnnotation(_ bytes: [UInt8]) -> [(String, String)] {
        var pairs: [(String, String)] = []
        for expr in DjVuSExpressionParser.parse(bytes) {
            guard let items = expr.items, let head = items.first?.symbolValue, head == "metadata" else { continue }
            pairs.append(contentsOf: metadataPairs(items.dropFirst()))
        }
        return pairs
    }

    static func parseMetaChunk(_ bytes: [UInt8]) -> [(String, String)] {
        let exprs = DjVuSExpressionParser.parse(bytes)
        var pairs: [(String, String)] = []
        var sawList = false
        for expr in exprs {
            guard let items = expr.items else { continue }
            sawList = true
            if items.first?.symbolValue == "metadata" {
                pairs.append(contentsOf: metadataPairs(items.dropFirst()))
            } else {
                pairs.append(contentsOf: metadataPairs([expr]))
            }
        }
        if sawList { return pairs }
        let text = DjVuText.decodeString(bytes)
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard let split = trimmed.firstIndex(where: { $0 == "\t" || $0 == " " }) else { continue }
            let key = String(trimmed[..<split])
            var value = trimmed[split...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty && !value.isEmpty { pairs.append((key, value)) }
        }
        return pairs
    }

    private static func metadataPairs<S: Sequence>(_ entries: S) -> [(String, String)] where S.Element == DjVuSExpression {
        var pairs: [(String, String)] = []
        for entry in entries {
            guard let items = entry.items, items.count >= 2, let key = items[0].symbolValue else { continue }
            let values = items.dropFirst().compactMap { $0.textValue }
            let value = values.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { pairs.append((key, value)) }
        }
        return pairs
    }

    static func apply(_ meta: [String: String], to metadata: inout BookMetadata) {
        func value(_ keys: [String]) -> String? {
            for key in keys {
                if let v = meta[key], !v.isEmpty { return v }
                if let match = meta.first(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }), !match.value.isEmpty {
                    return match.value
                }
            }
            return nil
        }
        if let title = value(["title", "Title", "booktitle"]) {
            metadata.title = title
        }
        if let author = value(["author", "Author", "Creator", "editor"]) {
            let separators = [" and ", ";", " & "]
            var parts = [author]
            for separator in separators {
                parts = parts.flatMap { $0.components(separatedBy: separator) }
            }
            let authors = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if !authors.isEmpty { metadata.authors = authors }
        }
        if let publisher = value(["publisher", "Publisher", "organization", "institution"]) {
            metadata.publisher = publisher
        }
        if let year = value(["year", "Year"]) {
            metadata.year = year
        } else if let date = value(["CreationDate", "date"]), let range = date.range(of: "[12][0-9]{3}", options: .regularExpression) {
            metadata.year = String(date[range])
        }
        if let series = value(["series", "Series"]) {
            metadata.series = series
        }
        if let volume = value(["volume", "number"]), let index = Double(volume) {
            metadata.seriesIndex = index
        }
        if let summary = value(["Subject", "abstract", "annote", "note", "description"]) {
            metadata.summary = summary
        }
        if let language = value(["language", "lang", "Language"]) {
            metadata.language = language
        }
        if let identifier = value(["isbn", "ISBN", "issn", "doi", "DOI", "identifier"]) {
            metadata.identifier = identifier
        }
        if let keywords = value(["Keywords", "keywords"]) {
            let genres = keywords.split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !genres.isEmpty { metadata.genres = genres }
        }
    }
}

nonisolated struct DjVuBookmark: Sendable {
    let title: String
    let url: String
    let level: Int
}

nonisolated enum DjVuNavigation {
    static func bookmarks(from ref: DjVuChunkRef) -> [DjVuBookmark] {
        guard let bytes = try? DjVuBZZ.decode(ref.payload()), bytes.count >= 2 else { return [] }
        let total = (Int(bytes[0]) << 8) | Int(bytes[1])
        var cursor = 2
        var flat: [(count: Int, title: String, url: String)] = []
        while flat.count < total && cursor + 4 <= bytes.count {
            let count = Int(bytes[cursor])
            let textSize = (Int(bytes[cursor + 1]) << 16) | (Int(bytes[cursor + 2]) << 8) | Int(bytes[cursor + 3])
            cursor += 4
            let textEnd = min(bytes.count, cursor + textSize)
            let title = DjVuText.decodeString(bytes[cursor..<textEnd])
            cursor = textEnd
            guard cursor + 3 <= bytes.count else {
                flat.append((count, title, ""))
                break
            }
            let urlSize = (Int(bytes[cursor]) << 16) | (Int(bytes[cursor + 1]) << 8) | Int(bytes[cursor + 2])
            cursor += 3
            let urlEnd = min(bytes.count, cursor + urlSize)
            let url = DjVuText.decodeString(bytes[cursor..<urlEnd])
            cursor = urlEnd
            flat.append((count, title, url))
        }
        var result: [DjVuBookmark] = []
        result.reserveCapacity(flat.count)
        var index = 0
        func visit(level: Int, siblings: Int) {
            var remaining = siblings
            while remaining > 0 && index < flat.count {
                let entry = flat[index]
                index += 1
                remaining -= 1
                let cleaned = entry.title.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
                result.append(DjVuBookmark(title: cleaned, url: entry.url, level: level))
                if entry.count > 0 && level < 32 {
                    visit(level: level + 1, siblings: entry.count)
                }
            }
        }
        while index < flat.count {
            visit(level: 0, siblings: flat.count - index)
        }
        return result
    }
}

nonisolated struct DjVuRGB: Sendable, Hashable {
    var r: UInt8
    var g: UInt8
    var b: UInt8
}

nonisolated struct DjVuPalette: Sendable {
    var colors: [DjVuRGB]
    var indices: [UInt16]

    static func parse(_ bytes: [UInt8]) -> DjVuPalette? {
        guard bytes.count >= 3 else { return nil }
        let version = Int(bytes[0])
        guard version & 0x7f == 0 else { return nil }
        let size = (Int(bytes[1]) << 8) | Int(bytes[2])
        var cursor = 3
        guard bytes.count >= cursor + size * 3 else { return nil }
        var colors: [DjVuRGB] = []
        colors.reserveCapacity(size)
        for _ in 0..<size {
            colors.append(DjVuRGB(r: bytes[cursor + 2], g: bytes[cursor + 1], b: bytes[cursor]))
            cursor += 3
        }
        var indices: [UInt16] = []
        if version & 0x80 != 0, cursor + 3 <= bytes.count {
            let count = (Int(bytes[cursor]) << 16) | (Int(bytes[cursor + 1]) << 8) | Int(bytes[cursor + 2])
            cursor += 3
            if let data = try? DjVuBZZ.decode(bytes, start: cursor) {
                let available = min(count, data.count / 2)
                indices.reserveCapacity(available)
                for i in 0..<available {
                    let value = (Int(data[2 * i]) << 8) | Int(data[2 * i + 1])
                    indices.append(UInt16(value < size ? value : 0))
                }
            }
        }
        guard !colors.isEmpty else { return nil }
        return DjVuPalette(colors: colors, indices: indices)
    }

    var isGrayscale: Bool {
        colors.allSatisfy { $0.r == $0.g && $0.g == $0.b }
    }
}
