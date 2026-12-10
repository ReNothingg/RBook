import Foundation

nonisolated enum MOBIBytes {
    @inline(__always) static func u8(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o < d.count else { return 0 }
        return Int(d[d.startIndex + o])
    }

    @inline(__always) static func u16(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 2 <= d.count else { return 0 }
        let i = d.startIndex + o
        return Int(d[i]) << 8 | Int(d[i + 1])
    }

    @inline(__always) static func u32(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 4 <= d.count else { return 0 }
        let i = d.startIndex + o
        return Int(d[i]) << 24 | Int(d[i + 1]) << 16 | Int(d[i + 2]) << 8 | Int(d[i + 3])
    }

    @inline(__always) static func u32(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 4 <= b.count else { return 0 }
        return Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3])
    }

    @inline(__always) static func u16(_ b: [UInt8], _ o: Int) -> Int {
        guard o >= 0, o + 2 <= b.count else { return 0 }
        return Int(b[o]) << 8 | Int(b[o + 1])
    }

    static func ascii(_ d: Data, _ o: Int, _ n: Int) -> String {
        guard o >= 0, o + n <= d.count else { return "" }
        return String(decoding: d[(d.startIndex + o)..<(d.startIndex + o + n)], as: UTF8.self)
    }

    static func slice(_ d: Data, _ o: Int, _ n: Int) -> Data {
        guard o >= 0, n > 0, o < d.count else { return Data() }
        let end = min(d.count, o + n)
        return d.subdata(in: (d.startIndex + o)..<(d.startIndex + end))
    }

    static func varintForward(_ b: [UInt8], _ offset: Int) -> (consumed: Int, value: Int) {
        var value = 0
        var consumed = 0
        while offset + consumed < b.count && consumed < 5 {
            let v = Int(b[offset + consumed])
            consumed += 1
            value = (value << 7) | (v & 0x7F)
            if v & 0x80 != 0 { break }
        }
        return (consumed, value)
    }

    static func fromBase32(_ s: Substring) -> Int? {
        var v = 0
        guard !s.isEmpty, s.count <= 12 else { return nil }
        for ch in s.uppercased() {
            guard let a = ch.asciiValue else { return nil }
            let d: Int
            if a >= 48 && a <= 57 { d = Int(a) - 48 }
            else if a >= 65 && a <= 86 { d = Int(a) - 55 }
            else { return nil }
            v = v * 32 + d
        }
        return v
    }
}

nonisolated struct MOBIPalmDB: @unchecked Sendable {
    let data: Data
    let offsets: [Int]
    let name: String
    let type: String
    let creator: String

    init(data: Data) throws {
        guard data.count >= 86 else { throw DocumentError.corrupted("The file is too small to be a Mobipocket book.") }
        self.data = data
        let nameData = MOBIBytes.slice(data, 0, 32)
        let rawName = nameData.prefix { $0 != 0 }
        self.name = String(decoding: rawName, as: UTF8.self)
        self.type = MOBIBytes.ascii(data, 60, 4)
        self.creator = MOBIBytes.ascii(data, 64, 4)
        let count = MOBIBytes.u16(data, 76)
        guard count > 0, 78 + count * 8 <= data.count else { throw DocumentError.corrupted("Invalid record table.") }
        var offs: [Int] = []
        offs.reserveCapacity(count)
        var last = 0
        for i in 0..<count {
            var o = MOBIBytes.u32(data, 78 + i * 8)
            if o < last || o > data.count { o = last }
            offs.append(o)
            last = o
        }
        self.offsets = offs
    }

    var count: Int { offsets.count }

    func range(_ i: Int) -> Range<Int>? {
        guard i >= 0, i < offsets.count else { return nil }
        let start = offsets[i]
        let end = i + 1 < offsets.count ? offsets[i + 1] : data.count
        guard start <= end, end <= data.count else { return nil }
        return start..<end
    }

    func record(_ i: Int) -> Data {
        guard let r = range(i), !r.isEmpty else { return Data() }
        return data.subdata(in: (data.startIndex + r.lowerBound)..<(data.startIndex + r.upperBound))
    }

    func recordBytes(_ i: Int) -> [UInt8] {
        guard let r = range(i), !r.isEmpty else { return [] }
        return [UInt8](data[(data.startIndex + r.lowerBound)..<(data.startIndex + r.upperBound)])
    }

    func recordPrefix(_ i: Int, _ n: Int) -> Data {
        guard let r = range(i), !r.isEmpty else { return Data() }
        let end = min(r.upperBound, r.lowerBound + n)
        return data.subdata(in: (data.startIndex + r.lowerBound)..<(data.startIndex + end))
    }
}

