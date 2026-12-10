import Foundation

nonisolated struct DjVuRaster: Sendable {
    let width: Int
    let height: Int
    let isGray: Bool
    let pixels: [UInt8]

    var byteCost: Int { pixels.count + 64 }
}

nonisolated struct DjVuIW44Map: Sendable {
    let width: Int
    let height: Int
    let blockWidth: Int
    let blockHeight: Int
    let blockCount: Int
    var bucketOffsets: [Int32]
    var pool: [Int16]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        blockWidth = (width + 31) / 32
        blockHeight = (height + 31) / 32
        blockCount = blockWidth * blockHeight
        bucketOffsets = [Int32](repeating: -1, count: blockCount * 64)
        pool = []
        pool.reserveCapacity(min(blockCount * 256, 1 << 22))
    }

    var byteCost: Int { pool.count * 2 + bucketOffsets.count * 4 }

    mutating func allocate(_ index: Int) -> Int {
        let offset = pool.count
        pool.append(contentsOf: repeatElement(0, count: 16))
        bucketOffsets[index] = Int32(offset)
        return offset
    }

    static let zigzag: [Int] = (0..<1024).map { n in
        let col = ((n & 1) << 4) | ((n & 4) << 1) | ((n & 16) >> 2) | ((n & 64) >> 5) | ((n & 256) >> 8)
        let row = ((n & 2) << 3) | ((n & 8) >> 0) | ((n & 32) >> 3) | ((n & 128) >> 6) | ((n & 512) >> 9)
        return row * 32 + col
    }

    static func powerOfTwoSubsample(_ value: Int) -> Int {
        var s = 1
        while s < 16 && s * 2 <= value { s *= 2 }
        return s
    }

    func reconstruct(subsample: Int) -> (width: Int, height: Int, values: [Int8]) {
        let s = DjVuIW44Map.powerOfTwoSubsample(subsample)
        let cw = (width - 1) / s + 1
        let ch = (height - 1) / s + 1
        let rowsize = blockWidth * 32 / s
        let rows = blockHeight * 32 / s
        let coefficientCount = 1024 / (s * s)
        let box = 32 / s
        var data = [Int16](repeating: 0, count: rowsize * rows)
        let zig = DjVuIW44Map.zigzag
        data.withUnsafeMutableBufferPointer { dp in
            pool.withUnsafeBufferPointer { pp in
                bucketOffsets.withUnsafeBufferPointer { op in
                    zig.withUnsafeBufferPointer { zp in
                        let d = dp.baseAddress!
                        for bi in 0..<blockHeight {
                            for bj in 0..<blockWidth {
                                let block = bi * blockWidth + bj
                                let origin = d + bi * box * rowsize + bj * box
                                var n = 0
                                while n < coefficientCount {
                                    let offset = Int(op[block * 64 + (n >> 4)])
                                    if offset >= 0 {
                                        for k in 0..<min(16, coefficientCount - n) {
                                            let value = pp[offset + k]
                                            if value != 0 {
                                                let loc = zp[n + k]
                                                let r = (loc >> 5) / s
                                                let c = (loc & 31) / s
                                                origin[r * rowsize + c] = value
                                            }
                                        }
                                    }
                                    n += 16
                                }
                            }
                        }
                    }
                }
            }
        }
        var values = [Int8](repeating: 0, count: cw * ch)
        data.withUnsafeMutableBufferPointer { dp in
            let d = dp.baseAddress!
            DjVuIW44Transform.backward(d, width: cw, height: ch, rowsize: rowsize, topScale: 16 / s)
            values.withUnsafeMutableBufferPointer { vp in
                for r in 0..<ch {
                    let src = d + r * rowsize
                    let dst = vp.baseAddress! + (ch - 1 - r) * cw
                    for c in 0..<cw {
                        var x = (Int(src[c]) + 32) >> 6
                        if x < -128 { x = -128 } else if x > 127 { x = 127 }
                        dst[c] = Int8(x)
                    }
                }
            }
        }
        return (cw, ch, values)
    }
}

