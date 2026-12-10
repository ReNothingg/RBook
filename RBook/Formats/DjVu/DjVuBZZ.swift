import Foundation

nonisolated enum DjVuBZZ {
    static let maxBlockSize = 4096 * 1024
    static let maxOutputSize = 256 * 1024 * 1024

    static func decode(_ data: Data) throws -> [UInt8] {
        try decode([UInt8](data))
    }

    static func decode(_ bytes: [UInt8], start: Int = 0, end: Int? = nil) throws -> [UInt8] {
        var zp = DjVuZPDecoder(bytes: bytes, start: start, end: end)
        var contexts = [UInt8](repeating: 0, count: 300)
        var output: [UInt8] = []
        var blocks = 0
        while true {
            try Task.checkCancellation()
            let size = zp.decodeRawBits(24)
            if zp.isExhausted {
                if blocks > 0 { break }
                throw DocumentError.corrupted("BZZ stream is truncated.")
            }
            if size == 0 { break }
            guard size <= maxBlockSize else {
                throw DocumentError.corrupted("BZZ block is too large.")
            }
            guard output.count + size <= maxOutputSize else {
                throw DocumentError.corrupted("BZZ stream is too large.")
            }
            let block: ArraySlice<UInt8>
            do {
                block = try decodeBlock(size: size, zp: &zp, contexts: &contexts)
            } catch {
                if blocks > 0 { break }
                throw error
            }
            output.append(contentsOf: block)
            blocks += 1
            if zp.isExhausted { break }
        }
        return output
    }

    private static func decodeBlock(size: Int, zp: inout DjVuZPDecoder, contexts: inout [UInt8]) throws -> ArraySlice<UInt8> {
        var data = [UInt8](repeating: 0, count: size)
        var fshift: UInt32 = 0
        if zp.decodeRaw() != 0 {
            fshift += 1
            if zp.decodeRaw() != 0 { fshift += 1 }
        }
        var markerpos = -1
        var coder = zp
        var ctxStorage = contexts
        contexts = []
        var mtfStorage = [UInt8](0...255)
        ctxStorage.withUnsafeMutableBufferPointer { cp in
            data.withUnsafeMutableBufferPointer { dp in
                mtfStorage.withUnsafeMutableBufferPointer { mp in
                    let ctx = cp.baseAddress!
                    let mtf = mp.baseAddress!
                    var freq0: UInt32 = 0, freq1: UInt32 = 0, freq2: UInt32 = 0, freq3: UInt32 = 0
                    var fadd: UInt32 = 4
                    var mtfno = 3
                    for i in 0..<size {
                        if i & 4095 == 0 && Task.isCancelled { break }
                        let ctxid = mtfno < 2 ? mtfno : 2
                        if coder.decode(&ctx[ctxid]) != 0 {
                            mtfno = 0
                        } else if coder.decode(&ctx[3 + ctxid]) != 0 {
                            mtfno = 1
                        } else {
                            var cp = 6
                            var bits = 1
                            mtfno = 256
                            while bits < 8 {
                                if coder.decode(&ctx[cp]) != 0 {
                                    var n = 1
                                    let limit = 1 << bits
                                    while n < limit {
                                        n = (n << 1) | coder.decode(&ctx[cp + n])
                                    }
                                    mtfno = n
                                    break
                                }
                                cp += 1 << bits
                                bits += 1
                            }
                            if mtfno == 256 {
                                dp[i] = 0
                                markerpos = i
                                if coder.isExhausted { break }
                                continue
                            }
                        }
                        let symbol = mtf[mtfno]
                        dp[i] = symbol
                        fadd = fadd &+ (fadd >> fshift)
                        if fadd > 0x1000_0000 {
                            fadd >>= 24
                            freq0 >>= 24
                            freq1 >>= 24
                            freq2 >>= 24
                            freq3 >>= 24
                        }
                        var fc = fadd
                        switch mtfno {
                        case 0: fc = fc &+ freq0
                        case 1: fc = fc &+ freq1
                        case 2: fc = fc &+ freq2
                        case 3: fc = fc &+ freq3
                        default: break
                        }
                        var k = mtfno
                        if k >= 4 {
                            memmove(mtf + 4, mtf + 3, k - 3)
                            k = 3
                        }
                        while k > 0 {
                            let previous: UInt32
                            switch k {
                            case 1: previous = freq0
                            case 2: previous = freq1
                            default: previous = freq2
                            }
                            guard fc >= previous else { break }
                            mtf[k] = mtf[k - 1]
                            switch k {
                            case 1: freq1 = freq0
                            case 2: freq2 = freq1
                            default: freq3 = freq2
                            }
                            k -= 1
                        }
                        mtf[k] = symbol
                        switch k {
                        case 0: freq0 = fc
                        case 1: freq1 = fc
                        case 2: freq2 = fc
                        default: freq3 = fc
                        }
                        if coder.isExhausted && (i & 0xfff) == 0 { break }
                    }
                }
            }
        }
        zp = coder
        contexts = ctxStorage
        try Task.checkCancellation()

        guard markerpos >= 1 && markerpos < size, !zp.isExhausted else {
            throw DocumentError.corrupted("BZZ block marker is invalid.")
        }

        var posn = [UInt32](repeating: 0, count: size)
        var count = [Int](repeating: 0, count: 256)
        var last = 0
        var consistent = true
        data.withUnsafeMutableBufferPointer { dp in
            posn.withUnsafeMutableBufferPointer { pp in
                count.withUnsafeMutableBufferPointer { cp in
                    for i in 0..<size where i != markerpos {
                        let c = Int(dp[i])
                        pp[i] = (UInt32(c) << 24) | (UInt32(truncatingIfNeeded: cp[c]) & 0xffffff)
                        cp[c] += 1
                    }
                    var running = 1
                    for i in 0..<256 {
                        let tmp = cp[i]
                        cp[i] = running
                        running += tmp
                    }
                    var i = 0
                    last = size - 1
                    while last > 0 {
                        let n = pp[i]
                        let c = Int(n >> 24)
                        last -= 1
                        dp[last] = UInt8(c)
                        i = cp[c] + Int(n & 0xffffff)
                        if i >= size {
                            consistent = false
                            break
                        }
                    }
                    if consistent && i != markerpos { consistent = false }
                }
            }
        }
        guard consistent else {
            throw DocumentError.corrupted("BZZ block checksum failed.")
        }
        return data[0..<(size - 1)]
    }
}