nonisolated enum MOBIDecompress {
    static func trailingSize(_ rec: [UInt8], flags: Int) -> Int {
        var size = rec.count
        func entrySize(_ end: Int) -> Int {
            var bitpos = 0
            var result = 0
            var s = end
            guard s > 0 else { return 0 }
            while true {
                let v = Int(rec[s - 1])
                result |= (v & 0x7F) << bitpos
                bitpos += 7
                s -= 1
                if v & 0x80 != 0 || bitpos >= 28 || s == 0 { return result }
            }
        }
        var num = 0
        var f = flags >> 1
        while f != 0 {
            if f & 1 != 0 {
                let remaining = size - num
                guard remaining > 0 else { return rec.count }
                num += entrySize(remaining)
                if num > size { return rec.count }
            }
            f >>= 1
        }
        if flags & 1 != 0 {
            let idx = size - num - 1
            if idx >= 0 && idx < rec.count {
                num += (Int(rec[idx]) & 0x3) + 1
            }
        }
        size = min(num, rec.count)
        return size
    }

    static func stripTrailing(_ rec: [UInt8], flags: Int) -> ArraySlice<UInt8> {
        guard flags != 0 else { return rec[...] }
        let t = trailingSize(rec, flags: flags)
        return rec[0..<(rec.count - t)]
    }

    static func palmDOC(_ input: ArraySlice<UInt8>, into out: inout [UInt8]) {
        var i = input.startIndex
        let end = input.endIndex
        let base = out.count
        while i < end {
            let c = Int(input[i])
            i += 1
            if c == 0 || (c >= 0x09 && c <= 0x7F) {
                out.append(UInt8(c))
            } else if c >= 0x01 && c <= 0x08 {
                let n = min(c, end - i)
                if n > 0 {
                    out.append(contentsOf: input[i..<(i + n)])
                    i += n
                }
            } else if c >= 0x80 && c <= 0xBF {
                guard i < end else { break }
                let next = Int(input[i])
                i += 1
                let pair = (c << 8) | next
                let distance = (pair >> 3) & 0x7FF
                let length = (pair & 0x7) + 3
                let produced = out.count - base
                if distance == 0 || distance > produced { continue }
                var src = out.count - distance
                for _ in 0..<length {
                    out.append(out[src])
                    src += 1
                }
            } else {
                out.append(0x20)
                out.append(UInt8(c ^ 0x80))
            }
        }
    }
}

