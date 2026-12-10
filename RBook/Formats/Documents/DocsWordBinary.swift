import Foundation

nonisolated struct DocsCFB {
    struct Entry {
        var name: String
        var type: Int
        var start: Int
        var size: Int
    }

    let data: Data
    let sectorSize: Int
    let miniSectorSize: Int
    let miniCutoff: Int
    var fat: [UInt32] = []
    var miniFat: [UInt32] = []
    var entries: [Entry] = []
    var miniStream = Data()

    static let endOfChain: UInt32 = 0xFFFF_FFFE
    static let freeSect: UInt32 = 0xFFFF_FFFF

    init(data: Data) throws {
        guard DocsFile.isCompoundFile(data), data.count >= 512 else { throw DocumentError.corrupted("Not a compound document.") }
        self.data = data
        let shift = Int(readUInt16(data, 0x1E))
        let miniShift = Int(readUInt16(data, 0x20))
        guard shift == 9 || shift == 12, miniShift == 6 else { throw DocumentError.corrupted("Unsupported sector size.") }
        sectorSize = 1 << shift
        miniSectorSize = 1 << miniShift
        miniCutoff = Int(readUInt32(data, 0x38))
        let numFat = Int(readUInt32(data, 0x2C))
        let firstDir = Int(readUInt32(data, 0x30))
        let firstMiniFat = readUInt32(data, 0x3C)
        let numMiniFat = Int(readUInt32(data, 0x40))
        var difatSector = readUInt32(data, 0x44)
        let numDifat = Int(readUInt32(data, 0x48))
        var fatSectors: [Int] = []
        for i in 0..<109 {
            let s = readUInt32(data, 0x4C + i * 4)
            if s == DocsCFB.freeSect || s == DocsCFB.endOfChain { continue }
            fatSectors.append(Int(s))
        }
        var guardCount = 0
        while difatSector != DocsCFB.endOfChain && difatSector != DocsCFB.freeSect && guardCount < max(numDifat, 1) + 1024 {
            guardCount += 1
            let off = (Int(difatSector) + 1) * sectorSize
            guard off + sectorSize <= data.count else { break }
            let per = sectorSize / 4 - 1
            for i in 0..<per {
                let s = readUInt32(data, off + i * 4)
                if s == DocsCFB.freeSect || s == DocsCFB.endOfChain { continue }
                fatSectors.append(Int(s))
            }
            difatSector = readUInt32(data, off + per * 4)
        }
        if numFat > 0 && fatSectors.count > numFat { fatSectors = Array(fatSectors.prefix(numFat)) }
        var fatTable: [UInt32] = []
        fatTable.reserveCapacity(fatSectors.count * sectorSize / 4)
        for s in fatSectors {
            let off = (s + 1) * sectorSize
            guard off + sectorSize <= data.count else { continue }
            for i in 0..<(sectorSize / 4) { fatTable.append(readUInt32(data, off + i * 4)) }
        }
        fat = fatTable
        let dir = chain(start: firstDir, mini: false, size: nil)
        var list: [Entry] = []
        var p = 0
        while p + 128 <= dir.count {
            let nameLen = min(Int(readUInt16(dir, p + 0x40)), 64)
            var units: [UInt16] = []
            var k = 0
            while k + 1 < nameLen - 1 {
                units.append(readUInt16(dir, p + k))
                k += 2
            }
            let name = String(decoding: units, as: UTF16.self)
            let type = Int(dir[dir.startIndex + p + 0x42])
            let start = Int(readUInt32(dir, p + 0x74))
            let size = Int(readUInt32(dir, p + 0x78))
            list.append(Entry(name: name, type: type, start: start, size: size))
            p += 128
        }
        entries = list
        if numMiniFat > 0 && firstMiniFat != DocsCFB.endOfChain {
            let mf = chain(start: Int(firstMiniFat), mini: false, size: nil)
            var table: [UInt32] = []
            var i = 0
            while i + 4 <= mf.count {
                table.append(readUInt32(mf, i))
                i += 4
            }
            miniFat = table
        }
        if let root = entries.first(where: { $0.type == 5 }) {
            miniStream = chain(start: root.start, mini: false, size: root.size)
        }
    }

    func chain(start: Int, mini: Bool, size: Int?) -> Data {
        var out = Data()
        var s = UInt32(truncatingIfNeeded: start)
        var visited = 0
        let table = mini ? miniFat : fat
        let unit = mini ? miniSectorSize : sectorSize
        let limit = table.count + 1
        if let size { out.reserveCapacity(min(size, 512 * 1024 * 1024)) }
        while s != DocsCFB.endOfChain && s != DocsCFB.freeSect && visited < limit {
            visited += 1
            let idx = Int(s)
            if mini {
                let off = idx * unit
                guard off + unit <= miniStream.count else { break }
                out.append(miniStream[(miniStream.startIndex + off)..<(miniStream.startIndex + off + unit)])
            } else {
                let off = (idx + 1) * unit
                guard off + unit <= data.count || off < data.count else { break }
                let end = min(off + unit, data.count)
                out.append(data[(data.startIndex + off)..<(data.startIndex + end)])
            }
            if let size, out.count >= size { break }
            guard idx < table.count else { break }
            s = table[idx]
        }
        if let size, out.count > size { out = out.prefix(size) }
        return out
    }

    func stream(_ name: String) -> Data? {
        guard let e = entries.first(where: { $0.type == 2 && $0.name == name }) else { return nil }
        if e.size < miniCutoff && !miniFat.isEmpty {
            return chain(start: e.start, mini: true, size: e.size)
        }
        return chain(start: e.start, mini: false, size: e.size)
    }
}

