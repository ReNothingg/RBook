import UIKit
import PencilKit
import ImageIO

nonisolated enum ImagePagesExporter {
    static func exportDirectory() -> URL {
        let url = FileLocations.cache.appendingPathComponent("Exports", isDirectory: true)
        FileLocations.ensureDirectory(url)
        return url
    }

    static func sanitizedFileName(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:").union(.newlines).union(.controlCharacters)
        let cleaned = title.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? String(localized: "Document") : String(cleaned.prefix(120))
        let name = String(localized: "\(base) (annotated)")
        return "\(name).pdf"
    }

    @concurrent static func export(loader: any ImagePageLoader, title: String, author: String, bookID: UUID, liveDrawings: [Int: PKDrawing], drawingPages: Set<Int>) async -> URL? {
        let pageCount = loader.pageCount
        guard pageCount > 0 else { return nil }
        let url = exportDirectory().appendingPathComponent(sanitizedFileName(title))
        try? FileManager.default.removeItem(at: url)
        var info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "RBook"]
        if !author.isEmpty { info[kCGPDFContextAuthor] = author }
        guard let context = CGContext(url as CFURL, mediaBox: nil, info as CFDictionary) else { return nil }
        var succeeded = true
        for index in 0..<pageCount {
            if Task.isCancelled {
                succeeded = false
                break
            }
            let image = pageImage(loader: loader, index: index)
            let pixelSize = image.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1240, height: 1754)
            let aspect = pixelSize.height / max(pixelSize.width, 1)
            let longSide: CGFloat = 842
            let mediaSize = aspect >= 1 ? CGSize(width: (longSide / aspect).rounded(), height: longSide) : CGSize(width: longSide, height: (longSide * aspect).rounded())
            var mediaBox = CGRect(origin: .zero, size: mediaSize)
            context.beginPage(mediaBox: &mediaBox)
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(mediaBox)
            if let image {
                context.interpolationQuality = .high
                context.draw(image, in: mediaBox)
            }
            var drawing = liveDrawings[index]
            if drawing == nil && drawingPages.contains(index) {
                drawing = readDrawing(bookID: bookID, page: index)
            }
            if let drawing, !drawing.strokes.isEmpty {
                let canvasWidth: CGFloat = 1000
                let source = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasWidth * aspect)
                let inkSize = CGSize(width: (mediaSize.width * 3).rounded(), height: (mediaSize.height * 3).rounded())
                if let ink = await inkImage(drawing, source: source, pixelSize: inkSize) {
                    context.draw(ink, in: mediaBox)
                }
            }
            context.endPage()
        }
        context.closePDF()
        guard succeeded else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    private static func pageImage(loader: any ImagePageLoader, index: Int) -> CGImage? {
        autoreleasepool {
            guard let decoded = ImagePagesRaster.thumbnail(loader: loader, index: index, maxPixel: 2200) else { return nil }
            guard let jpeg = ImageDownscaler.jpegData(from: decoded, quality: 0.86),
                  let provider = CGDataProvider(data: jpeg as CFData),
                  let compressed = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
                return decoded
            }
            return compressed
        }
    }

    private static func inkImage(_ drawing: PKDrawing, source: CGRect, pixelSize: CGSize) async -> CGImage? {
        let width = Int(pixelSize.width)
        let height = Int(pixelSize.height)
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: ImagePagesRaster.colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.clear(rect)
        await drawing.draw(in: ctx, frame: rect, from: source, darkUserInterfaceStyle: false)
        return ctx.makeImage()
    }

    private static func readDrawing(bookID: UUID, page: Int) -> PKDrawing? {
        let url = FileLocations.pageDrawingURL(bookID: bookID, pageIndex: page)
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return try? PKDrawing(data: data)
    }
}