nonisolated final class MOBIHuffReader {
    private var dict1: [(codelen: Int, term: Bool, maxcode: UInt64)] = []
    private var mincode: [UInt64] = []
    private var maxcode: [UInt64] = []
    private var dictionary: [([UInt8], Bool)?] = []

    init(records: [Data]) throws {
        guard let huff = records.first else { throw DocumentError.corrupted("Missing HUFF record.") }
        try loadHuff(huff)
        for cdic in records.dropFirst() {
            try loadCdic(cdic)
        }
        guard !dictionary.isEmpty else { throw DocumentError.corrupted("Empty CDIC dictionary.") }
    }

    private func loadHuff(_ d: Data) throws {
        guard MOBIBytes.ascii(d, 0, 4) == "HUFF", MOBIBytes.u32(d, 4) == 0x18 else { throw DocumentError.corrupted("Invalid HUFF header.") }
        let off1 = MOBIBytes.u32(d, 8)
        let off2 = MOBIBytes.u32(d, 12)
        guard off1 + 1024 <= d.count, off2 + 256 <= d.count else { throw DocumentError.corrupted("Truncated HUFF record.") }
        dict1.reserveCapacity(256)
        for i in 0..<256 {
            let v = MOBIBytes.u32(d, off1 + i * 4)
            let codelen = v & 0x1F
            let term = v & 0x80 != 0
            guard codelen != 0 else { throw DocumentError.corrupted("Invalid HUFF code length.") }
            let mc = UInt64(v >> 8)
            let maxc = ((mc + 1) << UInt64(32 - codelen)) &- 1
            dict1.append((codelen, term, maxc))
        }
        mincode = [0]
        maxcode = [UInt64(0xFFFF_FFFF)]
        for codelen in 1...32 {
            let minV = UInt64(MOBIBytes.u32(d, off2 + (codelen - 1) * 8))
            let maxV = UInt64(MOBIBytes.u32(d, off2 + (codelen - 1) * 8 + 4))
            mincode.append(minV << UInt64(32 - codelen))
            maxcode.append(((maxV + 1) << UInt64(32 - codelen)) &- 1)
        }
    }

    private func loadCdic(_ d: Data) throws {
        guard MOBIBytes.ascii(d, 0, 4) == "CDIC", MOBIBytes.u32(d, 4) == 0x10 else { throw DocumentError.corrupted("Invalid CDIC header.") }
        let phrases = MOBIBytes.u32(d, 8)
        let bits = min(MOBIBytes.u32(d, 12), 20)
        let n = min(1 << bits, max(0, phrases - dictionary.count), max(0, (d.count - 16) / 2))
        for i in 0..<n {
            let off = MOBIBytes.u16(d, 16 + i * 2)
            let blen = MOBIBytes.u16(d, 16 + off)
            let len = blen & 0x7FFF
            let start = 18 + off
            var slice: [UInt8] = []
            if start >= 0 && start + len <= d.count {
                slice = [UInt8](d[(d.startIndex + start)..<(d.startIndex + start + len)])
            }
            dictionary.append((slice, blen & 0x8000 != 0))
        }
    }

    func unpack(_ input: ArraySlice<UInt8>, into out: inout [UInt8], limit: Int, depth: Int = 0) throws {
        guard depth < 32 else { throw DocumentError.corrupted("HUFF recursion too deep.") }
        var data = Array(input)
        var bitsLeft = data.count * 8
        data.append(contentsOf: [UInt8](repeating: 0, count: 8))
        func q(_ p: Int) -> UInt64 {
            var v: UInt64 = 0
            for k in 0..<8 { v = (v << 8) | UInt64(data[p + k]) }
            return v
        }
        var pos = 0
        var x = q(pos)
        var n = 32
        while true {
            if n <= 0 {
                pos += 4
                guard pos + 8 <= data.count else { break }
                x = q(pos)
                n += 32
            }
            let code = (x >> UInt64(n)) & 0xFFFF_FFFF
            let entry = dict1[Int(code >> 24)]
            var codelen = entry.codelen
            var maxc = entry.maxcode
            if !entry.term {
                while codelen < 32 && code < mincode[codelen] { codelen += 1 }
                maxc = maxcode[codelen]
            }
            n -= codelen
            bitsLeft -= codelen
            if bitsLeft < 0 { break }
            guard maxc >= code else { throw DocumentError.corrupted("Invalid HUFF code.") }
            let shifted = (maxc - code) >> UInt64(32 - codelen)
            guard shifted < UInt64(dictionary.count), let item = dictionary[Int(shifted)] else {
                throw DocumentError.corrupted("Invalid HUFF dictionary index.")
            }
            let r = Int(shifted)
            if item.1 {
                out.append(contentsOf: item.0)
            } else {
                dictionary[r] = nil
                var expanded: [UInt8] = []
                try unpack(item.0[...], into: &expanded, limit: limit, depth: depth + 1)
                dictionary[r] = (expanded, true)
                out.append(contentsOf: expanded)
            }
            if out.count > limit { throw DocumentError.corrupted("HUFF output exceeds the declared text length.") }
        }
    }
}

nonisolated struct MOBIIndexEntry {
    var text: [UInt8]
    var tags: [Int: [Int]]

    var textString: String { String(decoding: text, as: UTF8.self) }
}

