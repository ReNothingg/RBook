import UIKit
import ImageIO

nonisolated enum ImagePagesTreatment: Hashable, Sendable {
    case original
    case multiply(UInt32)
    case invert(foreground: UInt32, background: UInt32)

    var cacheKey: String {
        switch self {
        case .original: "o"
        case .multiply(let rgb): "m\(rgb)"
        case .invert(let fg, let bg): "i\(fg)-\(bg)"
        }
    }

    static func rgb(hex: String) -> UInt32 {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard let value = UInt32(s.prefix(6), radix: 16) else { return 0xFFFFFF }
        return value
    }

    static func cgColor(rgb: UInt32) -> CGColor {
        let r = CGFloat((rgb >> 16) & 0xFF) / 255
        let g = CGFloat((rgb >> 8) & 0xFF) / 255
        let b = CGFloat(rgb & 0xFF) / 255
        return CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}

nonisolated struct ImagePagesStyle: Hashable, Sendable {
    var scheme: ReaderColorScheme
    var invertInDark: Bool

    init(settings: FixedLayoutSettings) {
        scheme = settings.colorScheme
        invertInDark = settings.invertImagesInNight
    }

    var treatment: ImagePagesTreatment {
        switch scheme {
        case .day:
            return .original
        case .sepia:
            return .multiply(ImagePagesTreatment.rgb(hex: scheme.backgroundHex))
        case .dusk, .night, .console:
            guard invertInDark else { return .original }
            return .invert(foreground: ImagePagesTreatment.rgb(hex: scheme.textHex), background: ImagePagesTreatment.rgb(hex: scheme.backgroundHex))
        }
    }

    var pageAlpha: CGFloat {
        guard scheme.isDark, !invertInDark else { return 1 }
        switch scheme {
        case .dusk: return 0.84
        case .night: return 0.7
        case .console: return 0.74
        default: return 1
        }
    }

    var isInvertingPages: Bool { scheme.isDark && invertInDark }

    var inkInterfaceStyle: UIUserInterfaceStyle { isInvertingPages ? .dark : .light }

    var backgroundColor: UIColor { UIColor(cgColor: ImagePagesTreatment.cgColor(rgb: ImagePagesTreatment.rgb(hex: scheme.backgroundHex))) }

    var placeholderColor: UIColor {
        switch scheme {
        case .day: UIColor(white: 0.95, alpha: 1)
        case .sepia: UIColor(red: 0.91, green: 0.87, blue: 0.78, alpha: 1)
        case .dusk: UIColor(white: 0.22, alpha: 1)
        case .night: UIColor(white: 0.08, alpha: 1)
        case .console: UIColor(red: 0.06, green: 0.09, blue: 0.06, alpha: 1)
        }
    }

    var separatorColor: UIColor {
        switch scheme {
        case .day: UIColor(white: 0, alpha: 0.12)
        case .sepia: UIColor(red: 0.36, green: 0.27, blue: 0.21, alpha: 0.18)
        case .dusk, .night, .console: UIColor(white: 1, alpha: 0.12)
        }
    }

    var spinnerColor: UIColor {
        scheme.isDark ? UIColor(white: 0.75, alpha: 1) : UIColor(white: 0.35, alpha: 1)
    }
}

@MainActor
final class ImagePagesGeometry {
    let pageCount: Int
    private(set) var sizes: [CGSize]
    private(set) var naturalLongSides: [Int]
    private(set) var crops: [CGRect?]
    var cropEnabled: Bool
    private(set) var estimatedAspect: CGFloat = 1.414
    private var aspectSum: CGFloat = 0
    private var aspectCount: CGFloat = 0
    private(set) var version = 0

    static let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    init(pageCount: Int, cropEnabled: Bool) {
        self.pageCount = pageCount
        self.cropEnabled = cropEnabled
        sizes = Array(repeating: .zero, count: pageCount)
        naturalLongSides = Array(repeating: 0, count: pageCount)
        crops = Array(repeating: nil, count: pageCount)
    }

    func contains(_ index: Int) -> Bool { index >= 0 && index < pageCount }

    func hasKnownSize(_ index: Int) -> Bool {
        contains(index) && sizes[index].width > 0 && sizes[index].height > 0
    }

    func fullAspect(_ index: Int) -> CGFloat {
        guard hasKnownSize(index) else { return estimatedAspect }
        let s = sizes[index]
        return s.height / s.width
    }

    func sourceRect(_ index: Int) -> CGRect {
        guard cropEnabled, contains(index), let crop = crops[index] else { return Self.unitRect }
        return crop
    }

    func displayAspect(_ index: Int) -> CGFloat {
        let source = sourceRect(index)
        let value = fullAspect(index) * source.height / max(source.width, 0.01)
        return min(max(value, 0.02), 60)
    }

    func isWide(_ index: Int) -> Bool {
        guard hasKnownSize(index) else { return false }
        return sizes[index].width > sizes[index].height * 1.1
    }

    func naturalLongSide(_ index: Int) -> Int? {
        guard contains(index), naturalLongSides[index] > 0 else { return nil }
        return naturalLongSides[index]
    }

    func needsCrop(_ index: Int) -> Bool {
        cropEnabled && contains(index) && crops[index] == nil
    }

    @discardableResult
    func setSize(_ size: CGSize, for index: Int, isNatural: Bool) -> Bool {
        guard contains(index), size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              let longSide = Int(exactly: max(size.width, size.height).rounded()) else { return false }
        if isNatural {
            naturalLongSides[index] = longSide
        }
        let old = sizes[index]
        let newAspect = size.height / size.width
        if old.width > 0, old.height > 0 {
            let oldAspect = old.height / old.width
            if abs(oldAspect - newAspect) / oldAspect < 0.004 {
                if isNatural || size.width > old.width { sizes[index] = size }
                return false
            }
        } else {
            aspectSum += min(max(newAspect, 0.25), 4)
            aspectCount += 1
            estimatedAspect = aspectSum / aspectCount
        }
        sizes[index] = size
        version += 1
        return true
    }

    @discardableResult
    func setCrop(_ rect: CGRect, for index: Int) -> Bool {
        guard contains(index) else { return false }
        let clean = rect.standardized.intersection(Self.unitRect)
        let value = clean.isNull || clean.width < 0.05 || clean.height < 0.05 ? Self.unitRect : clean
        if let existing = crops[index], existing == value { return false }
        crops[index] = value
        guard cropEnabled else { return false }
        version += 1
        return true
    }

    func setCropEnabled(_ enabled: Bool) -> Bool {
        guard cropEnabled != enabled else { return false }
        cropEnabled = enabled
        version += 1
        return true
    }

    func knownCrops() -> [Int: CGRect] {
        var result: [Int: CGRect] = [:]
        for (i, crop) in crops.enumerated() {
            if let crop { result[i] = crop }
        }
        return result
    }

    func restoreCrops(_ stored: [Int: CGRect]) {
        for (index, rect) in stored where contains(index) {
            crops[index] = rect
        }
        version += 1
    }
}

nonisolated enum ImagePagesSpreads {
    static func make(pageCount: Int, twoUp: Bool, skipCover: Bool, wide: [Bool]) -> [[Int]] {
        guard pageCount > 0 else { return [] }
        func isWide(_ i: Int) -> Bool { i >= 0 && i < wide.count && wide[i] }
        guard twoUp else { return (0..<pageCount).map { [$0] } }
        var result: [[Int]] = []
        var i = 0
        if skipCover {
            result.append([0])
            i = 1
        }
        while i < pageCount {
            if isWide(i) || i + 1 >= pageCount || isWide(i + 1) {
                result.append([i])
                i += 1
            } else {
                result.append([i, i + 1])
                i += 2
            }
        }
        return result
    }
}

nonisolated struct ImagePagesDecodeOutput: Sendable {
    var image: CGImage?
    var sourceSize: CGSize
    var isNatural: Bool
    var crop: CGRect?
}

nonisolated enum ImagePagesRaster {
    static let colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    static func decode(loader: any ImagePageLoader, index: Int, longSide: Int, treatment: ImagePagesTreatment, computeCrop: Bool) -> ImagePagesDecodeOutput {
        let empty = ImagePagesDecodeOutput(image: nil, sourceSize: .zero, isNatural: false, crop: nil)
        guard index >= 0, index < loader.pageCount, longSide > 0 else { return empty }
        guard let source = loader.image(at: index, maxPixelSize: CGFloat(longSide)) else { return empty }
        let sw = source.width
        let sh = source.height
        guard sw > 0, sh > 0 else { return empty }
        let sourceLong = max(sw, sh)
        let isNatural = sourceLong < longSide
        let scale = sourceLong > longSide ? CGFloat(longSide) / CGFloat(sourceLong) : 1
        let w = max(1, Int((CGFloat(sw) * scale).rounded()))
        let h = max(1, Int((CGFloat(sh) * scale).rounded()))
        let crop = computeCrop ? ImagePagesCropDetector.detect(in: source) : nil
        let image = render(source, width: w, height: h, treatment: treatment)
        return ImagePagesDecodeOutput(image: image, sourceSize: CGSize(width: sw, height: sh), isNatural: isNatural, crop: crop)
    }

    static func render(_ source: CGImage, width: Int, height: Int, treatment: ImagePagesTreatment) -> CGImage? {
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: info) else {
            return nil
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(source, in: rect)
        switch treatment {
        case .original:
            break
        case .multiply(let rgb):
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(ImagePagesTreatment.cgColor(rgb: rgb))
            ctx.fill(rect)
        case .invert(let fg, let bg):
            ctx.setBlendMode(.difference)
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(rect)
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(ImagePagesTreatment.cgColor(rgb: fg))
            ctx.fill(rect)
            ctx.setBlendMode(.lighten)
            ctx.setFillColor(ImagePagesTreatment.cgColor(rgb: bg))
            ctx.fill(rect)
        }
        return ctx.makeImage()
    }

    static func thumbnail(loader: any ImagePageLoader, index: Int, maxPixel: Int) -> CGImage? {
        guard index >= 0, index < loader.pageCount, maxPixel > 0 else { return nil }
        guard let source = loader.image(at: index, maxPixelSize: CGFloat(maxPixel)) else { return nil }
        let long = max(source.width, source.height)
        guard long > 0 else { return nil }
        let scale = long > maxPixel ? CGFloat(maxPixel) / CGFloat(long) : 1
        let w = max(1, Int((CGFloat(source.width) * scale).rounded()))
        let h = max(1, Int((CGFloat(source.height) * scale).rounded()))
        return render(source, width: w, height: h, treatment: .original)
    }
}

nonisolated enum ImagePagesCropDetector {
    static func detect(in image: CGImage) -> CGRect {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let sw = image.width
        let sh = image.height
        guard sw > 16, sh > 16 else { return unit }
        let target: CGFloat = 240
        let scale = min(1, target / CGFloat(max(sw, sh)))
        let w = max(16, Int(CGFloat(sw) * scale))
        let h = max(16, Int(CGFloat(sh) * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            return unit
        }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: rect)
        guard let raw = ctx.data else { return unit }
        let bpr = ctx.bytesPerRow
        let px = raw.bindMemory(to: UInt8.self, capacity: bpr * h)

        var border: [Int] = []
        border.reserveCapacity(2 * (w + h))
        for x in 0..<w {
            border.append(Int(px[x]))
            border.append(Int(px[(h - 1) * bpr + x]))
        }
        for y in 0..<h {
            border.append(Int(px[y * bpr]))
            border.append(Int(px[y * bpr + w - 1]))
        }
        border.sort()
        let background = border[border.count / 2]
        let tolerance = 34
        let uniformCount = border.reduce(0) { $0 + (abs($1 - background) <= tolerance ? 1 : 0) }
        guard Double(uniformCount) / Double(border.count) >= 0.6 else { return unit }

        func differs(_ value: UInt8) -> Bool { abs(Int(value) - background) > tolerance }

        let rowThreshold = max(2, w / 110)
        var top = -1
        var bottom = -1
        for y in 0..<h {
            var count = 0
            let base = y * bpr
            for x in 0..<w where differs(px[base + x]) {
                count += 1
                if count >= rowThreshold { break }
            }
            if count >= rowThreshold {
                if top < 0 { top = y }
                bottom = y
            }
        }
        guard top >= 0, bottom >= top else { return unit }

        let columnThreshold = max(2, (bottom - top + 1) / 110)
        var left = -1
        var right = -1
        for x in 0..<w {
            var count = 0
            for y in top...bottom where differs(px[y * bpr + x]) {
                count += 1
                if count >= columnThreshold { break }
            }
            if count >= columnThreshold {
                if left < 0 { left = x }
                right = x
            }
        }
        guard left >= 0, right >= left else { return unit }

        let padX = max(1, Int((Double(w) * 0.015).rounded()))
        let padY = max(1, Int((Double(h) * 0.015).rounded()))
        let x0 = max(0, left - padX)
        let x1 = min(w, right + 1 + padX)
        let y0 = max(0, top - padY)
        let y1 = min(h, bottom + 1 + padY)
        let result = CGRect(x: CGFloat(x0) / CGFloat(w), y: CGFloat(y0) / CGFloat(h), width: CGFloat(x1 - x0) / CGFloat(w), height: CGFloat(y1 - y0) / CGFloat(h))
        if result.width * result.height > 0.965 || result.width < 0.25 || result.height < 0.25 {
            return unit
        }
        return result
    }
}

nonisolated enum ImagePagesCropStore {
    static func url(bookID: UUID, fingerprint: String) -> URL {
        let dir = FileLocations.cache.appendingPathComponent("ImagePageCrops", isDirectory: true)
        FileLocations.ensureDirectory(dir)
        let safe = fingerprint.isEmpty ? "nofp" : String(fingerprint.prefix(40)).replacingOccurrences(of: "/", with: "_")
        return dir.appendingPathComponent("\(bookID.uuidString)-\(safe).json")
    }

    @concurrent static func load(from url: URL) async -> [Int: CGRect] {
        guard let data = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return [:] }
        var result: [Int: CGRect] = [:]
        for (key, values) in raw {
            guard let index = Int(key), values.count == 4 else { continue }
            let rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            guard rect.width > 0, rect.height > 0, rect.minX >= 0, rect.minY >= 0, rect.maxX <= 1.0001, rect.maxY <= 1.0001 else { continue }
            result[index] = rect
        }
        return result
    }

    static func save(_ crops: [Int: CGRect], to url: URL) {
        var raw: [String: [Double]] = [:]
        for (index, rect) in crops {
            raw[String(index)] = [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