nonisolated struct DocsWordPap {
    var istd = 0
    var inTable = false
    var ttp = false
    var outline: Int?
    var ilfo = 0
    var ilvl = 0
    var jc = 0
}

nonisolated struct DocsWordChp {
    var format: DocsRunFormat = []
    var hidden = false
    var caps = false
    var special = false
    var size = 0
}

nonisolated final class DocsWordBinaryReader {
    let wd: Data
    let table: Data
    var pieces: [(cp0: Int, cp1: Int, fc: Int, compressed: Bool)] = []
    var chpx: [(fc0: Int, fc1: Int, chp: DocsWordChp)] = []
    var papx: [(fc0: Int, fc1: Int, pap: DocsWordPap)] = []
    var styles: [Int: (sti: Int, name: String, base: Int?)] = [:]
    var lists: [Int: [Int: (ordered: Bool, start: Int)]] = [:]
    var ccpText = 0
    var ccpFtn = 0
    var footRefs: [Int] = []
    var footTexts: [Int] = []
    var ids = DocsIDAllocator()
    var listCounters: [Int: [Int: Int]] = [:]
    let cp1252: [String]

    init(cfb: DocsCFB) throws {
        guard let wd = cfb.stream("WordDocument") else { throw DocumentError.corrupted("WordDocument stream is missing.") }
        self.wd = wd
        guard readUInt16(wd, 0) == 0xA5EC else { throw DocumentError.corrupted("Invalid Word signature.") }
        let nFib = Int(readUInt16(wd, 2))
        let flags = Int(readUInt16(wd, 0x0A))
        if flags & 0x100 != 0 || flags & 0x8000 != 0 { throw DocumentError.encrypted }
        guard nFib >= 0xC0 else { throw DocumentError.unsupportedFormat("Word 6/95") }
        let tableName = flags & 0x200 != 0 ? "1Table" : "0Table"
        guard let table = cfb.stream(tableName) else { throw DocumentError.corrupted("Table stream is missing.") }
        self.table = table
        var names: [String] = []
        for b in 0..<256 {
            if b >= 0x80 && b <= 0x9F, let s = String(data: Data([UInt8(b)]), encoding: .windowsCP1252) {
                names.append(s)
            } else if let scalar = Unicode.Scalar(UInt32(b)) {
                names.append(String(Character(scalar)))
            } else {
                names.append("")
            }
        }
        cp1252 = names
        let csw = Int(readUInt16(wd, 32))
        let rgLw = 34 + csw * 2 + 2
        let cslw = Int(readUInt16(wd, 34 + csw * 2))
        ccpText = Int(readUInt32(wd, rgLw + 12))
        ccpFtn = Int(readUInt32(wd, rgLw + 16))
        let cbRgFcLcbOffset = rgLw + cslw * 4
        let fcBase = cbRgFcLcbOffset + 2
        let pairCount = Int(readUInt16(wd, cbRgFcLcbOffset))
        func pair(_ i: Int) -> (fc: Int, lcb: Int) {
            guard i < pairCount else { return (0, 0) }
            return (Int(readUInt32(wd, fcBase + i * 8)), Int(readUInt32(wd, fcBase + i * 8 + 4)))
        }
        let clx = pair(33)
        guard clx.lcb > 0, clx.fc + clx.lcb <= table.count else { throw DocumentError.corrupted("Missing piece table.") }
        try parseClx(clx.fc, clx.lcb)
        let stsh = pair(1)
        if stsh.lcb > 0 && stsh.fc + stsh.lcb <= table.count { parseStyles(stsh.fc, stsh.lcb) }
        let bteChpx = pair(12)
        if bteChpx.lcb > 0 { parseChpx(bteChpx.fc, bteChpx.lcb) }
        let btePapx = pair(13)
        if btePapx.lcb > 0 { parsePapx(btePapx.fc, btePapx.lcb) }
        let lst = pair(73), lfo = pair(74)
        if lst.lcb > 0 && lfo.lcb > 0 { parseLists(lst, lfo) }
        let fndRef = pair(2), fndTxt = pair(3)
        if fndRef.lcb >= 4 && fndTxt.lcb >= 8 && ccpFtn > 0 && fndRef.fc + fndRef.lcb <= table.count && fndTxt.fc + fndTxt.lcb <= table.count {
            let n = (fndRef.lcb - 4) / 6
            for i in 0..<n { footRefs.append(Int(readUInt32(table, fndRef.fc + i * 4))) }
            let m = fndTxt.lcb / 4
            for i in 0..<m { footTexts.append(Int(readUInt32(table, fndTxt.fc + i * 4))) }
        }
    }

    func parseClx(_ fc: Int, _ lcb: Int) throws {
        var p = fc
        let end = fc + lcb
        while p < end {
            let type = table[table.startIndex + p]
            if type == 0x01 {
                let cb = Int(readUInt16(table, p + 1))
                p += 3 + cb
            } else if type == 0x02 {
                let size = Int(readUInt32(table, p + 1))
                let start = p + 5
                guard size >= 4, start + size <= table.count else { throw DocumentError.corrupted("Invalid piece table.") }
                let n = (size - 4) / 12
                for i in 0..<n {
                    let cp0 = Int(readUInt32(table, start + i * 4))
                    let cp1 = Int(readUInt32(table, start + (i + 1) * 4))
                    let pcd = start + (n + 1) * 4 + i * 8
                    let raw = readUInt32(table, pcd + 2)
                    let compressed = raw & 0x4000_0000 != 0
                    var off = Int(raw & 0x3FFF_FFFF)
                    if compressed { off /= 2 }
                    if cp1 > cp0 { pieces.append((cp0, cp1, off, compressed)) }
                }
                return
            } else {
                throw DocumentError.corrupted("Invalid CLX.")
            }
        }
        throw DocumentError.corrupted("Piece table not found.")
    }

    func parseStyles(_ fc: Int, _ lcb: Int) {
        let cbStshi = Int(readUInt16(table, fc))
        let cstd = Int(readUInt16(table, fc + 2))
        let cbBase = Int(readUInt16(table, fc + 4))
        var p = fc + 2 + cbStshi
        let end = fc + lcb
        for istd in 0..<min(cstd, 4096) {
            guard p + 2 <= end else { break }
            let cb = Int(readUInt16(table, p))
            let s = p + 2
            if cb > 0 && s + cb <= end {
                let sti = Int(readUInt16(table, s)) & 0x0FFF
                let base = (Int(readUInt16(table, s + 2)) >> 4) & 0x0FFF
                var name = ""
                let nameOff = s + cbBase
                if nameOff + 2 <= s + cb {
                    let cch = min(Int(readUInt16(table, nameOff)), 256)
                    var units: [UInt16] = []
                    for k in 0..<cch where nameOff + 2 + k * 2 + 2 <= s + cb {
                        units.append(readUInt16(table, nameOff + 2 + k * 2))
                    }
                    name = String(decoding: units, as: UTF16.self)
                }
                styles[istd] = (sti, name, base == 0x0FFF ? nil : base)
            }
            p = s + cb
        }
    }

    static func sprms(_ d: Data, from: Int, to: Int, _ body: (Int, Int, Int) -> Void) {
        var i = from
        while i + 2 <= to {
            let sprm = Int(readUInt16(d, i))
            var start = i + 2
            var size: Int
            switch sprm >> 13 {
            case 0, 1: size = 1
            case 2, 4, 5: size = 2
            case 3: size = 4
            case 7: size = 3
            default:
                if sprm == 0xD608 || sprm == 0xD606 {
                    size = Int(readUInt16(d, i + 2)) + 1
                } else {
                    guard i + 2 < to else { return }
                    size = Int(d[d.startIndex + i + 2])
                    start = i + 3
                    if sprm == 0xC615 && size == 255 { return }
                }
            }
            if start + size > to { return }
            body(sprm, start, size)
            i = start + size
        }
    }

    func operand(_ d: Data, _ start: Int, _ size: Int) -> Int {
        switch size {
        case 1: return start < d.count ? Int(d[d.startIndex + start]) : 0
        case 2: return Int(readUInt16(d, start))
        case 4: return Int(readUInt32(d, start))
        default: return 0
        }
    }

    func parseChpx(_ fc: Int, _ lcb: Int) {
        let n = (lcb - 4) / 8
        guard n > 0, fc + lcb <= table.count else { return }
        for i in 0..<n {
            let pn = Int(readUInt32(table, fc + (n + 1) * 4 + i * 4)) & 0x3FFFFF
            let base = pn * 512
            guard base + 512 <= wd.count else { continue }
            let crun = Int(wd[wd.startIndex + base + 511])
            guard (crun + 1) * 4 + crun <= 511 else { continue }
            for r in 0..<crun {
                let f0 = Int(readUInt32(wd, base + r * 4))
                let f1 = Int(readUInt32(wd, base + (r + 1) * 4))
                let bOff = Int(wd[wd.startIndex + base + (crun + 1) * 4 + r]) * 2
                var chp = DocsWordChp()
                if bOff > 0 && base + bOff < base + 511 {
                    let cb = Int(wd[wd.startIndex + base + bOff])
                    let s = base + bOff + 1
                    let e = min(s + cb, base + 511)
                    DocsWordBinaryReader.sprms(wd, from: s, to: e) { sprm, start, size in
                        let v = operand(wd, start, size)
                        let on = v == 1 || v == 0x81
                        switch sprm {
                        case 0x0835: if on { chp.format.insert(.bold) } else { chp.format.remove(.bold) }
                        case 0x0836: if on { chp.format.insert(.italic) } else { chp.format.remove(.italic) }
                        case 0x0837, 0x2A53: if on { chp.format.insert(.strike) }
                        case 0x2A3E: if v != 0 { chp.format.insert(.underline) }
                        case 0x2A48:
                            if v == 1 { chp.format.insert(.superscript) } else if v == 2 { chp.format.insert(.subscript_) }
                        case 0x083A: if on { chp.format.insert(.smallCaps) }
                        case 0x083B: chp.caps = on
                        case 0x083C: chp.hidden = on
                        case 0x0855: chp.special = on
                        case 0x4A43: chp.size = v
                        default: break
                        }
                    }
                }
                if f1 > f0 { chpx.append((f0, f1, chp)) }
            }
        }
        chpx.sort { $0.fc0 < $1.fc0 }
    }

    func parsePapx(_ fc: Int, _ lcb: Int) {
        let n = (lcb - 4) / 8
        guard n > 0, fc + lcb <= table.count else { return }
        for i in 0..<n {
            let pn = Int(readUInt32(table, fc + (n + 1) * 4 + i * 4)) & 0x3FFFFF
            let base = pn * 512
            guard base + 512 <= wd.count else { continue }
            let crun = Int(wd[wd.startIndex + base + 511])
            for r in 0..<crun {
                let f0 = Int(readUInt32(wd, base + r * 4))
                let f1 = Int(readUInt32(wd, base + (r + 1) * 4))
                let bxOff = base + (crun + 1) * 4 + r * 13
                guard bxOff < base + 511 else { continue }
                let off = Int(wd[wd.startIndex + bxOff]) * 2
                var pap = DocsWordPap()
                if off > 0 && base + off + 1 < base + 511 {
                    var cb = Int(wd[wd.startIndex + base + off])
                    var s = base + off + 1
                    if cb == 0 {
                        cb = Int(wd[wd.startIndex + base + off + 1]) * 2
                        s = base + off + 2
                    } else {
                        cb = cb * 2 - 1
                    }
                    let e = min(s + cb, base + 511)
                    if s + 2 <= e {
                        pap.istd = Int(readUInt16(wd, s))
                        DocsWordBinaryReader.sprms(wd, from: s + 2, to: e) { sprm, start, size in
                            let v = operand(wd, start, size)
                            switch sprm {
                            case 0x2416: pap.inTable = v != 0
                            case 0x2417: pap.ttp = v != 0
                            case 0x244B: if v != 0 { pap.inTable = true }
                            case 0x244C: if v != 0 { pap.ttp = true }
                            case 0x6649: if v > 0 { pap.inTable = true }
                            case 0x2640: pap.outline = v < 9 ? v : nil
                            case 0x460B: pap.ilfo = v
                            case 0x260A: pap.ilvl = v
                            case 0x2403, 0x2461: pap.jc = v
                            default: break
                            }
                        }
                    }
                }
                if f1 > f0 { papx.append((f0, f1, pap)) }
            }
        }
        papx.sort { $0.fc0 < $1.fc0 }
    }

    func parseLists(_ lst: (fc: Int, lcb: Int), _ lfo: (fc: Int, lcb: Int)) {
        guard lst.fc + lst.lcb <= table.count, lfo.fc + lfo.lcb <= table.count else { return }
        let count = Int(readUInt16(table, lst.fc))
        var lsids: [(lsid: Int, simple: Bool)] = []
        for i in 0..<min(count, 2048) {
            let p = lst.fc + 2 + i * 28
            guard p + 28 <= lst.fc + lst.lcb else { break }
            let lsid = Int(readUInt32(table, p))
            let simple = table[table.startIndex + p + 26] & 0x01 != 0
            lsids.append((lsid, simple))
        }
        var p = lst.fc + 2 + lsids.count * 28
        var byLsid: [Int: [Int: (Bool, Int)]] = [:]
        for l in lsids {
            var levels: [Int: (Bool, Int)] = [:]
            for lvl in 0..<(l.simple ? 1 : 9) {
                guard p + 28 <= table.count else { break }
                let start = Int(Int32(bitPattern: readUInt32(table, p)))
                let nfc = Int(table[table.startIndex + p + 4])
                let cbChpx = Int(table[table.startIndex + p + 24])
                let cbPapx = Int(table[table.startIndex + p + 25])
                levels[lvl] = (!(nfc == 23 || nfc == 255), start)
                p += 28 + cbPapx + cbChpx
                let cch = Int(readUInt16(table, p))
                p += 2 + cch * 2
            }
            byLsid[l.lsid] = levels
        }
        let lfoCount = Int(readUInt32(table, lfo.fc))
        for i in 0..<min(lfoCount, 4096) {
            let q = lfo.fc + 4 + i * 16
            guard q + 16 <= lfo.fc + lfo.lcb else { break }
            let lsid = Int(readUInt32(table, q))
            if let levels = byLsid[lsid] {
                var m: [Int: (ordered: Bool, start: Int)] = [:]
                for (k, v) in levels { m[k] = (v.0, v.1) }
                lists[i + 1] = m
            }
        }
    }

    func chp(at fc: Int, hint: inout Int) -> DocsWordChp {
        if hint < chpx.count, chpx[hint].fc0 <= fc, fc < chpx[hint].fc1 { return chpx[hint].chp }
        var lo = 0, hi = chpx.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if chpx[mid].fc0 <= fc { lo = mid + 1 } else { hi = mid }
        }
        let i = lo - 1
        if i >= 0, fc < chpx[i].fc1 {
            hint = i
            return chpx[i].chp
        }
        return DocsWordChp()
    }

    func pap(at fc: Int) -> DocsWordPap {
        var lo = 0, hi = papx.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if papx[mid].fc0 <= fc { lo = mid + 1 } else { hi = mid }
        }
        let i = lo - 1
        if i >= 0, fc < papx[i].fc1 { return papx[i].pap }
        return DocsWordPap()
    }

    func characters(from cpStart: Int, to cpEnd: Int, _ body: (UInt32, Int, Int) -> Void) {
        var budget = wd.count + 4096
        for piece in pieces {
            let s = max(piece.cp0, cpStart)
            let e = min(piece.cp1, cpEnd)
            guard s < e else { continue }
            for cp in s..<e {
                budget -= 1
                if budget < 0 { return }
                let k = cp - piece.cp0
                if piece.compressed {
                    let fc = piece.fc + k
                    guard fc < wd.count else { return }
                    body(UInt32(wd[wd.startIndex + fc]) | 0x8000_0000, fc, cp)
                } else {
                    let fc = piece.fc + k * 2
                    guard fc + 2 <= wd.count else { return }
                    body(UInt32(readUInt16(wd, fc)), fc, cp)
                }
            }
        }
    }

    enum Kind: Equatable {
        case normal
        case heading(Int)
        case title
        case subtitle
        case quote
    }

    func kind(istd: Int, outline: Int?) -> Kind {
        var current: Int? = istd
        var depth = 0
        while let c = current, let s = styles[c], depth < 12 {
            if s.sti >= 1 && s.sti <= 9 { return .heading(min(s.sti, 6)) }
            if s.sti == 62 { return .title }
            if s.sti == 74 { return .subtitle }
            let name = s.name.lowercased()
            for prefix in DocsDOCXConverter.headingNames where name.hasPrefix(prefix) {
                if let n = Int(name.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)), n >= 1, n <= 9 { return .heading(min(n, 6)) }
            }
            if DocsDOCXConverter.titleNames.contains(name) { return .title }
            if DocsDOCXConverter.subtitleNames.contains(name) { return .subtitle }
            if DocsDOCXConverter.quoteNames.contains(name) { return .quote }
            current = s.base
            depth += 1
        }
        if let o = outline { return .heading(min(o + 1, 6)) }
        return .normal
    }

    struct Field {
        var code = ""
        var inResult = false
        var link: String?
    }

    struct Para {
        var html: String
        var text: String
        var visible: Bool
        var pap: DocsWordPap
        var breakBefore: Bool
        var size: Int
        var sizedChars: Int
        var chars: Int
    }

    func paragraphs(from cpStart: Int, to cpEnd: Int, noteRefs: [Int: Int]) -> [(Para, Bool)] {
        var out: [(Para, Bool)] = []
        var writer = DocsInlineWriter()
        var fields: [Field] = []
        var hint = 0
        var pendingBreak = false
        var nextBreak = false
        var sizeWeights: [Int: Int] = [:]
        func finish(fc: Int, cellEnd: Bool) {
            let html = writer.finish()
            let chars = sizeWeights.values.reduce(0, +)
            let sized = chars - (sizeWeights[0] ?? 0)
            let dominant = sizeWeights.max { $0.value < $1.value }?.key ?? 0
            let p = Para(html: html, text: writer.plainText, visible: writer.hasVisibleContent, pap: pap(at: fc), breakBefore: pendingBreak, size: dominant, sizedChars: sized, chars: chars)
            out.append((p, cellEnd))
            pendingBreak = nextBreak
            nextBreak = false
            sizeWeights = [:]
            writer = DocsInlineWriter()
        }
        characters(from: cpStart, to: cpEnd) { raw, fc, cp in
            let compressed = raw & 0x8000_0000 != 0
            let code = raw & 0xFFFF
            switch code {
            case 0x0D:
                finish(fc: fc, cellEnd: false)
                return
            case 0x07:
                finish(fc: fc, cellEnd: true)
                return
            case 0x0C:
                if writer.hasVisibleContent { nextBreak = true; finish(fc: fc, cellEnd: false) } else { pendingBreak = true }
                return
            case 0x0E:
                finish(fc: fc, cellEnd: false)
                return
            case 0x13:
                fields.append(Field())
                return
            case 0x14:
                if !fields.isEmpty {
                    fields[fields.count - 1].inResult = true
                    let instr = fields[fields.count - 1].code
                    if let target = DocsDOCXConverter.hyperlinkTarget(fromInstruction: instr) { fields[fields.count - 1].link = target }
                }
                return
            case 0x15:
                if !fields.isEmpty { fields.removeLast() }
                return
            default:
                break
            }
            if fields.contains(where: { !$0.inResult }) {
                if let i = fields.indices.last, !fields[i].inResult, code >= 0x20 {
                    let s = compressed ? cp1252[Int(code & 0xFF)] : String(decoding: [UInt16(code)], as: UTF16.self)
                    fields[i].code += s
                }
                return
            }
            let c = chp(at: fc, hint: &hint)
            if c.hidden { return }
            var link: String?
            for f in fields.reversed() where f.link != nil {
                link = f.link
                break
            }
            var format = c.format
            if link != nil { format.remove(.underline) }
            switch code {
            case 0x0B:
                writer.appendRaw("<br/>", format: format, link: link, visible: false)
            case 0x09:
                writer.appendText(" ", format: format, link: link)
            case 0x1E:
                writer.appendText("\u{2011}", format: format, link: link)
            case 0x1F:
                writer.appendText("\u{00AD}", format: format, link: link)
            case 0x02:
                if let n = noteRefs[cp] {
                    let refID = ids.unique("fnref-\(n)")
                    writer.appendRaw(DocsNotes.reference(isFootnote: true, number: n, refID: refID), format: [], link: nil)
                }
            case 0x00...0x08, 0x0A, 0x0F...0x1D:
                break
            default:
                var s: String
                if compressed {
                    s = cp1252[Int(code & 0xFF)]
                } else if code >= 0xD800 && code <= 0xDFFF {
                    return
                } else {
                    s = String(decoding: [UInt16(code)], as: UTF16.self)
                }
                if c.special && (code == 0x01 || code == 0x08) { return }
                if code == 0xFFFC || code == 0xFFFD { return }
                if code > 0x20 && code != 0xA0 { sizeWeights[c.size, default: 0] += 1 }
                if c.caps { s = s.uppercased() }
                writer.appendText(s, format: format, link: link)
            }
        }
        if writer.hasVisibleContent {
            let html = writer.finish()
            let chars = sizeWeights.values.reduce(0, +)
            out.append((Para(html: html, text: writer.plainText, visible: true, pap: DocsWordPap(), breakBefore: pendingBreak, size: sizeWeights.max { $0.value < $1.value }?.key ?? 0, sizedChars: chars - (sizeWeights[0] ?? 0), chars: chars), false))
        }
        return out
    }

    func convert() -> (blocks: [DocsBlock], notes: DocsChapterSource?) {
        var noteRefs: [Int: Int] = [:]
        if !footRefs.isEmpty {
            for (i, cp) in footRefs.enumerated() { noteRefs[cp] = i + 1 }
        }
        let paras = paragraphs(from: 0, to: ccpText, noteRefs: noteRefs)
        var sizeLevels: [Double: Int] = [:]
        let styled = paras.contains { p in
            switch kind(istd: p.0.pap.istd, outline: p.0.pap.outline) {
            case .heading, .title: return true
            default: return false
            }
        }
        if !styled {
            let total = paras.reduce(0) { $0 + $1.0.chars }
            let sized = paras.reduce(0) { $0 + $1.0.sizedChars }
            if total > 0 && sized * 10 >= total * 7 {
                let samples = paras.filter { !$0.0.pap.inTable }.map { DocsSizeSample(size: Double($0.0.size), chars: $0.0.chars, candidate: $0.0.pap.ilfo == 0 && $0.0.size > 0) }
                sizeLevels = DocsSizeHeadings.levels(samples)
            }
        }
        var blocks: [DocsBlock] = []
        var list = DocsListStack()
        var tableRows: [[String]] = []
        var currentRow: [String] = []
        var currentCell: [String] = []
        var breakPending = false
        func append(_ b: DocsBlock) {
            var block = b
            if breakPending {
                block.breakBefore = true
                breakPending = false
            }
            blocks.append(block)
        }
        func flushList() {
            if let html = list.flush() { append(DocsBlock(html: html)) }
        }
        func flushTable() {
            if !currentCell.isEmpty {
                currentRow.append(currentCell.joined())
                currentCell = []
            }
            if !currentRow.isEmpty {
                tableRows.append(currentRow)
                currentRow = []
            }
            guard !tableRows.isEmpty else { return }
            var html = "<table class=\"rb-table\"><tbody>"
            for row in tableRows {
                html += "<tr>" + row.map { "<td>\($0)</td>" }.joined() + "</tr>"
            }
            html += "</tbody></table>"
            tableRows = []
            append(DocsBlock(html: html))
        }
        for (p, cellEnd) in paras {
            if p.breakBefore { breakPending = true }
            if p.pap.inTable {
                flushList()
                if cellEnd && p.pap.ttp {
                    if !currentCell.isEmpty {
                        currentRow.append(currentCell.joined())
                        currentCell = []
                    }
                    if !currentRow.isEmpty { tableRows.append(currentRow) }
                    currentRow = []
                    continue
                }
                if p.visible { currentCell.append("<p>\(p.html)</p>") }
                if cellEnd {
                    currentRow.append(currentCell.joined())
                    currentCell = []
                }
                continue
            }
            flushTable()
            var k = kind(istd: p.pap.istd, outline: p.pap.outline)
            if k == .normal, p.pap.ilfo == 0, p.chars <= 200, let level = sizeLevels[Double(p.size)] { k = .heading(level) }
            if p.pap.ilfo > 0, k == .normal, p.visible {
                let level = max(0, min(p.pap.ilvl, 8))
                let info = lists[p.pap.ilfo]?[level] ?? (ordered: false, start: 1)
                var counters = (listCounters[p.pap.ilfo] ?? [:]).filter { $0.key <= level }
                var start = info.start
                if info.ordered {
                    start = (counters[level] ?? (info.start - 1)) + 1
                    counters[level] = start
                }
                listCounters[p.pap.ilfo] = counters
                list.addItem(depth: level + 1, ordered: info.ordered, start: start, content: p.html)
                continue
            }
            flushList()
            guard p.visible else { continue }
            let align = p.pap.jc == 1 ? " class=\"rb-center\"" : (p.pap.jc == 2 ? " class=\"rb-right\"" : "")
            switch k {
            case .heading(let level):
                let id = ids.unique("h-\(blocks.count + 1)")
                let title = DocsHTML.plainTitle(p.text)
                append(DocsBlock(html: "<h\(level) id=\"\(id)\"\(align)>\(DocsHTML.stripBold(p.html))</h\(level)>", heading: DocsHeading(level: level, title: title.isEmpty ? "\u{2014}" : title, id: id)))
            case .title:
                let id = ids.unique("title")
                let title = DocsHTML.plainTitle(p.text)
                append(DocsBlock(html: "<h1 id=\"\(id)\" class=\"rb-title\">\(DocsHTML.stripBold(p.html))</h1>", heading: DocsHeading(level: 1, title: title.isEmpty ? "\u{2014}" : title, id: id)))
            case .subtitle:
                append(DocsBlock(html: "<p class=\"rb-subtitle\">\(p.html)</p>"))
            case .quote:
                append(DocsBlock(html: "<blockquote><p>\(p.html)</p></blockquote>"))
            case .normal:
                append(DocsBlock(html: "<p\(align)>\(p.html)</p>"))
            }
        }
        flushList()
        flushTable()
        var entries: [DocsNoteEntry] = []
        if !footRefs.isEmpty && footTexts.count >= 2 {
            for i in 0..<min(footRefs.count, footTexts.count - 1) {
                let s = ccpText + footTexts[i], e = ccpText + footTexts[i + 1]
                guard s < e else { continue }
                let notes = paragraphs(from: s, to: e, noteRefs: [:])
                let html = notes.filter { $0.0.visible }.map { "<p>\($0.0.html)</p>" }.joined()
                entries.append(DocsNoteEntry(isFootnote: true, number: i + 1, html: html))
            }
        }
        return (blocks, DocsNotes.chapter(entries: entries, ids: &ids))
    }
}