nonisolated enum DjVuIW44Transform {
    static func backward(_ p: UnsafeMutablePointer<Int16>, width: Int, height: Int, rowsize: Int, topScale: Int) {
        var scale = topScale
        while scale >= 1 {
            vertical(p, width: width, height: height, rowsize: rowsize, scale: scale)
            horizontal(p, width: width, height: height, rowsize: rowsize, scale: scale)
            scale >>= 1
        }
    }

    private static func vertical(_ p: UnsafeMutablePointer<Int16>, width w: Int, height h: Int, rowsize: Int, scale: Int) {
        let n = (h - 1) / scale + 1
        guard n >= 2 else { return }
        let s = scale * rowsize
        let s3 = 3 * s
        var y = 0
        while y < n {
            let q = p + y * s
            let m1 = y >= 1, p1 = y + 1 < n, m3 = y >= 3, p3 = y + 3 < n
            var x = 0
            if m1 && p1 && m3 && p3 {
                while x < w {
                    let a = Int(q[x - s]) + Int(q[x + s])
                    let b = Int(q[x - s3]) + Int(q[x + s3])
                    q[x] = Int16(truncatingIfNeeded: Int(q[x]) - (((a << 3) + a - b + 16) >> 5))
                    x += scale
                }
            } else {
                while x < w {
                    let a = (m1 ? Int(q[x - s]) : 0) + (p1 ? Int(q[x + s]) : 0)
                    let b = (m3 ? Int(q[x - s3]) : 0) + (p3 ? Int(q[x + s3]) : 0)
                    q[x] = Int16(truncatingIfNeeded: Int(q[x]) - (((a << 3) + a - b + 16) >> 5))
                    x += scale
                }
            }
            y += 2
        }
        y = 1
        while y < n {
            let q = p + y * s
            var x = 0
            if y >= 3 && y + 3 < n {
                while x < w {
                    let a = Int(q[x - s]) + Int(q[x + s])
                    let b = Int(q[x - s3]) + Int(q[x + s3])
                    q[x] = Int16(truncatingIfNeeded: Int(q[x]) + (((a << 3) + a - b + 8) >> 4))
                    x += scale
                }
            } else {
                let next = y + 1 < n ? s : -s
                while x < w {
                    let a = Int(q[x - s]) + Int(q[x + next])
                    q[x] = Int16(truncatingIfNeeded: Int(q[x]) + ((a + 1) >> 1))
                    x += scale
                }
            }
            y += 2
        }
    }

    private static func horizontal(_ p: UnsafeMutablePointer<Int16>, width w: Int, height h: Int, rowsize: Int, scale: Int) {
        let m = (w - 1) / scale + 1
        guard m >= 2 else { return }
        let s = scale
        let s3 = 3 * s
        var y = 0
        while y < h {
            let row = p + y * rowsize
            var k = 0
            while k < m {
                let x = k * s
                let a: Int
                let b: Int
                if k >= 3 && k + 3 < m {
                    a = Int(row[x - s]) + Int(row[x + s])
                    b = Int(row[x - s3]) + Int(row[x + s3])
                } else {
                    a = (k >= 1 ? Int(row[x - s]) : 0) + (k + 1 < m ? Int(row[x + s]) : 0)
                    b = (k >= 3 ? Int(row[x - s3]) : 0) + (k + 3 < m ? Int(row[x + s3]) : 0)
                }
                row[x] = Int16(truncatingIfNeeded: Int(row[x]) - (((a << 3) + a - b + 16) >> 5))
                k += 2
            }
            k = 1
            while k < m {
                let x = k * s
                if k >= 3 && k + 3 < m {
                    let a = Int(row[x - s]) + Int(row[x + s])
                    let b = Int(row[x - s3]) + Int(row[x + s3])
                    row[x] = Int16(truncatingIfNeeded: Int(row[x]) + (((a << 3) + a - b + 8) >> 4))
                } else {
                    let a = Int(row[x - s]) + (k + 1 < m ? Int(row[x + s]) : Int(row[x - s]))
                    row[x] = Int16(truncatingIfNeeded: Int(row[x]) + ((a + 1) >> 1))
                }
                k += 2
            }
            y += scale
        }
    }
}

