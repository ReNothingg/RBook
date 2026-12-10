import Foundation

nonisolated enum DjVuMMR {
    nonisolated struct Code {
        let bits: String
        let run: Int
    }

    static let whiteCodes: [Code] = [
        Code(bits: "00110101", run: 0), Code(bits: "000111", run: 1), Code(bits: "0111", run: 2), Code(bits: "1000", run: 3),
        Code(bits: "1011", run: 4), Code(bits: "1100", run: 5), Code(bits: "1110", run: 6), Code(bits: "1111", run: 7),
        Code(bits: "10011", run: 8), Code(bits: "10100", run: 9), Code(bits: "00111", run: 10), Code(bits: "01000", run: 11),
        Code(bits: "001000", run: 12), Code(bits: "000011", run: 13), Code(bits: "110100", run: 14), Code(bits: "110101", run: 15),
        Code(bits: "101010", run: 16), Code(bits: "101011", run: 17), Code(bits: "0100111", run: 18), Code(bits: "0001100", run: 19),
        Code(bits: "0001000", run: 20), Code(bits: "0010111", run: 21), Code(bits: "0000011", run: 22), Code(bits: "0000100", run: 23),
        Code(bits: "0101000", run: 24), Code(bits: "0101011", run: 25), Code(bits: "0010011", run: 26), Code(bits: "0100100", run: 27),
        Code(bits: "0011000", run: 28), Code(bits: "00000010", run: 29), Code(bits: "00000011", run: 30), Code(bits: "00011010", run: 31),
        Code(bits: "00011011", run: 32), Code(bits: "00010010", run: 33), Code(bits: "00010011", run: 34), Code(bits: "00010100", run: 35),
        Code(bits: "00010101", run: 36), Code(bits: "00010110", run: 37), Code(bits: "00010111", run: 38), Code(bits: "00101000", run: 39),
        Code(bits: "00101001", run: 40), Code(bits: "00101010", run: 41), Code(bits: "00101011", run: 42), Code(bits: "00101100", run: 43),
        Code(bits: "00101101", run: 44), Code(bits: "00000100", run: 45), Code(bits: "00000101", run: 46), Code(bits: "00001010", run: 47),
        Code(bits: "00001011", run: 48), Code(bits: "01010010", run: 49), Code(bits: "01010011", run: 50), Code(bits: "01010100", run: 51),
        Code(bits: "01010101", run: 52), Code(bits: "00100100", run: 53), Code(bits: "00100101", run: 54), Code(bits: "01011000", run: 55),
        Code(bits: "01011001", run: 56), Code(bits: "01011010", run: 57), Code(bits: "01011011", run: 58), Code(bits: "01001010", run: 59),
        Code(bits: "01001011", run: 60), Code(bits: "00110010", run: 61), Code(bits: "00110011", run: 62), Code(bits: "00110100", run: 63),
        Code(bits: "11011", run: 64), Code(bits: "10010", run: 128), Code(bits: "010111", run: 192), Code(bits: "0110111", run: 256),
        Code(bits: "00110110", run: 320), Code(bits: "00110111", run: 384), Code(bits: "01100100", run: 448), Code(bits: "01100101", run: 512),
        Code(bits: "01101000", run: 576), Code(bits: "01100111", run: 640), Code(bits: "011001100", run: 704), Code(bits: "011001101", run: 768),
        Code(bits: "011010010", run: 832), Code(bits: "011010011", run: 896), Code(bits: "011010100", run: 960), Code(bits: "011010101", run: 1024),
        Code(bits: "011010110", run: 1088), Code(bits: "011010111", run: 1152), Code(bits: "011011000", run: 1216), Code(bits: "011011001", run: 1280),
        Code(bits: "011011010", run: 1344), Code(bits: "011011011", run: 1408), Code(bits: "010011000", run: 1472), Code(bits: "010011001", run: 1536),
        Code(bits: "010011010", run: 1600), Code(bits: "011000", run: 1664), Code(bits: "010011011", run: 1728)
    ]

    static let blackCodes: [Code] = [
        Code(bits: "0000110111", run: 0), Code(bits: "010", run: 1), Code(bits: "11", run: 2), Code(bits: "10", run: 3),
        Code(bits: "011", run: 4), Code(bits: "0011", run: 5), Code(bits: "0010", run: 6), Code(bits: "00011", run: 7),
        Code(bits: "000101", run: 8), Code(bits: "000100", run: 9), Code(bits: "0000100", run: 10), Code(bits: "0000101", run: 11),
        Code(bits: "0000111", run: 12), Code(bits: "00000100", run: 13), Code(bits: "00000111", run: 14), Code(bits: "000011000", run: 15),
        Code(bits: "0000010111", run: 16), Code(bits: "0000011000", run: 17), Code(bits: "0000001000", run: 18), Code(bits: "00001100111", run: 19),
        Code(bits: "00001101000", run: 20), Code(bits: "00001101100", run: 21), Code(bits: "00000110111", run: 22), Code(bits: "00000101000", run: 23),
        Code(bits: "00000010111", run: 24), Code(bits: "00000011000", run: 25), Code(bits: "000011001010", run: 26), Code(bits: "000011001011", run: 27),
        Code(bits: "000011001100", run: 28), Code(bits: "000011001101", run: 29), Code(bits: "000001101000", run: 30), Code(bits: "000001101001", run: 31),
        Code(bits: "000001101010", run: 32), Code(bits: "000001101011", run: 33), Code(bits: "000011010010", run: 34), Code(bits: "000011010011", run: 35),
        Code(bits: "000011010100", run: 36), Code(bits: "000011010101", run: 37), Code(bits: "000011010110", run: 38), Code(bits: "000011010111", run: 39),
        Code(bits: "000001101100", run: 40), Code(bits: "000001101101", run: 41), Code(bits: "000011011010", run: 42), Code(bits: "000011011011", run: 43),
        Code(bits: "000001010100", run: 44), Code(bits: "000001010101", run: 45), Code(bits: "000001010110", run: 46), Code(bits: "000001010111", run: 47),
        Code(bits: "000001100100", run: 48), Code(bits: "000001100101", run: 49), Code(bits: "000001010010", run: 50), Code(bits: "000001010011", run: 51),
        Code(bits: "000000100100", run: 52), Code(bits: "000000110111", run: 53), Code(bits: "000000111000", run: 54), Code(bits: "000000100111", run: 55),
        Code(bits: "000000101000", run: 56), Code(bits: "000001011000", run: 57), Code(bits: "000001011001", run: 58), Code(bits: "000000101011", run: 59),
        Code(bits: "000000101100", run: 60), Code(bits: "000001011010", run: 61), Code(bits: "000001100110", run: 62), Code(bits: "000001100111", run: 63),
        Code(bits: "0000001111", run: 64), Code(bits: "000011001000", run: 128), Code(bits: "000011001001", run: 192), Code(bits: "000001011011", run: 256),
        Code(bits: "000000110011", run: 320), Code(bits: "000000110100", run: 384), Code(bits: "000000110101", run: 448), Code(bits: "0000001101100", run: 512),
        Code(bits: "0000001101101", run: 576), Code(bits: "0000001001010", run: 640), Code(bits: "0000001001011", run: 704), Code(bits: "0000001001100", run: 768),
        Code(bits: "0000001001101", run: 832), Code(bits: "0000001110010", run: 896), Code(bits: "0000001110011", run: 960), Code(bits: "0000001110100", run: 1024),
        Code(bits: "0000001110101", run: 1088), Code(bits: "0000001110110", run: 1152), Code(bits: "0000001110111", run: 1216), Code(bits: "0000001010010", run: 1280),
        Code(bits: "0000001010011", run: 1344), Code(bits: "0000001010100", run: 1408), Code(bits: "0000001010101", run: 1472), Code(bits: "0000001011010", run: 1536),
        Code(bits: "0000001011011", run: 1600), Code(bits: "0000001100100", run: 1664), Code(bits: "0000001100101", run: 1728)
    ]

    static let extendedCodes: [Code] = [
        Code(bits: "00000001000", run: 1792), Code(bits: "00000001100", run: 1856), Code(bits: "00000001101", run: 1920),
        Code(bits: "000000010010", run: 1984), Code(bits: "000000010011", run: 2048), Code(bits: "000000010100", run: 2112),
        Code(bits: "000000010101", run: 2176), Code(bits: "000000010110", run: 2240), Code(bits: "000000010111", run: 2304),
        Code(bits: "000000011100", run: 2368), Code(bits: "000000011101", run: 2432), Code(bits: "000000011110", run: 2496),
        Code(bits: "000000011111", run: 2560)
    ]

    private static let lookupBits = 13

    private static func makeTable(_ codes: [Code]) -> [Int32] {
        var table = [Int32](repeating: -1, count: 1 << lookupBits)
        for code in codes + extendedCodes {
            let length = code.bits.count
            var value = 0
            for c in code.bits { value = (value << 1) | (c == "1" ? 1 : 0) }
            let shift = lookupBits - length
            let base = value << shift
            for fill in 0..<(1 << shift) {
                table[base | fill] = Int32((code.run << 4) | length)
            }
        }
        return table
    }

    static let whiteTable: [Int32] = makeTable(whiteCodes)
    static let blackTable: [Int32] = makeTable(blackCodes)

    private struct BitReader {
        let bytes: [UInt8]
        let end: Int
        var position: Int
        var bitOffset = 0

        init(bytes: [UInt8], start: Int, end: Int) {
            self.bytes = bytes
            self.position = start
            self.end = min(end, bytes.count)
        }

        var isAtEnd: Bool { position >= end }

        func peek(_ count: Int) -> Int {
            var value = 0
            var pos = position
            var bit = bitOffset
            for _ in 0..<count {
                let byte = pos < end ? Int(bytes[pos]) : 0
                value = (value << 1) | ((byte >> (7 - bit)) & 1)
                bit += 1
                if bit == 8 { bit = 0; pos += 1 }
            }
            return value
        }

        mutating func skip(_ count: Int) {
            let total = bitOffset + count
            position += total >> 3
            bitOffset = total & 7
        }
    }

    private enum LineError: Error {
        case invalid
        case endOfData
    }

    static func decode(_ bytes: [UInt8]) throws -> DjVuJB2Image {
        guard bytes.count >= 8 else { throw DocumentError.corrupted("The MMR mask is truncated.") }
        guard bytes[0] == 0x4d, bytes[1] == 0x4d, bytes[2] == 0x52, bytes[3] & 0xfc == 0 else {
            throw DocumentError.corrupted("The MMR mask has an invalid header.")
        }
        let invert = bytes[3] & 1 != 0
        let striped = bytes[3] & 2 != 0
        let width = (Int(bytes[4]) << 8) | Int(bytes[5])
        let height = (Int(bytes[6]) << 8) | Int(bytes[7])
        guard width > 0, height > 0, width * height <= 100_000_000 else {
            throw DocumentError.corrupted("The MMR mask has an invalid size.")
        }
        var position = 8
        var rowsPerStrip = height
        if striped {
            guard bytes.count >= 10 else { throw DocumentError.corrupted("The MMR mask is truncated.") }
            rowsPerStrip = max(1, (Int(bytes[8]) << 8) | Int(bytes[9]))
            position = 10
        }
        var bits = [UInt8](repeating: 0, count: width * height)
        var row = 0
        while row < height {
            let stripRows = min(rowsPerStrip, height - row)
            var stripEnd = bytes.count
            if striped {
                guard position + 4 <= bytes.count else { break }
                let length = (Int(bytes[position]) << 24) | (Int(bytes[position + 1]) << 16) | (Int(bytes[position + 2]) << 8) | Int(bytes[position + 3])
                position += 4
                stripEnd = min(bytes.count, position + max(0, length))
            }
            var reader = BitReader(bytes: bytes, start: position, end: stripEnd)
            var reference: [Int] = [width, width]
            bits.withUnsafeMutableBufferPointer { out in
                for r in 0..<stripRows {
                    guard let changes = try? decodeLine(&reader, width: width, reference: reference, row: out.baseAddress! + (row + r) * width) else {
                        break
                    }
                    reference = changes
                    reference.append(width)
                    reference.append(width)
                }
            }
            row += stripRows
            position = stripEnd
            if !striped { break }
        }
        if invert {
            for i in 0..<bits.count { bits[i] ^= 1 }
        }
        let shape = DjVuJB2Shape(width: width, height: height, bits: bits)
        return DjVuJB2Image(width: width, height: height, shapes: [shape], blits: [DjVuJB2Blit(shape: 0, left: 0, bottom: 0)])
    }

    private static func readRun(_ reader: inout BitReader, black: Bool) throws -> Int {
        var total = 0
        let table = black ? blackTable : whiteTable
        for _ in 0..<64 {
            let entry = table[reader.peek(lookupBits)]
            guard entry >= 0 else { throw LineError.invalid }
            let length = Int(entry & 0xf)
            let run = Int(entry >> 4)
            reader.skip(length)
            total += run
            if run < 64 { return total }
        }
        throw LineError.invalid
    }

    private static func decodeLine(_ reader: inout BitReader, width: Int, reference: [Int], row: UnsafeMutablePointer<UInt8>) throws -> [Int] {
        var changes: [Int] = []
        changes.reserveCapacity(64)
        var a0 = -1
        var black = false
        var refIndex = 0
        func fill(from start: Int, to end: Int) {
            guard black else { return }
            let s = max(0, start)
            let e = min(width, end)
            if s < e { (row + s).update(repeating: 1, count: e - s) }
        }
        var guardCount = 0
        while a0 < width {
            guardCount += 1
            if guardCount > 4 * width + 16 { throw LineError.invalid }
            while refIndex > 0 && reference[refIndex - 1] > a0 { refIndex -= 1 }
            while refIndex < reference.count && reference[refIndex] <= a0 { refIndex += 1 }
            if (refIndex & 1) != (black ? 1 : 0) { refIndex += 1 }
            let b1 = refIndex < reference.count ? reference[refIndex] : width
            let b2 = refIndex + 1 < reference.count ? reference[refIndex + 1] : width
            if reader.isAtEnd && reader.peek(12) == 0 { throw LineError.endOfData }
            let peek = reader.peek(7)
            if peek & 0x40 != 0 {
                reader.skip(1)
                let a1 = b1
                fill(from: a0, to: a1)
                if a1 < width { changes.append(a1) }
                guard a1 > a0 || (a0 < 0 && a1 >= 0) else { throw LineError.invalid }
                a0 = a1
                black.toggle()
            } else if peek & 0x70 == 0x10 {
                reader.skip(3)
                let start = max(0, a0)
                let run1 = try readRun(&reader, black: black)
                let run2 = try readRun(&reader, black: !black)
                let a1 = start + run1
                let a2 = a1 + run2
                fill(from: start, to: a1)
                black.toggle()
                fill(from: a1, to: a2)
                black.toggle()
                if a1 < width { changes.append(a1) }
                if a2 < width { changes.append(a2) }
                guard a2 > a0 else { throw LineError.invalid }
                a0 = a2
            } else if peek & 0x78 == 0x08 {
                reader.skip(4)
                fill(from: a0, to: b2)
                guard b2 > a0 else { throw LineError.invalid }
                a0 = b2
            } else {
                let delta: Int
                if peek & 0x70 == 0x30 {
                    reader.skip(3); delta = 1
                } else if peek & 0x70 == 0x20 {
                    reader.skip(3); delta = -1
                } else if peek & 0x7e == 0x06 {
                    reader.skip(6); delta = 2
                } else if peek & 0x7e == 0x04 {
                    reader.skip(6); delta = -2
                } else if peek == 0x03 {
                    reader.skip(7); delta = 3
                } else if peek == 0x02 {
                    reader.skip(7); delta = -3
                } else {
                    if reader.peek(12) == 1 { throw LineError.endOfData }
                    throw LineError.invalid
                }
                let a1 = b1 + delta
                guard a1 >= 0, a1 > a0 || (a0 < 0 && a1 >= 0), a1 <= width else { throw LineError.invalid }
                fill(from: a0, to: a1)
                if a1 < width { changes.append(a1) }
                a0 = a1
                black.toggle()
            }
        }
        return changes
    }
}
