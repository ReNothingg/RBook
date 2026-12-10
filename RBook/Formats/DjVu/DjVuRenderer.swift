import Foundation
import CoreGraphics
import ImageIO

nonisolated final class DjVuDecodedPage: Sendable {
    let info: DjVuPageInfo
    let background44: DjVuIW44Image?
    let backgroundRaster: DjVuRaster?
    let foreground: DjVuRaster?
    let mask: DjVuJB2Image?
    let palette: DjVuPalette?
    let byteCost: Int

    init(info: DjVuPageInfo, background44: DjVuIW44Image?, backgroundRaster: DjVuRaster?, foreground: DjVuRaster?, mask: DjVuJB2Image?, palette: DjVuPalette?) {
        self.info = info
        self.background44 = background44
        self.backgroundRaster = backgroundRaster
        self.foreground = foreground
        self.mask = mask
        self.palette = palette
        byteCost = 256 + (background44?.byteCost ?? 0) + (backgroundRaster?.byteCost ?? 0) + (foreground?.byteCost ?? 0)
            + (mask?.byteCost ?? 0) + (palette.map { $0.indices.count * 2 + $0.colors.count * 3 } ?? 0)
    }
}

nonisolated enum DjVuRenderer {
    private struct Axis {
        var lower: [Int32]
        var upper: [Int32]
        var weight: [Int32]
        var nearest: [Int32]
    }

    private struct Layer {
        let raster: DjVuRaster
        let unitX: Double
        let unitY: Double
        let anchoredBottom: Bool
    }

    static let maxOutputPixels: Double = 24_000_000

    static func render(document: DjVuDocument, pageIndex: Int, maxPixelSize: CGFloat) -> CGImage? {
        guard let page = document.decodedPage(at: pageIndex) else { return nil }
        return render(page: page, maxPixelSize: maxPixelSize)
    }

    static func render(parts: DjVuPageParts, maxPixelSize: CGFloat, dictionaryProvider: (DjVuChunkRef) throws -> DjVuJB2Dictionary) -> CGImage? {
        guard let page = decode(parts: parts, dictionaryProvider: dictionaryProvider) else { return nil }
        return render(page: page, maxPixelSize: maxPixelSize)
    }

    static func hiddenText(document: DjVuDocument, pageIndex: Int) -> String? {
        guard let parts = document.parts(forPage: pageIndex), let ref = parts.text else { return nil }
        return DjVuText.hiddenText(from: ref)
    }

    static func decode(parts: DjVuPageParts, dictionaryProvider: (DjVuChunkRef) throws -> DjVuJB2Dictionary) -> DjVuDecodedPage? {
        let layerLimit = parts.isPhotoForm ? nil : parts.info
        var background44: DjVuIW44Image?
        if !parts.background44.isEmpty {
            background44 = decodeIW44(parts.background44, limit: layerLimit)
        }

        var mask: DjVuJB2Image?
        if let ref = parts.mask {
            let version = parts.info?.version ?? 26
            mask = try? DjVuJB2Decoder.decodeImage(ref.payload(), reproduceOldBug: version < 18) {
                guard let dictionaryRef = parts.dictionary else { return nil }
                return try dictionaryProvider(dictionaryRef)
            }
        } else if let ref = parts.mmrMask {
            mask = try? DjVuMMR.decode(ref.payload())
        }

        var backgroundRaster: DjVuRaster?
        if background44 == nil, let ref = parts.backgroundJPEG ?? parts.backgroundJ2K {
            backgroundRaster = decodeEncodedImage(ref.payload())
        }

        var info = parts.info
        if info == nil || parts.isPhotoForm {
            if let background44 {
                info = DjVuPageInfo(width: background44.width, height: background44.height)
            } else if let mask {
                info = DjVuPageInfo(width: mask.width, height: mask.height)
            } else if let backgroundRaster {
                info = DjVuPageInfo(width: backgroundRaster.width, height: backgroundRaster.height)
            }
        }
        guard let info, info.width > 0, info.height > 0 else { return nil }

        var palette: DjVuPalette?
        var foreground: DjVuRaster?
        if mask != nil {
            if let ref = parts.foregroundPalette {
                palette = DjVuPalette.parse(ref.payload())
            }
            if palette == nil {
                if !parts.foreground44.isEmpty, let image = decodeIW44(parts.foreground44, limit: layerLimit) {
                    foreground = image.raster(subsample: 1)
                } else if let ref = parts.foregroundJPEG ?? parts.foregroundJ2K {
                    foreground = decodeEncodedImage(ref.payload())
                }
            }
        }
        return DjVuDecodedPage(info: info, background44: background44, backgroundRaster: backgroundRaster, foreground: foreground, mask: mask, palette: palette)
    }

    private static func decodeIW44(_ refs: [DjVuChunkRef], limit: DjVuPageInfo?) -> DjVuIW44Image? {
        if let limit, let first = refs.first,
           let size = DjVuIW44Image.headerSize(first.file.bytes(first.chunk.start, min(first.chunk.length, 16))),
           size.width > limit.width + 16 || size.height > limit.height + 16 {
            return nil
        }
        var image = DjVuIW44Image()
        for ref in refs {
            do {
                try image.decodeChunk(ref.payload())
            } catch {
                break
            }
        }
        return image.hasData ? image : nil
    }

    static func render(page: DjVuDecodedPage, maxPixelSize: CGFloat) -> CGImage? {
        let info = page.info
        let pageWidth = info.width
        let pageHeight = info.height
        let longest = max(pageWidth, pageHeight)
        var target = Double(longest)
        if maxPixelSize.isFinite && maxPixelSize > 0 {
            target = min(target, Double(maxPixelSize))
        }
        target = max(1, target)
        var scale = target / Double(longest)
        let requestedPixels = Double(pageWidth) * Double(pageHeight) * scale * scale
        if requestedPixels > maxOutputPixels {
            scale *= (maxOutputPixels / requestedPixels).squareRoot()
        }
        let outWidth = max(1, min(pageWidth, Int((Double(pageWidth) * scale).rounded())))
        let outHeight = max(1, min(pageHeight, Int((Double(pageHeight) * scale).rounded())))

        var backgroundLayer: Layer?
        if let background44 = page.background44 {
            let red = reduction(pageWidth, pageHeight, background44.width, background44.height)
            let pixelsPerSample = red.map(Double.init) ?? Double(pageWidth) / Double(background44.width)
            let sourcePerTarget = Double(pageWidth) / Double(outWidth) / pixelsPerSample
            let subsample = powerOfTwo(atMost: sourcePerTarget)
            if let raster = background44.raster(subsample: subsample) {
                backgroundLayer = makeLayer(raster: raster, red: red, subsample: subsample, pageWidth: pageWidth, pageHeight: pageHeight)
            }
        } else if let raster = page.backgroundRaster {
            let red = reduction(pageWidth, pageHeight, raster.width, raster.height)
            backgroundLayer = makeLayer(raster: raster, red: red, subsample: 1, pageWidth: pageWidth, pageHeight: pageHeight)
        }

        var foregroundLayer: Layer?
        if page.mask != nil, page.palette == nil, let raster = page.foreground {
            let red = reduction(pageWidth, pageHeight, raster.width, raster.height)
            foregroundLayer = makeLayer(raster: raster, red: red, subsample: 1, pageWidth: pageWidth, pageHeight: pageHeight)
        }

        let palette = page.palette
        let gammaTable = makeGammaTable(info.gamma)
        let backgroundIsColor = backgroundLayer.map { !$0.raster.isGray } ?? false
        let foregroundIsColor = (foregroundLayer.map { !$0.raster.isGray } ?? false) || (palette.map { !$0.isGrayscale } ?? false)
        let isGray = !backgroundIsColor && !foregroundIsColor

        var paletteColors: [DjVuRGB] = palette?.colors ?? []
        if !gammaTable.isEmpty {
            paletteColors = paletteColors.map { DjVuRGB(r: gammaTable[Int($0.r)], g: gammaTable[Int($0.g)], b: gammaTable[Int($0.b)]) }
        }
        var uniformColor = DjVuRGB(r: 0, g: 0, b: 0)
        if let palette, !paletteColors.isEmpty {
            if let first = palette.indices.first, Int(first) < paletteColors.count {
                uniformColor = paletteColors[Int(first)]
            } else {
                uniformColor = paletteColors[0]
            }
        }
        let perBlitColors = palette.map { $0.colors.count > 1 && !$0.indices.isEmpty } ?? false

        let bytesPerPixel = isGray ? 1 : 4
        let rotation = info.rotation & 3
        let finalWidth = rotation % 2 == 1 ? outHeight : outWidth
        let finalHeight = rotation % 2 == 1 ? outWidth : outHeight
        guard let data = NSMutableData(length: outWidth * outHeight * bytesPerPixel) else { return nil }
        let out = data.mutableBytes.assumingMemoryBound(to: UInt8.self)
        let target2 = ComposeTarget(out: out, width: outWidth, height: outHeight, rotation: rotation, gray: isGray, pageWidth: pageWidth, pageHeight: pageHeight)

        if let mask = page.mask {
            if perBlitColors, let palette, palette.colors.count > 256 {
                let (alpha, colors) = coverage(mask: mask, width: outWidth, height: outHeight, indices: palette.indices, indexType: UInt16.self)
                compose(target2, background: backgroundLayer, foreground: foregroundLayer, alpha: alpha, colorIndices: colors, paletteColors: paletteColors, uniformColor: uniformColor, gammaTable: gammaTable)
            } else {
                let (alpha, colors) = coverage(mask: mask, width: outWidth, height: outHeight, indices: perBlitColors ? palette?.indices : nil, indexType: UInt8.self)
                compose(target2, background: backgroundLayer, foreground: foregroundLayer, alpha: alpha, colorIndices: colors, paletteColors: paletteColors, uniformColor: uniformColor, gammaTable: gammaTable)
            }
        } else {
            compose(target2, background: backgroundLayer, foreground: nil, alpha: [], colorIndices: nil as [UInt8]?, paletteColors: [], uniformColor: uniformColor, gammaTable: gammaTable)
        }
        return makeImage(data: data, width: finalWidth, height: finalHeight, gray: isGray)
    }

    private struct ComposeTarget {
        let out: UnsafeMutablePointer<UInt8>
        let width: Int
        let height: Int
        let rotation: Int
        let gray: Bool
        let pageWidth: Int
        let pageHeight: Int

        func row(_ v: Int) -> (base: Int, step: Int) {
            let w = width, h = height
            switch rotation {
            case 1: return ((w - 1) * h + v, -h)
            case 2: return ((h - 1 - v) * w + (w - 1), -1)
            case 3: return (h - 1 - v, h)
            default: return (v * w, 1)
            }
        }
    }

    private static func compose<I: FixedWidthInteger & UnsignedInteger>(_ target: ComposeTarget, background: Layer?, foreground: Layer?, alpha: [UInt8], colorIndices: [I]?, paletteColors: [DjVuRGB], uniformColor: DjVuRGB, gammaTable: [UInt8]) {
        let width = target.width
        let height = target.height
        let gray = target.gray
        let bgX = background.map { axis(count: width, pageLength: target.pageWidth, sourceLength: $0.raster.width, unit: $0.unitX, flip: false, anchoredBottom: $0.anchoredBottom) }
        let bgY = background.map { axis(count: height, pageLength: target.pageHeight, sourceLength: $0.raster.height, unit: $0.unitY, flip: true, anchoredBottom: $0.anchoredBottom) }
        let fgX = foreground.map { axis(count: width, pageLength: target.pageWidth, sourceLength: $0.raster.width, unit: $0.unitX, flip: false, anchoredBottom: $0.anchoredBottom) }
        let fgY = foreground.map { axis(count: height, pageLength: target.pageHeight, sourceLength: $0.raster.height, unit: $0.unitY, flip: true, anchoredBottom: $0.anchoredBottom) }
        let hasBackground = background != nil
        let backgroundGray = background?.raster.isGray ?? true
        let backgroundWidth = background?.raster.width ?? 1
        let backgroundPixels = background?.raster.pixels ?? [255]
        let hasForeground = foreground != nil
        let foregroundGray = foreground?.raster.isGray ?? true
        let foregroundWidth = foreground?.raster.width ?? 1
        let foregroundPixels = foreground?.raster.pixels ?? [0]
        let hasAlpha = alpha.count == width * height
        let alphaValues = hasAlpha ? alpha : [0]
        let hasIndices = colorIndices.map { $0.count == width * height } ?? false
        let indexValues: [I] = hasIndices ? colorIndices! : [0]
        var flatPalette: [Int] = []
        flatPalette.reserveCapacity(paletteColors.count * 3)
        for c in paletteColors { flatPalette += [Int(c.r), Int(c.g), Int(c.b)] }
        if flatPalette.isEmpty { flatPalette = [0, 0, 0] }
        let paletteCount = max(1, flatPalette.count / 3)
        let gamma: [UInt8] = gammaTable.count == 256 ? gammaTable : (0...255).map { UInt8($0) }
        let bxl = bgX?.lower ?? [0], bxu = bgX?.upper ?? [0], bxw = bgX?.weight ?? [0]
        let byl = bgY?.lower ?? [0], byu = bgY?.upper ?? [0], byw = bgY?.weight ?? [0]
        let fxn = fgX?.nearest ?? [0], fyn = fgY?.nearest ?? [0]
        let ur = Int(uniformColor.r), ug = Int(uniformColor.g), ub = Int(uniformColor.b)
        let o = target.out

        backgroundPixels.withUnsafeBufferPointer { bp in
            foregroundPixels.withUnsafeBufferPointer { fp in
                alphaValues.withUnsafeBufferPointer { ap in
                    indexValues.withUnsafeBufferPointer { ip in
                        gamma.withUnsafeBufferPointer { gt in
                            flatPalette.withUnsafeBufferPointer { pal in
                                for v in 0..<height {
                                    let y0 = hasBackground ? Int(byl[v]) * backgroundWidth : 0
                                    let y1 = hasBackground ? Int(byu[v]) * backgroundWidth : 0
                                    let wy = hasBackground ? Int(byw[v]) : 0
                                    let wy0 = 256 - wy
                                    let fy = hasForeground ? Int(fyn[v]) * foregroundWidth : 0
                                    let rowBase = v * width
                                    let (destBase, destStep) = target.row(v)
                                    for u in 0..<width {
                                        let index = rowBase + u
                                        var r = 255, g = 255, b = 255
                                        if hasBackground {
                                            let x0 = Int(bxl[u]), x1 = Int(bxu[u]), wx = Int(bxw[u])
                                            let wx0 = 256 - wx
                                            if backgroundGray {
                                                let top = Int(bp[y0 + x0]) * wx0 + Int(bp[y0 + x1]) * wx
                                                let bottom = Int(bp[y1 + x0]) * wx0 + Int(bp[y1 + x1]) * wx
                                                let value = Int(gt[(top * wy0 + bottom * wy + 32768) >> 16])
                                                r = value; g = value; b = value
                                            } else {
                                                let i00 = (y0 + x0) * 3, i01 = (y0 + x1) * 3, i10 = (y1 + x0) * 3, i11 = (y1 + x1) * 3
                                                r = Int(gt[((Int(bp[i00]) * wx0 + Int(bp[i01]) * wx) * wy0 + (Int(bp[i10]) * wx0 + Int(bp[i11]) * wx) * wy + 32768) >> 16])
                                                g = Int(gt[((Int(bp[i00 + 1]) * wx0 + Int(bp[i01 + 1]) * wx) * wy0 + (Int(bp[i10 + 1]) * wx0 + Int(bp[i11 + 1]) * wx) * wy + 32768) >> 16])
                                                b = Int(gt[((Int(bp[i00 + 2]) * wx0 + Int(bp[i01 + 2]) * wx) * wy0 + (Int(bp[i10 + 2]) * wx0 + Int(bp[i11 + 2]) * wx) * wy + 32768) >> 16])
                                            }
                                        }
                                        let a = hasAlpha ? Int(ap[index]) : 0
                                        if a > 0 {
                                            var fr = ur, fg = ug, fb = ub
                                            if hasIndices {
                                                let ci = min(Int(ip[index]), paletteCount - 1) * 3
                                                fr = pal[ci]; fg = pal[ci + 1]; fb = pal[ci + 2]
                                            } else if hasForeground {
                                                let sx = Int(fxn[u])
                                                if foregroundGray {
                                                    let value = Int(gt[Int(fp[fy + sx])])
                                                    fr = value; fg = value; fb = value
                                                } else {
                                                    let i = (fy + sx) * 3
                                                    fr = Int(gt[Int(fp[i])]); fg = Int(gt[Int(fp[i + 1])]); fb = Int(gt[Int(fp[i + 2])])
                                                }
                                            }
                                            if a >= 255 {
                                                r = fr; g = fg; b = fb
                                            } else {
                                                r -= ((r - fr) * a + 127) / 255
                                                g -= ((g - fg) * a + 127) / 255
                                                b -= ((b - fb) * a + 127) / 255
                                            }
                                        }
                                        let dest = destBase + u * destStep
                                        if gray {
                                            o[dest] = UInt8(clamping: (r * 77 + g * 151 + b * 28 + 128) >> 8)
                                        } else {
                                            let p = dest * 4
                                            o[p] = UInt8(clamping: r)
                                            o[p + 1] = UInt8(clamping: g)
                                            o[p + 2] = UInt8(clamping: b)
                                            o[p + 3] = 255
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func reduction(_ width: Int, _ height: Int, _ sourceWidth: Int, _ sourceHeight: Int) -> Int? {
        for red in 1...16 where (width + red - 1) / red == sourceWidth && (height + red - 1) / red == sourceHeight {
            return red
        }
        return nil
    }

    private static func powerOfTwo(atMost value: Double) -> Int {
        var result = 1
        while result < 16 && Double(result * 2) <= value + 1e-9 {
            result *= 2
        }
        return result
    }

    private static func makeLayer(raster: DjVuRaster, red: Int?, subsample: Int, pageWidth: Int, pageHeight: Int) -> Layer? {
        guard raster.width > 0, raster.height > 0 else { return nil }
        if let red {
            let unit = Double(red * subsample)
            return Layer(raster: raster, unitX: unit, unitY: unit, anchoredBottom: true)
        }
        let unitX = Double(pageWidth) / Double(raster.width)
        let unitY = Double(pageHeight) / Double(raster.height)
        return Layer(raster: raster, unitX: unitX, unitY: unitY, anchoredBottom: false)
    }

    private static func axis(count: Int, pageLength: Int, sourceLength: Int, unit: Double, flip: Bool, anchoredBottom: Bool) -> Axis {
        var lower = [Int32](repeating: 0, count: count)
        var upper = [Int32](repeating: 0, count: count)
        var weight = [Int32](repeating: 0, count: count)
        var nearest = [Int32](repeating: 0, count: count)
        let last = Double(max(0, sourceLength - 1))
        for i in 0..<count {
            let center = (Double(i) + 0.5) * Double(pageLength) / Double(count)
            var position: Double
            var cell: Double
            if flip && anchoredBottom {
                let fromBottom = Double(pageLength) - center
                position = last - (fromBottom / unit - 0.5)
                cell = last - floor(fromBottom / unit)
            } else {
                position = center / unit - 0.5
                cell = floor(center / unit)
            }
            if !position.isFinite { position = 0 }
            if !cell.isFinite { cell = 0 }
            position = max(0, min(last, position))
            let base = floor(position)
            lower[i] = Int32(base)
            upper[i] = Int32(min(last, base + 1))
            weight[i] = Int32(((position - base) * 256).rounded())
            nearest[i] = Int32(max(0, min(last, cell)))
        }
        return Axis(lower: lower, upper: upper, weight: weight, nearest: nearest)
    }

    private static func coverage<I: FixedWidthInteger & UnsignedInteger>(mask: DjVuJB2Image, width: Int, height: Int, indices: [UInt16]?, indexType: I.Type) -> ([UInt8], [I]?) {
        let maskWidth = mask.width
        let maskHeight = mask.height
        guard maskWidth > 0, maskHeight > 0, width > 0, height > 0 else {
            return ([UInt8](repeating: 0, count: width * height), nil)
        }
        if maskWidth == width && maskHeight == height {
            return rasterize(mask: mask, indices: indices, indexType: I.self)
        }
        if width < maskWidth && height < maskHeight {
            return binned(mask: mask, width: width, height: height, indices: indices, indexType: I.self)
        }
        let (fullAlpha, fullColors) = rasterize(mask: mask, indices: indices, indexType: I.self)
        var alpha = [UInt8](repeating: 0, count: width * height)
        var colors: [I]? = fullColors == nil ? nil : [I](repeating: 0, count: width * height)
        for v in 0..<height {
            let y0 = v * maskHeight / height
            let y1 = max(y0 + 1, min(maskHeight, (v + 1) * maskHeight / height))
            for u in 0..<width {
                let x0 = u * maskWidth / width
                let x1 = max(x0 + 1, min(maskWidth, (u + 1) * maskWidth / width))
                var covered = 0
                var color: I = 0
                for y in y0..<y1 {
                    let base = y * maskWidth
                    for x in x0..<x1 where fullAlpha[base + x] != 0 {
                        covered += 1
                        if let fullColors { color = fullColors[base + x] }
                    }
                }
                if covered > 0 {
                    let area = (y1 - y0) * (x1 - x0)
                    alpha[v * width + u] = UInt8(min(255, (covered * 255 + area / 2) / area))
                    colors?[v * width + u] = color
                }
            }
        }
        return (alpha, colors)
    }

    private static func forEachBlit(_ mask: DjVuJB2Image, _ body: (_ shape: DjVuJB2Shape, _ top: Int, _ left: Int, _ rows: Range<Int>, _ columns: Range<Int>, _ blitIndex: Int) -> Void) {
        let maskWidth = mask.width
        let maskHeight = mask.height
        for (blitIndex, blit) in mask.blits.enumerated() {
            let shapeIndex = Int(blit.shape)
            guard shapeIndex >= 0 && shapeIndex < mask.shapes.count else { continue }
            let shape = mask.shapes[shapeIndex]
            let sw = shape.width
            let sh = shape.height
            guard sw > 0, sh > 0, shape.bits.count == sw * sh else { continue }
            let left = Int(blit.left)
            let top = maskHeight - Int(blit.bottom) - sh
            let rowStart = max(0, -top)
            let rowEnd = min(sh, maskHeight - top)
            let colStart = max(0, -left)
            let colEnd = min(sw, maskWidth - left)
            guard rowStart < rowEnd, colStart < colEnd else { continue }
            body(shape, top, left, rowStart..<rowEnd, colStart..<colEnd, blitIndex)
        }
    }

    private static func rasterize<I: FixedWidthInteger & UnsignedInteger>(mask: DjVuJB2Image, indices: [UInt16]?, indexType: I.Type) -> ([UInt8], [I]?) {
        let maskWidth = mask.width
        var alpha = [UInt8](repeating: 0, count: maskWidth * mask.height)
        let wantsColors = indices != nil
        var colors = [I](repeating: 0, count: wantsColors ? alpha.count : 0)
        let indexList = indices ?? []
        alpha.withUnsafeMutableBufferPointer { ap in
            colors.withUnsafeMutableBufferPointer { cp in
                forEachBlit(mask) { shape, top, left, rows, columns, blitIndex in
                    let colorIndex: I = blitIndex < indexList.count ? I(truncatingIfNeeded: indexList[blitIndex]) : 0
                    let sw = shape.width
                    shape.bits.withUnsafeBufferPointer { bits in
                        for r in rows {
                            let rowBase = (top + r) * maskWidth + left
                            let source = r * sw
                            for c in columns where bits[source + c] != 0 {
                                ap[rowBase + c] = 255
                                if wantsColors { cp[rowBase + c] = colorIndex }
                            }
                        }
                    }
                }
            }
        }
        return (alpha, wantsColors ? colors : nil)
    }

    private static func binned<I: FixedWidthInteger & UnsignedInteger>(mask: DjVuJB2Image, width: Int, height: Int, indices: [UInt16]?, indexType: I.Type) -> ([UInt8], [I]?) {
        let maskWidth = mask.width
        let maskHeight = mask.height
        var xbin = [Int32](repeating: 0, count: maskWidth)
        var ybin = [Int32](repeating: 0, count: maskHeight)
        var binWidth = [Int32](repeating: 0, count: width)
        var binHeight = [Int32](repeating: 0, count: height)
        for x in 0..<maskWidth {
            let bin = min(width - 1, x * width / maskWidth)
            xbin[x] = Int32(bin)
            binWidth[bin] += 1
        }
        for y in 0..<maskHeight {
            let bin = min(height - 1, y * height / maskHeight)
            ybin[y] = Int32(bin)
            binHeight[bin] += 1
        }
        let wantsColors = indices != nil
        var colors = [I](repeating: 0, count: wantsColors ? width * height : 0)
        var counts = [UInt16](repeating: 0, count: width * height)
        let indexList = indices ?? []
        xbin.withUnsafeBufferPointer { xb in
            ybin.withUnsafeBufferPointer { yb in
                counts.withUnsafeMutableBufferPointer { cp in
                    colors.withUnsafeMutableBufferPointer { colorPointer in
                        forEachBlit(mask) { shape, top, left, rows, columns, blitIndex in
                            let colorIndex: I = blitIndex < indexList.count ? I(truncatingIfNeeded: indexList[blitIndex]) : 0
                            let sw = shape.width
                            shape.bits.withUnsafeBufferPointer { bits in
                                for r in rows {
                                    let rowBase = Int(yb[top + r]) * width
                                    let source = r * sw
                                    for c in columns where bits[source + c] != 0 {
                                        let target = rowBase + Int(xb[left + c])
                                        let value = cp[target]
                                        if value < UInt16.max { cp[target] = value &+ 1 }
                                        if wantsColors { colorPointer[target] = colorIndex }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        var alpha = [UInt8](repeating: 0, count: width * height)
        for v in 0..<height {
            let bh = Int(binHeight[v])
            for u in 0..<width {
                let index = v * width + u
                let count = Int(counts[index])
                if count > 0 {
                    let area = max(1, Int(binWidth[u]) * bh)
                    alpha[index] = UInt8(min(255, (count * 255 + area / 2) / area))
                }
            }
        }
        return (alpha, wantsColors ? colors : nil)
    }

    private static func makeGammaTable(_ gamma: Double) -> [UInt8] {
        var correction = 2.2 / gamma
        correction = max(0.1, min(10, correction))
        guard abs(correction - 1) > 0.03 else { return [] }
        return (0..<256).map { i in
            let x = pow(Double(i) / 255.0, 1.0 / correction)
            return UInt8(max(0, min(255, (255.0 * x).rounded())))
        }
    }

    private static func makeImage(data: NSMutableData, width: Int, height: Int, gray: Bool) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        if gray {
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func decodeEncodedImage(_ bytes: [UInt8]) -> DjVuRaster? {
        guard !bytes.isEmpty,
              let source = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, width * height <= 64_000_000 else { return nil }
        if image.colorSpace?.model == .monochrome {
            var gray = [UInt8](repeating: 255, count: width * height)
            let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                    return false
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            return drawn ? DjVuRaster(width: width, height: height, isGray: true, pixels: gray) : nil
        }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var rgb = [UInt8](repeating: 0, count: width * height * 3)
        rgba.withUnsafeBufferPointer { src in
            rgb.withUnsafeMutableBufferPointer { dst in
                for i in 0..<(width * height) {
                    dst[3 * i] = src[4 * i]
                    dst[3 * i + 1] = src[4 * i + 1]
                    dst[3 * i + 2] = src[4 * i + 2]
                }
            }
        }
        return DjVuRaster(width: width, height: height, isGray: false, pixels: rgb)
    }
}
