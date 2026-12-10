import Foundation
import CoreGraphics

nonisolated enum DjVuParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.djvu]
    static let coverPixelSize: CGFloat = 900

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        let document = try DjVuDocument.open(url: url)
        var metadata = documentMetadata(document)
        if document.pageCount > 0, let cover = DjVuRenderer.render(document: document, pageIndex: 0, maxPixelSize: coverPixelSize) {
            metadata.coverImageData = ImageDownscaler.jpegData(from: cover)
        }
        return metadata
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        let document = try DjVuDocument.open(url: url)
        guard document.pageCount > 0 else {
            throw DocumentError.corrupted(String(localized: "The document has no pages."))
        }
        let metadata = documentMetadata(document)
        let loader = DjVuPageLoader(document: document)
        return .imagePages(ImagePageDocument(metadata: metadata, loader: loader, toc: document.tableOfContents()))
    }

    static func documentMetadata(_ document: DjVuDocument) -> BookMetadata {
        var metadata = BookMetadata()
        DjVuAnnotations.apply(document.metadataDictionary(), to: &metadata)
        metadata.pageCount = document.pageCount
        return metadata
    }
}

nonisolated final class DjVuPageLoader: ImagePageLoader, @unchecked Sendable {
    let document: DjVuDocument
    private let textCache = NSCache<NSNumber, NSString>()

    init(document: DjVuDocument) {
        self.document = document
        textCache.totalCostLimit = 8 * 1024 * 1024
    }

    convenience init(url: URL) throws {
        self.init(document: try DjVuDocument.open(url: url))
    }

    var pageCount: Int { document.pageCount }

    func pageSize(at index: Int) -> CGSize? {
        guard index >= 0 && index < document.pageCount else { return nil }
        return document.info(forPage: index)?.displaySize
    }

    func image(at index: Int, maxPixelSize: CGFloat) -> CGImage? {
        guard index >= 0 && index < document.pageCount else { return nil }
        return DjVuRenderer.render(document: document, pageIndex: index, maxPixelSize: maxPixelSize)
    }

    func text(at index: Int) -> String? {
        guard index >= 0 && index < document.pageCount else { return nil }
        if let cached = textCache.object(forKey: NSNumber(value: index)) { return cached as String }
        let text = DjVuRenderer.hiddenText(document: document, pageIndex: index)
        let cached = text ?? ""
        textCache.setObject(cached as NSString, forKey: NSNumber(value: index), cost: cached.utf16.count * 2)
        return text
    }

    func trimMemory() {
        textCache.removeAllObjects()
        document.purgeDecodedPages()
    }

    func pageLabel(at index: Int) -> String? {
        document.pageTitle(at: index)
    }
}
