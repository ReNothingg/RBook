import Foundation

nonisolated struct DjVuJB2Shape: Sendable {
    let width: Int
    let height: Int
    let bits: [UInt8]

    var byteCost: Int { bits.count + 32 }
}

nonisolated struct DjVuJB2Rect: Sendable {
    var left: Int
    var right: Int
    var bottom: Int
    var top: Int

    static func of(_ shape: DjVuJB2Shape) -> DjVuJB2Rect {
        let w = shape.width
        let h = shape.height
        guard w > 0 && h > 0 else { return DjVuJB2Rect(left: 0, right: -1, bottom: 0, top: -1) }
        var minRow = h, maxRow = -1, minCol = w, maxCol = -1
        shape.bits.withUnsafeBufferPointer { p in
            for row in 0..<h {
                let base = row * w
                var first = -1
                var last = -1
                for col in 0..<w where p[base + col] != 0 {
                    if first < 0 { first = col }
                    last = col
                }
                if first >= 0 {
                    if row < minRow { minRow = row }
                    maxRow = row
                    if first < minCol { minCol = first }
                    if last > maxCol { maxCol = last }
                }
            }
        }
        guard maxRow >= 0 else { return DjVuJB2Rect(left: 0, right: -1, bottom: 0, top: -1) }
        return DjVuJB2Rect(left: minCol, right: maxCol, bottom: h - 1 - maxRow, top: h - 1 - minRow)
    }
}

nonisolated struct DjVuJB2Blit: Sendable {
    let shape: Int32
    let left: Int32
    let bottom: Int32
}

nonisolated final class DjVuJB2Dictionary: Sendable {
    let shapes: [DjVuJB2Shape]
    let rects: [DjVuJB2Rect]
    let byteCost: Int

    init(shapes: [DjVuJB2Shape], rects: [DjVuJB2Rect]) {
        self.shapes = shapes
        self.rects = rects
        self.byteCost = shapes.reduce(0) { $0 + $1.byteCost } + rects.count * 32
    }
}

nonisolated struct DjVuJB2Image: Sendable {
    let width: Int
    let height: Int
    let shapes: [DjVuJB2Shape]
    let blits: [DjVuJB2Blit]

    var byteCost: Int { shapes.reduce(0) { $0 + $1.byteCost } + blits.count * 12 + 64 }
}

