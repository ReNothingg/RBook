import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum IntegrationContentTypes {
    static func type(for format: BookFormat) -> UTType {
        switch format {
        case .pdf: return .pdf
        case .epub: return .epub
        case .txt: return .plainText
        case .rtf: return .rtf
        case .html: return .html
        case .zip: return .zip
        case .markdown: return UTType("net.daringfireball.markdown") ?? .plainText
        case .docx: return UTType("org.openxmlformats.wordprocessingml.document") ?? .data
        case .doc: return UTType("com.microsoft.word.doc") ?? .data
        case .odt: return UTType("org.oasis-open.opendocument.text") ?? .data
        case .fb2: return UTType("com.renothingg.rbook.fb2") ?? UTType(filenameExtension: "fb2") ?? .xml
        case .mobi: return UTType("com.amazon.mobi") ?? UTType(filenameExtension: "mobi") ?? .data
        case .azw3: return UTType("com.amazon.azw3") ?? UTType(filenameExtension: "azw3") ?? .data
        case .djvu: return UTType("com.lizardtech.djvu") ?? UTType(filenameExtension: "djvu") ?? .data
        case .cbz: return UTType("com.renothingg.rbook.cbz") ?? UTType(filenameExtension: "cbz") ?? .zip
        case .cbr: return UTType("com.renothingg.rbook.cbr") ?? UTType(filenameExtension: "cbr") ?? .data
        case .chm: return UTType(filenameExtension: "chm") ?? .data
        }
    }

    static func fileExtension(for type: UTType?) -> String? {
        guard let type else { return nil }
        for format in BookFormat.allCases where Self.type(for: format) == type {
            return format.fileExtensions.first
        }
        if let ext = type.preferredFilenameExtension, BookFormat.detect(fileName: "file.\(ext)") != nil {
            return ext
        }
        for format in BookFormat.allCases where type.conforms(to: Self.type(for: format)) && Self.type(for: format) != .data {
            return format.fileExtensions.first
        }
        return nil
    }
}

nonisolated final class IntegrationThumbnailCache: @unchecked Sendable {
    static let shared = IntegrationThumbnailCache()

    private let cache = NSCache<NSString, NSData>()

    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 24 * 1024 * 1024
    }

    func data(forKey key: String) -> Data? {
        cache.object(forKey: key as NSString) as Data?
    }

    func store(_ data: Data, forKey key: String) {
        cache.setObject(data as NSData, forKey: key as NSString, cost: data.count)
    }
}

nonisolated enum IntegrationCoverThumbnail {
    static func data(for bookID: UUID, maxPixelSize: Int, useCache: Bool = true) -> Data? {
        let url = FileLocations.cover(for: bookID)
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let size = values.fileSize, size > 0 else { return nil }
        let stamp = Int((values.contentModificationDate ?? .distantPast).timeIntervalSince1970)
        let key = "\(bookID.uuidString)-\(maxPixelSize)-\(stamp)-\(size)"
        if useCache, let cached = IntegrationThumbnailCache.shared.data(forKey: key) {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let data = ImageDownscaler.jpegThumbnail(source: source, maxPixelSize: maxPixelSize, quality: 0.78) else { return nil }
        if useCache {
            IntegrationThumbnailCache.shared.store(data, forKey: key)
        }
        return data
    }

    static func modificationStamp(for bookID: UUID) -> Int {
        let url = FileLocations.cover(for: bookID)
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return 0 }
        let date = Int((values.contentModificationDate ?? .distantPast).timeIntervalSince1970)
        return date ^ (values.fileSize ?? 0)
    }

    @concurrent static func load(for bookID: UUID, maxPixelSize: Int) async -> Data? {
        data(for: bookID, maxPixelSize: maxPixelSize)
    }
}

nonisolated enum IntegrationBookText {
    static func percent(_ book: Book) -> Int {
        let value = book.progress.isFinite ? book.progress : 0
        return Int((min(max(value, 0), 1) * 100).rounded(.down))
    }

    static func progressText(_ book: Book) -> String {
        if book.status == .finished {
            return String(localized: "Finished")
        }
        let value = percent(book)
        if value == 0 && book.lastOpenedAt == nil {
            return String(localized: "Not started")
        }
        return String(localized: "\(value)% read")
    }

    static func description(_ book: Book) -> String {
        var parts: [String] = []
        if !book.authors.isEmpty { parts.append(book.displayAuthors) }
        if let series = book.series?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
            if let index = book.seriesIndex, index.isFinite, index > 0 {
                let number = index.rounded() == index ? String(Int(index)) : String(index)
                parts.append(String(localized: "\(series), book \(number)"))
            } else {
                parts.append(series)
            }
        }
        parts.append(book.format.displayName)
        parts.append(progressText(book))
        return parts.joined(separator: " · ")
    }

    static func subtitle(_ book: Book) -> String {
        let progress = progressText(book)
        if book.authors.isEmpty {
            return "\(book.format.displayName) · \(progress)"
        }
        return "\(book.displayAuthors) · \(progress)"
    }

    static func keywords(_ book: Book) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        func add(_ value: String?) {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            guard !seen.contains(key) else { return }
            seen.insert(key)
            result.append(trimmed)
        }
        add(book.series)
        for genre in book.genres { add(genre) }
        add(book.format.displayName)
        for ext in book.format.fileExtensions { add(ext) }
        for author in book.authors { add(author) }
        add(book.publisher)
        add(book.year)
        add(String(localized: "Book"))
        return Array(result.prefix(40))
    }
}