nonisolated struct DjVuIW44Codec: Sendable {
    private static let bandBuckets: [(start: Int, count: Int)] = [
        (0, 1), (1, 1), (2, 1), (3, 1), (4, 4), (8, 4), (12, 4), (16, 16), (32, 16), (48, 16)
    ]
    private static let zero: UInt8 = 1
    private static let active: UInt8 = 2
    private static let new: UInt8 = 4
    private static let unknown: UInt8 = 8

    private var quantLo: [Int]
    private var quantHi: [Int]
    private var ctxStart = [UInt8](repeating: 0, count: 32)
    private var ctxBucket = [UInt8](repeating: 0, count: 80)
    private var ctxMant: UInt8 = 0
    private var ctxRoot: UInt8 = 0
    private var curband = 0
    private var curbit = 1
    private var coeffState = [UInt8](repeating: 0, count: 256)
    private var bucketState = [UInt8](repeating: 0, count: 16)

    init() {
        let q = [0x004000, 0x008000, 0x008000, 0x010000, 0x010000, 0x010000, 0x020000,
                 0x020000, 0x020000, 0x040000, 0x040000, 0x040000, 0x080000, 0x040000, 0x040000, 0x080000]
        var lo = [Int](repeating: 0, count: 16)
        lo[0] = q[0]; lo[1] = q[1]; lo[2] = q[2]; lo[3] = q[3]
        for i in 4..<8 { lo[i] = q[4] }
        for i in 8..<12 { lo[i] = q[5] }
        for i in 12..<16 { lo[i] = q[6] }
        var hi = [Int](repeating: 0, count: 10)
        for j in 1..<10 { hi[j] = q[6 + j] }
        quantLo = lo
        quantHi = hi
    }

    var isFinished: Bool { curbit < 0 }

    mutating func codeSlice(_ zp: inout DjVuZPDecoder, map: inout DjVuIW44Map) -> Bool {
        if curbit < 0 { return false }
        if !isNullSlice() {
            let band = curband
            let first = Self.bandBuckets[band].start
            let count = Self.bandBuckets[band].count
            for block in 0..<map.blockCount {
                decodeBuckets(&zp, band: band, block: block, first: first, count: count, map: &map)
                if zp.isExhausted { break }
            }
        }
        return finishSlice()
    }

    private mutating func isNullSlice() -> Bool {
        if curband == 0 {
            var isNull = true
            for i in 0..<16 {
                let threshold = quantLo[i]
                coeffState[i] = Self.zero
                if threshold > 0 && threshold < 0x8000 {
                    coeffState[i] = Self.unknown
                    isNull = false
                }
            }
            return isNull
        }
        let threshold = quantHi[curband]
        return !(threshold > 0 && threshold < 0x8000)
    }

    private mutating func finishSlice() -> Bool {
        quantHi[curband] >>= 1
        if curband == 0 {
            for i in 0..<16 { quantLo[i] >>= 1 }
        }
        curband += 1
        if curband >= Self.bandBuckets.count {
            curband = 0
            curbit += 1
            if quantHi[Self.bandBuckets.count - 1] == 0 {
                curbit = -1
                return false
            }
        }
        return true
    }

    private mutating func decodeBuckets(_ zp: inout DjVuZPDecoder, band: Int, block: Int, first: Int, count: Int, map: inout DjVuIW44Map) {
        let base = block * 64
        var bbstate: UInt8 = 0
        if first != 0 {
            for buckno in 0..<count {
                var bstate: UInt8 = 0
                let offset = Int(map.bucketOffsets[base + first + buckno])
                if offset < 0 {
                    bstate = Self.unknown
                } else {
                    for i in 0..<16 {
                        let cstate = map.pool[offset + i] != 0 ? Self.active : Self.unknown
                        coeffState[buckno * 16 + i] = cstate
                        bstate |= cstate
                    }
                }
                bucketState[buckno] = bstate
                bbstate |= bstate
            }
        } else {
            let offset = Int(map.bucketOffsets[base])
            if offset < 0 {
                bbstate = Self.unknown
            } else {
                for i in 0..<16 {
                    var cstate = coeffState[i]
                    if cstate != Self.zero {
                        cstate = map.pool[offset + i] != 0 ? Self.active : Self.unknown
                    }
                    coeffState[i] = cstate
                    bbstate |= cstate
                }
            }
            bucketState[0] = bbstate
        }

        if count < 16 || bbstate & Self.active != 0 {
            bbstate |= Self.new
        } else if bbstate & Self.unknown != 0 {
            if zp.decode(&ctxRoot) != 0 { bbstate |= Self.new }
        }

        if bbstate & Self.new != 0 {
            for buckno in 0..<count where bucketState[buckno] & Self.unknown != 0 {
                var ctx = 0
                if band > 0 {
                    let k = (first + buckno) << 2
                    let parent = Int(map.bucketOffsets[base + (k >> 4)])
                    if parent >= 0 {
                        let kk = parent + (k & 0xf)
                        if map.pool[kk] != 0 { ctx += 1 }
                        if map.pool[kk + 1] != 0 { ctx += 1 }
                        if map.pool[kk + 2] != 0 { ctx += 1 }
                        if ctx < 3 && map.pool[kk + 3] != 0 { ctx += 1 }
                    }
                }
                if bbstate & Self.active != 0 { ctx |= 4 }
                if zp.decode(&ctxBucket[band * 8 + ctx]) != 0 {
                    bucketState[buckno] |= Self.new
                }
            }

            var thres = quantHi[band]
            for buckno in 0..<count where bucketState[buckno] & Self.new != 0 {
                let cbase = buckno * 16
                var offset = Int(map.bucketOffsets[base + first + buckno])
                if offset < 0 {
                    offset = map.allocate(base + first + buckno)
                    if first == 0 {
                        for i in 0..<16 where coeffState[i] != Self.zero {
                            coeffState[i] = Self.unknown
                        }
                    } else {
                        for i in 0..<16 { coeffState[cbase + i] = Self.unknown }
                    }
                }
                var gotcha = 0
                for i in 0..<16 where coeffState[cbase + i] & Self.unknown != 0 {
                    gotcha += 1
                }
                let bucketActive = bucketState[buckno] & Self.active != 0
                for i in 0..<16 where coeffState[cbase + i] & Self.unknown != 0 {
                    if band == 0 { thres = quantLo[i] }
                    var ctx = min(gotcha, 7)
                    if bucketActive { ctx |= 8 }
                    if zp.decode(&ctxStart[ctx]) != 0 {
                        coeffState[cbase + i] |= Self.new
                        let half = thres >> 1
                        let coeff = thres + half - (half >> 2)
                        let negative = zp.decodeIW() != 0
                        map.pool[offset + i] = Int16(truncatingIfNeeded: negative ? -coeff : coeff)
                        gotcha = 0
                    } else if gotcha > 0 {
                        gotcha -= 1
                    }
                }
            }
        }

        if bbstate & Self.active != 0 {
            var thres = quantHi[band]
            for buckno in 0..<count where bucketState[buckno] & Self.active != 0 {
                let cbase = buckno * 16
                let offset = Int(map.bucketOffsets[base + first + buckno])
                guard offset >= 0 else { continue }
                for i in 0..<16 where coeffState[cbase + i] & Self.active != 0 {
                    let original = Int(map.pool[offset + i])
                    var coeff = abs(original)
                    if band == 0 { thres = quantLo[i] }
                    if coeff <= 3 * thres {
                        coeff += thres >> 2
                        if zp.decode(&ctxMant) != 0 {
                            coeff += thres >> 1
                        } else {
                            coeff = coeff - thres + (thres >> 1)
                        }
                    } else {
                        if zp.decodeIW() != 0 {
                            coeff += thres >> 1
                        } else {
                            coeff = coeff - thres + (thres >> 1)
                        }
                    }
                    map.pool[offset + i] = Int16(truncatingIfNeeded: original > 0 ? coeff : -coeff)
                }
            }
        }
    }
}