nonisolated enum DocsWordBinary {
    static func document(url: URL) throws -> ReflowableDocument {
        let data = try DocsFile.read(url)
        let cfb = try DocsCFB(data: data)
        let reader = try DocsWordBinaryReader(cfb: cfb)
        let result = reader.convert()
        guard result.blocks.contains(where: { !$0.html.isEmpty }) else { throw DocumentError.corrupted("No text.") }
        var meta = BookMetadata()
        meta.language = DocsLanguage.detect(blocks: result.blocks)
        let h1Count = result.blocks.filter { $0.heading?.level == 1 }.count
        let hasSplitHeadings = h1Count > 0
        let policy = DocsChapterPolicy(splitThreshold: 100_000, splitLevel: h1Count > 1 ? 1 : 2, minChapterBytes: 2_000, maxChapterBytes: 150_000, splitAtPageBreaks: !hasSplitHeadings)
        var sources = DocsBookAssembler.group(blocks: result.blocks, policy: policy)
        if let notes = result.notes { sources.append(notes) }
        let built = DocsBookAssembler.build(chapters: sources, hrefPrefix: "doc/chapter-", bookTitle: nil, language: meta.language)
        return ReflowableDocument(metadata: meta, chapters: built.chapters, toc: built.toc, resources: DocsCompositeProvider(files: built.files), extraCSS: DocsHTML.baseCSS, isRightToLeft: DocsLanguage.isRightToLeft(meta.language), language: meta.language)
    }
}