nonisolated struct DjVuJB2Decoder {
    private enum Record {
        static let startOfData = 0
        static let newMark = 1
        static let newMarkLibraryOnly = 2
        static let newMarkImageOnly = 3
        static let matchedRefine = 4
        static let matchedRefineLibraryOnly = 5
        static let matchedRefineImageOnly = 6
        static let matchedCopy = 7
        static let nonMarkData = 8
        static let requiredDictOrReset = 9
        static let preservedComment = 10
        static let endOfData = 11
    }

    private enum Num {
        static let commentByte = 0
        static let commentLength = 1
        static let recordType = 2
        static let matchIndex = 3
        static let absLocX = 4
        static let absLocY = 5
        static let absSizeX = 6
        static let absSizeY = 7
        static let imageSize = 8
        static let inheritedShapeCount = 9
        static let relLocXCurrent = 10
        static let relLocXLast = 11
        static let relLocYCurrent = 12
        static let relLocYLast = 13
        static let relSizeX = 14
        static let relSizeY = 15
        static let count = 16
    }

    private static let bigPositive = 262142
    private static let bigNegative = -262143
    private static let maxCells = 4_000_000
    private static let maxShapePixels = 100_000_000
    private static let maxTotalPixels = 200_000_000
    private static let maxRecords = 8_000_000

    private var zp: DjVuZPDecoder
    private var bitcells: [UInt8] = [0]
    private var leftcell: [Int32] = [0]
    private var rightcell: [Int32] = [0]
    private var numRoots = [Int32](repeating: 0, count: Num.count)
    private var refinementFlagContext: UInt8 = 0
    private var offsetTypeContext: UInt8 = 0
    private var bitdist = [UInt8](repeating: 0, count: 1024)
    private var cbitdist = [UInt8](repeating: 0, count: 2048)
    private var lastBottom = 0
    private var lastLeft = 0
    private var lastRight = 0
    private var lastRowBottom = 0
    private var lastRowLeft = 0
    private var imageColumns = 0
    private var imageRows = 0
    private var shortList = [0, 0, 0]
    private var shortListPosition = 0
    private var gotStartRecord = false
    private var shapes: [DjVuJB2Shape] = []
    private var libraryShapes: [Int] = []
    private var libraryRects: [DjVuJB2Rect] = []
    private var blits: [DjVuJB2Blit] = []
    private var inherited: DjVuJB2Dictionary?
    private var totalPixels = 0
    private let reproduceOldBug: Bool

    private init(bytes: [UInt8], reproduceOldBug: Bool) {
        self.zp = DjVuZPDecoder(bytes: bytes)
        self.reproduceOldBug = reproduceOldBug
    }

    static func decodeImage(_ bytes: [UInt8], reproduceOldBug: Bool = false, dictionary: () throws -> DjVuJB2Dictionary?) throws -> DjVuJB2Image {
        var decoder = DjVuJB2Decoder(bytes: bytes, reproduceOldBug: reproduceOldBug)
        try decoder.run(isDictionary: false, dictionary: dictionary)
        guard decoder.gotStartRecord, decoder.imageColumns > 0, decoder.imageRows > 0 else {
            throw DocumentError.corrupted("The JB2 image has no start record.")
        }
        return DjVuJB2Image(width: decoder.imageColumns, height: decoder.imageRows, shapes: decoder.shapes, blits: decoder.blits)
    }

    static func decodeDictionary(_ bytes: [UInt8], dictionary: () throws -> DjVuJB2Dictionary?) throws -> DjVuJB2Dictionary {
        var decoder = DjVuJB2Decoder(bytes: bytes, reproduceOldBug: false)
        try decoder.run(isDictionary: true, dictionary: dictionary)
        if decoder.libraryShapes.count == decoder.shapes.count {
            return DjVuJB2Dictionary(shapes: decoder.shapes, rects: decoder.libraryRects)
        }
        return DjVuJB2Dictionary(shapes: decoder.shapes, rects: decoder.shapes.map { DjVuJB2Rect.of($0) })
    }

    private mutating func run(isDictionary: Bool, dictionary: () throws -> DjVuJB2Dictionary?) throws {
        var records = 0
        while !zp.isExhausted {
            if records & 255 == 0 { try Task.checkCancellation() }
            records += 1
            guard records <= Self.maxRecords else { throw DocumentError.corrupted("The JB2 stream has too many records.") }
            let recordType = try codeNum(0, Record.endOfData, Num.recordType)
            if isDictionary {
                switch recordType {
                case Record.startOfData, Record.newMarkLibraryOnly, Record.matchedRefineLibraryOnly,
                     Record.requiredDictOrReset, Record.preservedComment, Record.endOfData:
                    break
                default:
                    throw DocumentError.corrupted("Unexpected record in a JB2 dictionary.")
                }
            }
            if recordType != Record.startOfData && recordType != Record.requiredDictOrReset
                && recordType != Record.preservedComment && recordType != Record.endOfData && !gotStartRecord {
                throw DocumentError.corrupted("The JB2 stream has no start record.")
            }
            switch recordType {
            case Record.startOfData:
                let columns = try codeNum(0, Self.bigPositive, Num.imageSize)
                let rows = try codeNum(0, Self.bigPositive, Num.imageSize)
                if isDictionary {
                    lastLeft = 1
                    lastRowBottom = 0
                } else {
                    guard columns > 0 && rows > 0 else { throw DocumentError.corrupted("The JB2 image has zero size.") }
                    imageColumns = columns
                    imageRows = rows
                    lastLeft = 1 + columns
                    lastRowBottom = rows
                }
                lastRowLeft = 0
                lastRight = 0
                fillShortList(lastRowBottom)
                gotStartRecord = true
                _ = zp.decode(&refinementFlagContext)
                initLibrary()
            case Record.newMark, Record.newMarkLibraryOnly, Record.newMarkImageOnly, Record.nonMarkData:
                let columns = try codeNum(0, Self.bigPositive, Num.absSizeX)
                let rows = try codeNum(0, Self.bigPositive, Num.absSizeY)
                let shape = try decodeDirect(width: columns, height: rows)
                let index = shapes.count
                shapes.append(shape)
                if recordType == Record.newMark || recordType == Record.newMarkLibraryOnly {
                    addToLibrary(index)
                }
                if recordType == Record.nonMarkData {
                    let left = try codeNum(1, imageColumns, Num.absLocX)
                    let top = try codeNum(1, imageRows, Num.absLocY)
                    try addBlit(shape: index, left: left - 1, bottom: top - rows)
                } else if recordType != Record.newMarkLibraryOnly {
                    let (left, bottom) = try codeRelativeLocation(rows: rows, columns: columns)
                    try addBlit(shape: index, left: left, bottom: bottom)
                }
            case Record.matchedRefine, Record.matchedRefineLibraryOnly, Record.matchedRefineImageOnly:
                let match = try codeMatchIndex()
                let rect = libraryRects[match]
                let reference = shapes[libraryShapes[match]]
                let xdiff = try codeNum(Self.bigNegative, Self.bigPositive, Num.relSizeX)
                let ydiff = try codeNum(Self.bigNegative, Self.bigPositive, Num.relSizeY)
                let columns = rect.right - rect.left + 1 + xdiff
                let rows = rect.top - rect.bottom + 1 + ydiff
                let shape = try decodeRefinement(width: columns, height: rows, reference: reference, rect: rect)
                let index = shapes.count
                shapes.append(shape)
                if recordType != Record.matchedRefineImageOnly {
                    addToLibrary(index)
                }
                if recordType != Record.matchedRefineLibraryOnly {
                    let (left, bottom) = try codeRelativeLocation(rows: rows, columns: columns)
                    try addBlit(shape: index, left: left, bottom: bottom)
                }
            case Record.matchedCopy:
                let match = try codeMatchIndex()
                let shapeIndex = libraryShapes[match]
                let rect = libraryRects[match]
                let shape = shapes[shapeIndex]
                let location: (Int, Int)
                if reproduceOldBug {
                    location = try codeRelativeLocation(rows: shape.height, columns: shape.width)
                } else {
                    location = try codeRelativeLocation(rows: rect.top - rect.bottom + 1, columns: rect.right - rect.left + 1)
                }
                try addBlit(shape: shapeIndex, left: location.0 - rect.left, bottom: location.1 - rect.bottom)
            case Record.requiredDictOrReset:
                if !gotStartRecord {
                    let count = try codeNum(0, Self.bigPositive, Num.inheritedShapeCount)
                    if count > 0 {
                        guard let dict = try dictionary() else {
                            throw DocumentError.corrupted("A shared JB2 dictionary is missing.")
                        }
                        guard dict.shapes.count == count else {
                            throw DocumentError.corrupted("The shared JB2 dictionary does not match.")
                        }
                        inherited = dict
                    }
                } else {
                    resetNumCoder()
                }
            case Record.preservedComment:
                let length = try codeNum(0, Self.bigPositive, Num.commentLength)
                for _ in 0..<length {
                    _ = try codeNum(0, 255, Num.commentByte)
                    if zp.isExhausted { break }
                }
            case Record.endOfData:
                return
            default:
                throw DocumentError.corrupted("Unknown JB2 record type.")
            }
        }
    }

    private mutating func initLibrary() {
        libraryShapes.removeAll(keepingCapacity: true)
        libraryRects.removeAll(keepingCapacity: true)
        shapes.removeAll(keepingCapacity: true)
        blits.removeAll(keepingCapacity: true)
        if let dict = inherited {
            shapes = dict.shapes
            libraryShapes = Array(0..<dict.shapes.count)
            libraryRects = dict.rects.count == dict.shapes.count ? dict.rects : dict.shapes.map { DjVuJB2Rect.of($0) }
        }
    }

    private mutating func addToLibrary(_ shapeIndex: Int) {
        libraryShapes.append(shapeIndex)
        libraryRects.append(DjVuJB2Rect.of(shapes[shapeIndex]))
    }

    private mutating func addBlit(shape: Int, left: Int, bottom: Int) throws {
        guard blits.count < Self.maxRecords else { throw DocumentError.corrupted("The JB2 image has too many blits.") }
        let clampedLeft = Int32(clamping: left)
        let clampedBottom = Int32(clamping: bottom)
        blits.append(DjVuJB2Blit(shape: Int32(shape), left: clampedLeft, bottom: clampedBottom))
    }

    private mutating func codeMatchIndex() throws -> Int {
        let match = try codeNum(0, libraryShapes.count - 1, Num.matchIndex)
        guard match >= 0 && match < libraryShapes.count else {
            throw DocumentError.corrupted("The JB2 stream references a missing shape.")
        }
        return match
    }

    private mutating func resetNumCoder() {
        for i in 0..<Num.count { numRoots[i] = 0 }
        bitcells = [0]
        leftcell = [0]
        rightcell = [0]
    }

    private mutating func allocateCell() throws -> Int {
        guard bitcells.count < Self.maxCells else { throw DocumentError.corrupted("The JB2 stream is too complex.") }
        bitcells.append(0)
        leftcell.append(0)
        rightcell.append(0)
        return bitcells.count - 1
    }

    private mutating func codeNum(_ lowIn: Int, _ highIn: Int, _ root: Int) throws -> Int {
        var low = lowIn
        var high = highIn
        var negative = false
        var cutoff = 0
        var phase = 1
        var range = -1
        var parent = -1
        var goRight = false
        while range != 1 {
            var cell: Int
            if parent < 0 {
                cell = Int(numRoots[root])
                if cell == 0 {
                    cell = try allocateCell()
                    numRoots[root] = Int32(cell)
                }
            } else if goRight {
                cell = Int(rightcell[parent])
                if cell == 0 {
                    cell = try allocateCell()
                    rightcell[parent] = Int32(cell)
                }
            } else {
                cell = Int(leftcell[parent])
                if cell == 0 {
                    cell = try allocateCell()
                    leftcell[parent] = Int32(cell)
                }
            }
            let decision: Bool
            if low >= cutoff {
                decision = true
            } else if high >= cutoff {
                decision = zp.decode(&bitcells[cell]) != 0
            } else {
                decision = false
            }
            parent = cell
            goRight = decision
            switch phase {
            case 1:
                negative = !decision
                if negative {
                    let temp = -low - 1
                    low = -high - 1
                    high = temp
                }
                phase = 2
                cutoff = 1
            case 2:
                if !decision {
                    phase = 3
                    range = (cutoff + 1) / 2
                    if range == 1 {
                        cutoff = 0
                    } else {
                        cutoff -= range / 2
                    }
                } else {
                    cutoff += cutoff + 1
                    if cutoff > 0x3fff_ffff { throw DocumentError.corrupted("A JB2 number is out of range.") }
                }
            default:
                range /= 2
                if range != 1 {
                    if !decision {
                        cutoff -= range / 2
                    } else {
                        cutoff += range / 2
                    }
                } else if !decision {
                    cutoff -= 1
                }
            }
        }
        return negative ? -cutoff - 1 : cutoff
    }

    private mutating func fillShortList(_ value: Int) {
        shortList[0] = value
        shortList[1] = value
        shortList[2] = value
        shortListPosition = 0
    }

    private mutating func updateShortList(_ value: Int) -> Int {
        shortListPosition += 1
        if shortListPosition == 3 { shortListPosition = 0 }
        shortList[shortListPosition] = value
        let s0 = shortList[0], s1 = shortList[1], s2 = shortList[2]
        if s0 >= s1 {
            return s0 > s2 ? (s1 >= s2 ? s1 : s2) : s0
        } else {
            return s0 < s2 ? (s1 >= s2 ? s2 : s1) : s0
        }
    }

    private mutating func codeRelativeLocation(rows: Int, columns: Int) throws -> (Int, Int) {
        guard gotStartRecord else { throw DocumentError.corrupted("The JB2 stream has no start record.") }
        let newRow = zp.decode(&offsetTypeContext) != 0
        let left: Int
        let bottom: Int
        if newRow {
            let xdiff = try codeNum(Self.bigNegative, Self.bigPositive, Num.relLocXLast)
            let ydiff = try codeNum(Self.bigNegative, Self.bigPositive, Num.relLocYLast)
            left = lastRowLeft + xdiff
            let top = lastRowBottom + ydiff
            let right = left + columns - 1
            bottom = top - rows + 1
            lastLeft = left
            lastRowLeft = left
            lastRight = right
            lastBottom = bottom
            lastRowBottom = bottom
            fillShortList(bottom)
        } else {
            let xdiff = try codeNum(Self.bigNegative, Self.bigPositive, Num.relLocXCurrent)
            let ydiff = try codeNum(Self.bigNegative, Self.bigPositive, Num.relLocYCurrent)
            left = lastRight + xdiff
            bottom = lastBottom + ydiff
            let right = left + columns - 1
            lastLeft = left
            lastRight = right
            lastBottom = updateShortList(bottom)
        }
        guard abs(left) < 0x4000_0000 && abs(bottom) < 0x4000_0000 else {
            throw DocumentError.corrupted("A JB2 location is out of range.")
        }
        return (left - 1, bottom - 1)
    }

    private mutating func checkSize(width: Int, height: Int) throws {
        guard width >= 0, height >= 0, width <= 0xffff, height <= 0xffff else {
            throw DocumentError.corrupted("A JB2 shape has an invalid size.")
        }
        let pixels = width * height
        guard pixels <= Self.maxShapePixels, totalPixels + pixels <= Self.maxTotalPixels else {
            throw DocumentError.corrupted("A JB2 shape is too large.")
        }
        totalPixels += pixels
    }

    private mutating func decodeDirect(width: Int, height: Int) throws -> DjVuJB2Shape {
        try checkSize(width: width, height: height)
        guard width > 0 && height > 0 else { return DjVuJB2Shape(width: width, height: height, bits: []) }
        let stride = width + 5
        var buffer = [UInt8](repeating: 0, count: stride * (height + 2))
        var coder = zp
        var contexts = bitdist
        bitdist = []
        buffer.withUnsafeMutableBufferPointer { bp in
            contexts.withUnsafeMutableBufferPointer { cp in
                let base = bp.baseAddress!
                let ctx = cp.baseAddress!
                for t in 0..<height {
                    let up0 = base + (t + 2) * stride + 2
                    let up1 = up0 - stride
                    let up2 = up1 - stride
                    var context = (Int(up2[-1]) << 9) | (Int(up2[0]) << 8) | (Int(up2[1]) << 7)
                        | (Int(up1[-2]) << 6) | (Int(up1[-1]) << 5) | (Int(up1[0]) << 4)
                        | (Int(up1[1]) << 3) | (Int(up1[2]) << 2) | (Int(up0[-2]) << 1) | Int(up0[-1])
                    var dx = 0
                    while dx < width {
                        let n = coder.decode(&ctx[context])
                        up0[dx] = UInt8(n)
                        dx += 1
                        context = ((context << 1) & 0x37a) | (Int(up1[dx + 2]) << 2) | (Int(up2[dx + 1]) << 7) | n
                    }
                }
            }
        }
        zp = coder
        bitdist = contexts
        var bits = [UInt8](repeating: 0, count: width * height)
        bits.withUnsafeMutableBufferPointer { dst in
            buffer.withUnsafeBufferPointer { src in
                for t in 0..<height {
                    let s = src.baseAddress! + (t + 2) * stride + 2
                    (dst.baseAddress! + t * width).update(from: s, count: width)
                }
            }
        }
        return DjVuJB2Shape(width: width, height: height, bits: bits)
    }

    private mutating func decodeRefinement(width dw: Int, height dh: Int, reference: DjVuJB2Shape, rect: DjVuJB2Rect) throws -> DjVuJB2Shape {
        try checkSize(width: dw, height: dh)
        guard dw > 0 && dh > 0 else { return DjVuJB2Shape(width: dw, height: dh, bits: []) }
        let cw = reference.width
        let ch = reference.height
        let xd2c = (dw / 2 - dw + 1) - ((rect.right - rect.left + 1) / 2 - rect.right)
        let yd2c = (dh / 2 - dh + 1) - ((rect.top - rect.bottom + 1) / 2 - rect.top)
        let rowOffset = ch - dh - yd2c
        let rstride = dw + 3
        var aligned = [UInt8](repeating: 0, count: rstride * (dh + 2))
        if cw > 0 && ch > 0 && reference.bits.count == cw * ch {
            let colStart = max(-1, -xd2c)
            let colEnd = min(dw + 1, cw - 1 - xd2c)
            if colStart <= colEnd {
                aligned.withUnsafeMutableBufferPointer { dst in
                    reference.bits.withUnsafeBufferPointer { src in
                        for t in -1...dh {
                            let srcRow = t + rowOffset
                            guard srcRow >= 0 && srcRow < ch else { continue }
                            let d = dst.baseAddress! + (t + 1) * rstride + 1 + colStart
                            let s = src.baseAddress! + srcRow * cw + colStart + xd2c
                            d.update(from: s, count: colEnd - colStart + 1)
                        }
                    }
                }
            }
        }
        let tstride = dw + 3
        var buffer = [UInt8](repeating: 0, count: tstride * (dh + 1))
        var coder = zp
        var contexts = cbitdist
        cbitdist = []
        buffer.withUnsafeMutableBufferPointer { bp in
            aligned.withUnsafeBufferPointer { rp in
                contexts.withUnsafeMutableBufferPointer { cp in
                    let base = bp.baseAddress!
                    let rbase = rp.baseAddress!
                    let ctx = cp.baseAddress!
                    for t in 0..<dh {
                        let up1 = base + t * tstride + 1
                        let up0 = up1 + tstride
                        let xup1 = rbase + t * rstride + 1
                        let xup0 = xup1 + rstride
                        let xdn1 = xup0 + rstride
                        var context = (Int(up1[-1]) << 10) | (Int(up1[0]) << 9) | (Int(up1[1]) << 8)
                            | (Int(up0[-1]) << 7) | (Int(xup1[0]) << 6) | (Int(xup0[-1]) << 5)
                            | (Int(xup0[0]) << 4) | (Int(xup0[1]) << 3) | (Int(xdn1[-1]) << 2)
                            | (Int(xdn1[0]) << 1) | Int(xdn1[1])
                        var dx = 0
                        while dx < dw {
                            let n = coder.decode(&ctx[context])
                            up0[dx] = UInt8(n)
                            dx += 1
                            context = ((context << 1) & 0x636) | (Int(up1[dx + 1]) << 8) | (Int(xup1[dx]) << 6)
                                | (Int(xup0[dx + 1]) << 3) | Int(xdn1[dx + 1]) | (n << 7)
                        }
                    }
                }
            }
        }
        zp = coder
        cbitdist = contexts
        var bits = [UInt8](repeating: 0, count: dw * dh)
        bits.withUnsafeMutableBufferPointer { dst in
            buffer.withUnsafeBufferPointer { src in
                for t in 0..<dh {
                    let s = src.baseAddress! + (t + 1) * tstride + 1
                    (dst.baseAddress! + t * dw).update(from: s, count: dw)
                }
            }
        }
        return DjVuJB2Shape(width: dw, height: dh, bits: bits)
    }
}