nonisolated struct DjVuIW44Image: Sendable {
    private var ymap: DjVuIW44Map?
    private var cbmap: DjVuIW44Map?
    private var crmap: DjVuIW44Map?
    private var ycodec = DjVuIW44Codec()
    private var cbcodec = DjVuIW44Codec()
    private var crcodec = DjVuIW44Codec()
    private var currentSlice = 0
    private var currentSerial = 0
    private var chromaDelay = 0
    private var chromaHalf = false
    private(set) var isGrayscale = true

    static let maxPixels = 64_000_000

    var width: Int { ymap?.width ?? 0 }
    var height: Int { ymap?.height ?? 0 }
    var hasData: Bool { ymap != nil }
    var byteCost: Int { (ymap?.byteCost ?? 0) + (cbmap?.byteCost ?? 0) + (crmap?.byteCost ?? 0) + 512 }

    static func headerSize(_ bytes: [UInt8]) -> (width: Int, height: Int)? {
        guard bytes.count >= 8, bytes[0] == 0 else { return nil }
        let width = (Int(bytes[4]) << 8) | Int(bytes[5])
        let height = (Int(bytes[6]) << 8) | Int(bytes[7])
        guard width > 0 && height > 0 else { return nil }
        return (width, height)
    }

    mutating func decodeChunk(_ bytes: [UInt8]) throws {
        guard bytes.count >= 2 else { throw DocumentError.corrupted("An IW44 chunk is truncated.") }
        let serial = Int(bytes[0])
        let slices = Int(bytes[1])
        guard serial == currentSerial else { throw DocumentError.corrupted("IW44 chunks are out of order.") }
        var position = 2
        if serial == 0 {
            guard bytes.count >= 8 else { throw DocumentError.corrupted("An IW44 header is truncated.") }
            let major = Int(bytes[2])
            let minor = Int(bytes[3])
            guard major & 0x7f == 1 else { throw DocumentError.corrupted("Unsupported IW44 codec version.") }
            let width = (Int(bytes[4]) << 8) | Int(bytes[5])
            let height = (Int(bytes[6]) << 8) | Int(bytes[7])
            position = 8
            var delayByte = 0
            if minor >= 2 && bytes.count >= 9 {
                delayByte = Int(bytes[8])
                position = 9
            }
            guard width > 0, height > 0, width * height <= Self.maxPixels else {
                throw DocumentError.corrupted("An IW44 image has an invalid size.")
            }
            chromaDelay = minor >= 2 ? delayByte & 0x7f : 0
            chromaHalf = minor >= 2 ? (delayByte & 0x80) == 0 : false
            ymap = DjVuIW44Map(width: width, height: height)
            ycodec = DjVuIW44Codec()
            currentSlice = 0
            if major & 0x80 != 0 {
                isGrayscale = true
                cbmap = nil
                crmap = nil
            } else {
                isGrayscale = false
                cbmap = DjVuIW44Map(width: width, height: height)
                crmap = DjVuIW44Map(width: width, height: height)
                cbcodec = DjVuIW44Codec()
                crcodec = DjVuIW44Codec()
            }
        }
        guard var y = ymap else { throw DocumentError.corrupted("An IW44 image has no header.") }
        ymap = nil
        var cb = cbmap
        var cr = crmap
        cbmap = nil
        crmap = nil
        defer {
            ymap = y
            cbmap = cb
            crmap = cr
        }
        var zp = DjVuZPDecoder(bytes: bytes, start: position)
        let target = currentSlice + slices
        let hasChroma = cb != nil && cr != nil
        var flag = true
        while flag && currentSlice < target {
            try Task.checkCancellation()
            flag = ycodec.codeSlice(&zp, map: &y)
            if hasChroma && chromaDelay <= currentSlice {
                let f1 = cbcodec.codeSlice(&zp, map: &cb!)
                let f2 = crcodec.codeSlice(&zp, map: &cr!)
                flag = flag || f1 || f2
            }
            currentSlice += 1
            if zp.isExhausted { break }
        }
        currentSerial += 1
    }

    func raster(subsample: Int) -> DjVuRaster? {
        guard let ymap else { return nil }
        let s = DjVuIW44Map.powerOfTwoSubsample(subsample)
        let luma = ymap.reconstruct(subsample: s)
        let count = luma.width * luma.height
        guard let cbmap, let crmap, !isGrayscale else {
            var pixels = [UInt8](repeating: 0, count: count)
            luma.values.withUnsafeBufferPointer { src in
                pixels.withUnsafeMutableBufferPointer { dst in
                    for i in 0..<count {
                        dst[i] = UInt8(truncatingIfNeeded: 127 - Int(src[i]))
                    }
                }
            }
            return DjVuRaster(width: luma.width, height: luma.height, isGray: true, pixels: pixels)
        }
        let chromaSubsample = chromaHalf && s < 2 ? 2 : s
        let cbValues = expand(cbmap.reconstruct(subsample: chromaSubsample), factor: chromaSubsample / s, width: luma.width, height: luma.height)
        let crValues = expand(crmap.reconstruct(subsample: chromaSubsample), factor: chromaSubsample / s, width: luma.width, height: luma.height)
        var pixels = [UInt8](repeating: 0, count: count * 3)
        luma.values.withUnsafeBufferPointer { yp in
            cbValues.withUnsafeBufferPointer { bp in
                crValues.withUnsafeBufferPointer { rp in
                    pixels.withUnsafeMutableBufferPointer { out in
                        for i in 0..<count {
                            let y = Int(yp[i])
                            let b = Int(bp[i])
                            let r = Int(rp[i])
                            let t1 = b >> 2
                            let t2 = r + (r >> 1)
                            let t3 = y + 128 - t1
                            let tr = y + 128 + t2
                            let tg = t3 - (t2 >> 1)
                            let tb = t3 + (b << 1)
                            out[3 * i] = UInt8(max(0, min(255, tr)))
                            out[3 * i + 1] = UInt8(max(0, min(255, tg)))
                            out[3 * i + 2] = UInt8(max(0, min(255, tb)))
                        }
                    }
                }
            }
        }
        return DjVuRaster(width: luma.width, height: luma.height, isGray: false, pixels: pixels)
    }

    private func expand(_ source: (width: Int, height: Int, values: [Int8]), factor: Int, width: Int, height: Int) -> [Int8] {
        if factor <= 1 && source.width == width && source.height == height { return source.values }
        var result = [Int8](repeating: 0, count: width * height)
        let f = max(1, factor)
        let srcHeight = source.height
        for row in 0..<height {
            let bottomUp = height - 1 - row
            let srcBottomUp = min(srcHeight - 1, bottomUp / f)
            let srcRow = srcHeight - 1 - srcBottomUp
            let srcBase = srcRow * source.width
            let dstBase = row * width
            for col in 0..<width {
                result[dstBase + col] = source.values[srcBase + min(source.width - 1, col / f)]
            }
        }
        return result
    }
}
