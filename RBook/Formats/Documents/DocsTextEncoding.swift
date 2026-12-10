import Foundation

nonisolated enum DocsTextEncoding {
    static let cp1251 = String.Encoding.windowsCP1251
    static let cp1252 = String.Encoding.windowsCP1252
    static let koi8r = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.KOI8_R.rawValue)))
    static let cp866 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosRussian.rawValue)))
    static let utf32LE = String.Encoding.utf32LittleEndian
    static let utf32BE = String.Encoding.utf32BigEndian

    struct Detection: Sendable {
        var encoding: String.Encoding
        var bomLength: Int
    }

    static func bom(_ data: Data) -> Detection? {
        let n = data.count
        func b(_ i: Int) -> UInt8 { data[data.startIndex + i] }
        if n >= 4 && b(0) == 0xFF && b(1) == 0xFE && b(2) == 0 && b(3) == 0 { return Detection(encoding: utf32LE, bomLength: 4) }
        if n >= 4 && b(0) == 0 && b(1) == 0 && b(2) == 0xFE && b(3) == 0xFF { return Detection(encoding: utf32BE, bomLength: 4) }
        if n >= 3 && b(0) == 0xEF && b(1) == 0xBB && b(2) == 0xBF { return Detection(encoding: .utf8, bomLength: 3) }
        if n >= 2 && b(0) == 0xFF && b(1) == 0xFE { return Detection(encoding: .utf16LittleEndian, bomLength: 2) }
        if n >= 2 && b(0) == 0xFE && b(1) == 0xFF { return Detection(encoding: .utf16BigEndian, bomLength: 2) }
        return nil
    }

    static func detect(_ data: Data, fullValidation: Bool = true) -> Detection {
        if let d = bom(data) { return d }
        if let utf16 = detectUTF16(data) { return Detection(encoding: utf16, bomLength: 0) }
        let valid: Bool = data.withUnsafeBytes { raw in
            let buf = raw.bindMemory(to: UInt8.self)
            if fullValidation {
                return isValidUTF8(buf, allowTruncatedTail: false)
            }
            let limit = min(buf.count, 256 * 1024)
            return isValidUTF8(UnsafeBufferPointer(rebasing: buf[0..<limit]), allowTruncatedTail: limit < buf.count)
        }
        if valid { return Detection(encoding: .utf8, bomLength: 0) }
        return Detection(encoding: guessSingleByte(data), bomLength: 0)
    }

    static func detectUTF16(_ data: Data) -> String.Encoding? {
        let sampleCount = min(data.count, 8192) & ~1
        guard sampleCount >= 8 else { return nil }
        var evenZero = 0, oddZero = 0
        var evenCyr = 0, oddCyr = 0
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i + 1 < sampleCount {
                let e = p[i], o = p[i + 1]
                if e == 0 { evenZero += 1 }
                if o == 0 { oddZero += 1 }
                if e == 0x04 { evenCyr += 1 }
                if o == 0x04 { oddCyr += 1 }
                i += 2
            }
        }
        let pairs = sampleCount / 2
        let lowNoise = max(1, pairs / 100)
        if oddZero + oddCyr >= pairs * 9 / 10 && evenZero <= lowNoise && oddZero >= pairs / 50 { return .utf16LittleEndian }
        if evenZero + evenCyr >= pairs * 9 / 10 && oddZero <= lowNoise && evenZero >= pairs / 50 { return .utf16BigEndian }
        if oddZero >= pairs / 4 && evenZero <= lowNoise { return .utf16LittleEndian }
        if evenZero >= pairs / 4 && oddZero <= lowNoise { return .utf16BigEndian }
        return nil
    }

    static func isValidUTF8(_ p: UnsafeBufferPointer<UInt8>, allowTruncatedTail: Bool) -> Bool {
        let n = p.count
        var i = 0
        while i < n {
            let c = p[i]
            if c < 0x80 {
                i += 1
                continue
            }
            var need = 0
            var minValue: UInt32 = 0
            var value: UInt32 = 0
            if c & 0xE0 == 0xC0 {
                need = 1; value = UInt32(c & 0x1F); minValue = 0x80
            } else if c & 0xF0 == 0xE0 {
                need = 2; value = UInt32(c & 0x0F); minValue = 0x800
            } else if c & 0xF8 == 0xF0 {
                need = 3; value = UInt32(c & 0x07); minValue = 0x10000
            } else {
                return false
            }
            if i + need >= n {
                guard allowTruncatedTail else { return false }
                var j = i + 1
                while j < n {
                    if p[j] & 0xC0 != 0x80 { return false }
                    j += 1
                }
                return true
            }
            for k in 1...need {
                let cc = p[i + k]
                if cc & 0xC0 != 0x80 { return false }
                value = (value << 6) | UInt32(cc & 0x3F)
            }
            if value < minValue || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) { return false }
            i += need + 1
        }
        return true
    }

    static func guessSingleByte(_ data: Data) -> String.Encoding {
        let sample = data.prefix(96 * 1024)
        var high = 0
        var adjacentHigh = 0
        sample.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            var prevHigh = false
            for i in 0..<p.count {
                let isHigh = p[i] >= 0x80
                if isHigh {
                    high += 1
                    if prevHigh { adjacentHigh += 2 }
                }
                prevHigh = isHigh
            }
        }
        if high == 0 { return cp1252 }
        if adjacentHigh * 3 < high { return cp1252 }
        var best = cp1251
        var bestScore = Int.min
        for enc in [cp1251, koi8r, cp866] {
            guard let s = String(data: sample, encoding: enc) else { continue }
            let score = cyrillicScore(s)
            if score > bestScore {
                bestScore = score
                best = enc
            }
        }
        if bestScore <= 0 { return cp1252 }
        return best
    }

    private static let commonBigrams: Set<String> = [
        "ст", "но", "то", "на", "ен", "ов", "ни", "ра", "во", "ко", "ал", "ер", "пр", "ро", "по", "ос", "го", "не",
        "ре", "ли", "ть", "ел", "ло", "ор", "ет", "ан", "ле", "ка", "ва", "та", "он", "ол", "ом", "де", "ог", "ес",
        "ин", "ой", "ак", "ит", "ск", "че", "ве", "мо", "ее", "ег", "ри", "ны", "ым", "ся"
    ]

    static func cyrillicScore(_ s: String) -> Int {
        var lower = 0, upper = 0, anomalies = 0, junk = 0, bigrams = 0
        var prev: Unicode.Scalar?
        var prevWasLowerCyr = false
        for ch in s.unicodeScalars {
            let v = ch.value
            let isCyr = (v >= 0x410 && v <= 0x44F) || v == 0x401 || v == 0x451
            if isCyr {
                let isLower = (v >= 0x430 && v <= 0x44F) || v == 0x451
                if isLower {
                    lower += 1
                    if let p = prev, prevWasLowerCyr {
                        var pair = ""
                        pair.unicodeScalars.append(p)
                        pair.unicodeScalars.append(ch)
                        if commonBigrams.contains(pair) { bigrams += 1 }
                    }
                } else {
                    upper += 1
                    if prevWasLowerCyr { anomalies += 1 }
                }
                prevWasLowerCyr = isLower
                prev = ch
            } else {
                if v >= 0x80 && v != 0xA0 && v != 0xAB && v != 0xBB && v != 0x2014 && v != 0x2013 && v != 0x2026 && v != 0x201C && v != 0x201D && v != 0x201E && v != 0x2116 {
                    junk += 1
                }
                prevWasLowerCyr = false
                prev = nil
            }
        }
        return lower + bigrams * 3 - anomalies * 6 - junk * 4 - max(0, upper - lower) * 2
    }

    static func encoding(ianaName raw: String) -> String.Encoding? {
        let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t;")).lowercased()
        guard !name.isEmpty else { return nil }
        switch name {
        case "utf-8", "utf8": return .utf8
        case "windows-1251", "cp1251", "win-1251", "x-cp1251": return cp1251
        case "windows-1252", "cp1252", "iso-8859-1", "latin1", "us-ascii", "ascii": return cp1252
        case "koi8-r", "koi8r", "koi8-u": return koi8r
        case "cp866", "ibm866": return cp866
        case "utf-16", "utf16": return .utf16
        case "utf-16le": return .utf16LittleEndian
        case "utf-16be": return .utf16BigEndian
        default: break
        }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    static func decode(_ data: Data, detection: Detection) -> String {
        let body = detection.bomLength > 0 ? data.dropFirst(detection.bomLength) : data[...]
        return decode(Data(body), encoding: detection.encoding)
    }

    static func decode(_ data: Data, encoding: String.Encoding) -> String {
        switch encoding {
        case .utf8:
            return String(decoding: data, as: UTF8.self)
        case .utf16LittleEndian, .utf16BigEndian, .utf16:
            var big = encoding == .utf16BigEndian
            var payload = data[...]
            if encoding == .utf16, data.count >= 2 {
                let b0 = data[data.startIndex], b1 = data[data.startIndex + 1]
                if b0 == 0xFE && b1 == 0xFF { big = true; payload = data.dropFirst(2) }
                else if b0 == 0xFF && b1 == 0xFE { big = false; payload = data.dropFirst(2) }
            }
            return decodeUTF16(Data(payload), bigEndian: big)
        default:
            if isSingleByte(encoding) {
                return String(decoding: transcodeSingleByte(data, encoding: encoding), as: UTF8.self)
            }
            if let s = String(data: data, encoding: encoding) { return s }
            return String(decoding: data, as: UTF8.self)
        }
    }

    static func decodeUTF16(_ data: Data, bigEndian: Bool) -> String {
        let count = data.count / 2
        var units = [UInt16](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                let a = UInt16(p[i * 2]), b = UInt16(p[i * 2 + 1])
                units[i] = bigEndian ? (a << 8 | b) : (b << 8 | a)
            }
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func isSingleByte(_ encoding: String.Encoding) -> Bool {
        encoding == cp1251 || encoding == cp1252 || encoding == koi8r || encoding == cp866 || encoding == .isoLatin1 || encoding == .ascii || encoding == .macOSRoman || encoding == .isoLatin2 || encoding == .windowsCP1250 || encoding == .windowsCP1253 || encoding == .windowsCP1254
    }

    private static let tableLock = NSLock()
    nonisolated(unsafe) private static var tables: [UInt: [[UInt8]]] = [:]

    static func singleByteTable(_ encoding: String.Encoding) -> [[UInt8]] {
        tableLock.lock()
        if let t = tables[encoding.rawValue] {
            tableLock.unlock()
            return t
        }
        tableLock.unlock()
        var table: [[UInt8]] = []
        table.reserveCapacity(256)
        for b in 0..<256 {
            if b < 0x80 {
                table.append([UInt8(b)])
            } else if let s = String(data: Data([UInt8(b)]), encoding: encoding), !s.isEmpty {
                table.append(Array(s.utf8))
            } else if encoding == cp1252, let scalar = Unicode.Scalar(UInt32(b)) {
                table.append(Array(String(Character(scalar)).utf8))
            } else {
                table.append([0xEF, 0xBF, 0xBD])
            }
        }
        tableLock.lock()
        tables[encoding.rawValue] = table
        tableLock.unlock()
        return table
    }

    static func transcodeSingleByte(_ data: Data, encoding: String.Encoding) -> [UInt8] {
        let table = singleByteTable(encoding)
        var out: [UInt8] = []
        out.reserveCapacity(data.count + data.count / 2)
        data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for b in p {
                if b < 0x80 {
                    out.append(b)
                } else {
                    out.append(contentsOf: table[Int(b)])
                }
            }
        }
        return out
    }

    static func utf8Bytes(_ data: Data, detection: Detection) -> [UInt8] {
        let body = detection.bomLength > 0 ? Data(data.dropFirst(detection.bomLength)) : data
        let enc = detection.encoding
        if enc == .utf8 {
            return [UInt8](body)
        }
        if isSingleByte(enc) {
            return transcodeSingleByte(body, encoding: enc)
        }
        return Array(decode(body, encoding: enc).utf8)
    }
}