nonisolated enum MOBIIndex {
    struct Header {
        var length: Int
        var type: Int
        var start: Int
        var count: Int
        var code: Int
        var total: Int
        var nctoc: Int
        var ordt2: [Int]?
    }

    static func header(_ d: [UInt8]) -> Header? {
        guard d.count >= 56, d[0] == 0x49, d[1] == 0x4E, d[2] == 0x44, d[3] == 0x58 else { return nil }
        var h = Header(length: MOBIBytes.u32(d, 4), type: MOBIBytes.u32(d, 12), start: MOBIBytes.u32(d, 20), count: MOBIBytes.u32(d, 24), code: MOBIBytes.u32(d, 28), total: MOBIBytes.u32(d, 36), nctoc: MOBIBytes.u32(d, 52), ordt2: nil)
        if d.count >= 0xA4 + 20 {
            let ocnt = MOBIBytes.u32(d, 0xA4)
            let oentries = MOBIBytes.u32(d, 0xA8)
            let op2 = MOBIBytes.u32(d, 0xB0)
            if (h.code == 0xFDEA || ocnt != 0 || oentries > 0), oentries > 0, oentries < 65536, op2 + 4 + oentries * 2 <= d.count,
               d[op2] == 0x4F, d[op2 + 1] == 0x52, d[op2 + 2] == 0x44, d[op2 + 3] == 0x54 {
                var table: [Int] = []
                table.reserveCapacity(oentries)
                for i in 0..<oentries { table.append(MOBIBytes.u16(d, op2 + 4 + i * 2)) }
                h.ordt2 = table
            }
        }
        return h
    }

    static func tagTable(_ d: [UInt8], at start: Int) -> (controlBytes: Int, tags: [(tag: Int, values: Int, mask: Int, end: Int)]) {
        guard start + 12 <= d.count, d[start] == 0x54, d[start + 1] == 0x41, d[start + 2] == 0x47, d[start + 3] == 0x58 else { return (0, []) }
        let firstEntry = MOBIBytes.u32(d, start + 4)
        let controlBytes = MOBIBytes.u32(d, start + 8)
        var tags: [(Int, Int, Int, Int)] = []
        var i = 12
        while i + 4 <= firstEntry && start + i + 4 <= d.count {
            let p = start + i
            tags.append((Int(d[p]), Int(d[p + 1]), Int(d[p + 2]), Int(d[p + 3])))
            i += 4
        }
        return (controlBytes, tags)
    }

    static func tagMap(controlBytes: Int, tags: [(tag: Int, values: Int, mask: Int, end: Int)], data d: [UInt8], start: Int, end: Int) -> [Int: [Int]] {
        var result: [Int: [Int]] = [:]
        var controlIndex = 0
        var dataStart = start + controlBytes
        var pending: [(tag: Int, count: Int?, bytes: Int?, per: Int)] = []
        for t in tags {
            if t.end == 1 {
                controlIndex += 1
                continue
            }
            guard start + controlIndex < d.count else { break }
            let cbyte = Int(d[start + controlIndex])
            var value = cbyte & t.mask
            if value != 0 {
                if value == t.mask {
                    if t.mask.nonzeroBitCount > 1 {
                        let (consumed, v) = MOBIBytes.varintForward(d, dataStart)
                        dataStart += consumed
                        pending.append((t.tag, nil, v, t.values))
                    } else {
                        pending.append((t.tag, 1, nil, t.values))
                    }
                } else {
                    var mask = t.mask
                    while mask & 1 == 0 && mask != 0 {
                        mask >>= 1
                        value >>= 1
                    }
                    pending.append((t.tag, value, nil, t.values))
                }
            }
        }
        for p in pending {
            var values: [Int] = []
            if let count = p.count {
                for _ in 0..<(count * max(p.per, 1)) {
                    guard dataStart < min(end, d.count) else { break }
                    let (consumed, v) = MOBIBytes.varintForward(d, dataStart)
                    dataStart += consumed
                    values.append(v)
                }
            } else if let bytes = p.bytes {
                var total = 0
                while total < bytes && dataStart < min(end, d.count) {
                    let (consumed, v) = MOBIBytes.varintForward(d, dataStart)
                    dataStart += consumed
                    total += consumed
                    values.append(v)
                }
            }
            result[p.tag] = values
        }
        return result
    }

    static func cncx(_ d: [UInt8]) -> [Int: [UInt8]] {
        var out: [Int: [UInt8]] = [:]
        var offset = 0
        while offset < d.count {
            if d[offset] == 0 { break }
            let start = offset
            let (consumed, length) = MOBIBytes.varintForward(d, offset)
            offset += consumed
            guard length >= 0, offset + length <= d.count else { break }
            out[start] = Array(d[offset..<(offset + length)])
            offset += length
        }
        return out
    }

    static func read(_ db: MOBIPalmDB, index: Int) -> (entries: [MOBIIndexEntry], cncx: [Int: [UInt8]]) {
        let main = db.recordBytes(index)
        guard let header = header(main) else { return ([], [:]) }
        var cncxTable: [Int: [UInt8]] = [:]
        let count = min(header.count, 4096)
        var recOffset = 0
        for j in 0..<min(header.nctoc, 64) {
            let data = db.recordBytes(index + count + 1 + j)
            for (k, v) in cncx(data) { cncxTable[k + recOffset] = v }
            recOffset += 0x10000
        }
        let table = tagTable(main, at: header.length)
        var entries: [MOBIIndexEntry] = []
        for i in (index + 1)..<(index + 1 + count) {
            let d = db.recordBytes(i)
            guard let h = self.header(d) else { continue }
            let idxt = h.start
            let entryCount = min(h.count, 65536)
            guard idxt + 4 + entryCount * 2 <= d.count else { continue }
            var positions: [Int] = []
            positions.reserveCapacity(entryCount + 1)
            for j in 0..<entryCount { positions.append(MOBIBytes.u16(d, idxt + 4 + j * 2)) }
            positions.append(idxt)
            for j in 0..<entryCount {
                let start = positions[j], end = positions[j + 1]
                guard start < d.count, start < end, end <= d.count else { continue }
                let textLength = Int(d[start])
                guard start + 1 + textLength <= end else { continue }
                var text = Array(d[(start + 1)..<(start + 1 + textLength)])
                if let ordt = h.ordt2 ?? header.ordt2 {
                    text = text.map { Int($0) < ordt.count ? UInt8(truncatingIfNeeded: ordt[Int($0)]) : $0 }
                }
                let tags = tagMap(controlBytes: table.controlBytes, tags: table.tags, data: d, start: start + 1 + textLength, end: end)
                entries.append(MOBIIndexEntry(text: text, tags: tags))
            }
        }
        return (entries, cncxTable)
    }
}
