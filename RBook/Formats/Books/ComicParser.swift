import Foundation
import CoreGraphics
import ImageIO

nonisolated protocol BooksComicPageSource: Sendable {
    var pageNames: [String] { get }
    func pageData(at index: Int) -> Data?
    func pagePrefix(at index: Int, maxLength: Int) -> Data?
}

nonisolated final class BooksZipComicSource: BooksComicPageSource, @unchecked Sendable {
    let archive: ZipArchive
    let pages: [ZipArchive.Entry]

    init(archive: ZipArchive, pages: [ZipArchive.Entry]) {
        self.archive = archive
        self.pages = pages
    }

    var pageNames: [String] { pages.map(\.path) }

    func pageData(at index: Int) -> Data? {
        guard pages.indices.contains(index) else { return nil }
        return try? archive.extract(pages[index])
    }

    func pagePrefix(at index: Int, maxLength: Int) -> Data? {
        guard pages.indices.contains(index) else { return nil }
        let entry = pages[index]
        guard entry.method == 0, !entry.isEncrypted else { return nil }
        let data = archive.data
        guard entry.localHeaderOffset < UInt64(data.count) else { return nil }
        let base = Int(entry.localHeaderOffset)
        guard base + 30 <= data.count, readUInt32(data, base) == 0x04034b50 else { return nil }
        let nameLength = Int(readUInt16(data, base + 26))
        let extraLength = Int(readUInt16(data, base + 28))
        let start = base + 30 + nameLength + extraLength
        let end = min(start + min(Int(clamping: entry.compressedSize), maxLength), data.count)
        guard start < end else { return nil }
        return data.subdata(in: (data.startIndex + start)..<(data.startIndex + end))
    }
}

nonisolated final class BooksRARComicSource: BooksComicPageSource, @unchecked Sendable {
    let archive: BooksRARArchive
    let pages: [BooksRAREntry]

    init(archive: BooksRARArchive, pages: [BooksRAREntry]) {
        self.archive = archive
        self.pages = pages
    }

    var pageNames: [String] { pages.map(\.path) }

    func pageData(at index: Int) -> Data? {
        guard pages.indices.contains(index) else { return nil }
        return archive.entryData(pages[index])
    }

    func pagePrefix(at index: Int, maxLength: Int) -> Data? {
        guard pages.indices.contains(index) else { return nil }
        return archive.entryPrefix(pages[index], maxLength: maxLength)
    }
}

nonisolated final class BooksComicPageLoader: ImagePageLoader, @unchecked Sendable {
    let source: any BooksComicPageSource
    private let count: Int
    private let lock = NSLock()
    private var sizes: [Int: CGSize]

    init(source: any BooksComicPageSource, knownSizes: [Int: CGSize] = [:]) {
        self.source = source
        self.count = source.pageNames.count
        self.sizes = knownSizes
    }

    var pageCount: Int { count }

    func pageSize(at index: Int) -> CGSize? {
        guard index >= 0, index < count else { return nil }
        lock.lock()
        let cached = sizes[index]
        lock.unlock()
        if let cached { return cached }
        var size: CGSize?
        if let prefix = source.pagePrefix(at: index, maxLength: 262_144) {
            size = BooksComicPageLoader.imageSize(prefix, final: false)
        }
        if size == nil, let full = source.pageData(at: index) {
            size = BooksComicPageLoader.imageSize(full, final: true)
        }
        if let size {
            lock.lock()
            sizes[index] = size
            lock.unlock()
        }
        return size
    }

    func image(at index: Int, maxPixelSize: CGFloat) -> CGImage? {
        guard index >= 0, index < count, let data = source.pageData(at: index) else { return nil }
        return BooksComicPageLoader.decode(data, maxPixelSize: maxPixelSize)
    }

    static func decode(_ data: Data, maxPixelSize: CGFloat) -> CGImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, sourceOptions), CGImageSourceGetCount(imageSource) > 0 else { return nil }
        var limit = 0
        if maxPixelSize.isFinite && maxPixelSize >= 1 {
            limit = Int(min(maxPixelSize, 32_768).rounded(.up))
        }
        if limit == 0 {
            if let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
               let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
               let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue {
                limit = max(w, h)
            } else {
                limit = 4096
            }
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(limit, 1)
        ]
        return CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary)
    }

    static func imageSize(_ data: Data, final: Bool) -> CGSize? {
        let imageSource: CGImageSource
        if final {
            guard let s = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            imageSource = s
        } else {
            let s = CGImageSourceCreateIncremental([kCGImageSourceShouldCache: false] as CFDictionary)
            CGImageSourceUpdateData(s, data as CFData, false)
            imageSource = s
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation >= 5 && orientation <= 8 { return CGSize(width: h, height: w) }
        return CGSize(width: w, height: h)
    }
}

nonisolated struct BooksComicInfo: Sendable {
    var title: String?
    var series: String?
    var number: String?
    var volume: String?
    var authors: [String] = []
    var summary: String?
    var publisher: String?
    var year: String?
    var language: String?
    var genres: [String] = []
    var identifier: String?
    var isRightToLeft = false
    var frontCoverIndex: Int?
    var bookmarks: [(index: Int, title: String)] = []
    var deletedPages = Set<Int>()
    var knownSizes: [Int: CGSize] = [:]

    init() {}

    init?(data: Data) {
        guard let root = BooksXML.parse(data) else { return nil }
        func value(_ name: String) -> String? { BooksText.nonEmpty(root.child(name)?.text) }
        title = value("title")
        series = value("series")
        number = value("number")
        volume = value("volume")
        var people: [String] = []
        if let writer = value("writer") { people += BooksText.splitList(writer, separators: [",", ";"]) }
        authors = BooksText.uniqueOrdered(people)
        summary = value("summary").map { HTMLTextExtractor.plainText(fromHTML: $0) }
        publisher = value("publisher")
        year = BooksText.year(from: value("year"))
        language = value("languageiso")
        if let genre = value("genre") { genres = BooksText.uniqueOrdered(BooksText.splitList(genre)) }
        if let tags = value("tags") { genres = BooksText.uniqueOrdered(genres + BooksText.splitList(tags)) }
        identifier = value("gtin").flatMap { BooksText.normalizedISBN($0) ?? $0 }
        isRightToLeft = (value("manga") ?? "").lowercased() == "yesandrighttoleft"
        for page in root.child("pages")?.children(named: "page") ?? [] {
            guard let indexString = page.attr("Image"), let index = Int(indexString.trimmingCharacters(in: .whitespaces)), index >= 0 else { continue }
            let type = (page.attr("Type") ?? "").lowercased()
            if type == "frontcover" && frontCoverIndex == nil { frontCoverIndex = index }
            if type == "deleted" { deletedPages.insert(index) }
            if let bookmark = BooksText.nonEmpty(page.attr("Bookmark")) { bookmarks.append((index, bookmark)) }
            if let w = BooksText.number(from: page.attr("ImageWidth")), let h = BooksText.number(from: page.attr("ImageHeight")), w > 0, h > 0 {
                knownSizes[index] = CGSize(width: w, height: h)
            }
        }
    }

    var composedTitle: String? {
        if let series {
            var t = series
            if let number { t = "\(series) #\(number)" } else if let volume { t = "\(series), Vol. \(volume)" }
            if let title, title.lowercased() != series.lowercased() { t = "\(t): \(title)" }
            return t
        }
        return title
    }

    func apply(to metadata: inout BookMetadata) {
        metadata.title = composedTitle ?? metadata.title
        if !authors.isEmpty { metadata.authors = authors }
        metadata.series = series
        metadata.seriesIndex = series == nil ? nil : (BooksText.number(from: number) ?? BooksText.number(from: volume))
        metadata.summary = summary.flatMap { $0.isEmpty ? nil : $0 }
        metadata.publisher = publisher
        metadata.year = year
        metadata.language = language
        metadata.genres = genres
        metadata.identifier = identifier
    }
}

nonisolated struct BooksComicBook {
    let source: any BooksComicPageSource
    let info: BooksComicInfo
    let pageNames: [String]
    let knownSizes: [Int: CGSize]

    var metadata: BookMetadata {
        var m = BookMetadata()
        info.apply(to: &m)
        m.pageCount = pageNames.count
        return m
    }

    var coverIndex: Int {
        if let i = info.frontCoverIndex, pageNames.indices.contains(i) { return i }
        return 0
    }

    var toc: [TOCEntry] {
        var entries: [TOCEntry] = []
        let validBookmarks = info.bookmarks.filter { pageNames.indices.contains($0.index) }.sorted { $0.index < $1.index }
        if !validBookmarks.isEmpty {
            for b in validBookmarks {
                entries.append(TOCEntry(id: entries.count, title: b.title, level: 0, index: b.index))
            }
            return entries
        }
        var lastFolder: String?
        var folders: [(index: Int, name: String)] = []
        for (i, name) in pageNames.enumerated() {
            let folder = (name as NSString).deletingLastPathComponent
            if folder != lastFolder {
                folders.append((i, folder))
                lastFolder = folder
            }
        }
        if folders.count > 1 {
            for f in folders {
                let title = f.name.isEmpty ? String(localized: "Pages") : (f.name as NSString).lastPathComponent
                entries.append(TOCEntry(id: entries.count, title: title, level: 0, index: f.index))
            }
        }
        return entries
    }
}

nonisolated enum BooksComicParser: DocumentParser {
    static var supportedFormats: Set<BookFormat> { [.cbz, .cbr] }
    static let rarCompressionMessage = "RAR compression - convert to CBZ"
    static let comicInfoName = "comicinfo.xml"

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        try BooksExtraction.ensureReadable(url)
        let book: BooksComicBook
        if !ZipArchive.isZip(url), BooksExtraction.isRAR(url) {
            let rar = try BooksRARArchive(url: url)
            if rar.hasEncryptedHeaders { throw DocumentError.encrypted }
            let images = rarImageEntries(rar)
            let readable = images.allSatisfy(\.isReadable) && !rar.isMultiVolume
            if !readable {
                var m = BookMetadata()
                m.pageCount = images.isEmpty ? nil : images.count
                return m
            }
            book = try load(rar: rar)
        } else {
            book = try load(url: url, format: format)
        }
        var metadata = book.metadata
        if let data = book.source.pageData(at: book.coverIndex) {
            metadata.coverImageData = ImageDownscaler.jpegThumbnail(from: data, maxPixelSize: 900) ?? data
        }
        return metadata
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        try BooksExtraction.ensureReadable(url)
        let book = try load(url: url, format: format)
        let loader = BooksComicPageLoader(source: book.source, knownSizes: book.knownSizes)
        let document = ImagePageDocument(metadata: book.metadata, loader: loader, toc: book.toc, isRightToLeft: book.info.isRightToLeft)
        return .imagePages(document)
    }

    static func load(url: URL, format: BookFormat) throws -> BooksComicBook {
        if ZipArchive.isZip(url) {
            let archive: ZipArchive
            do {
                archive = try ZipArchive(url: url)
            } catch {
                throw DocumentError.corrupted(String(localized: "The comic archive cannot be read."))
            }
            return try load(archive: archive)
        }
        if BooksExtraction.isRAR(url) {
            let rar = try BooksRARArchive(url: url)
            return try load(rar: rar)
        }
        if let data = try? Data(contentsOf: url, options: .alwaysMapped), let archive = try? ZipArchive(data: data), !archive.entries.isEmpty {
            return try load(archive: archive)
        }
        throw DocumentError.unsupportedFormat(format.displayName)
    }

    static func load(archive: ZipArchive) throws -> BooksComicBook {
        var images: [ZipArchive.Entry] = []
        var infoEntry: ZipArchive.Entry?
        for entry in archive.entries where !entry.isDirectory && !BooksArchivePaths.isJunk(entry.path) {
            if BooksImageTypes.isImage(entry.path) {
                images.append(entry)
            } else if entry.fileName.lowercased() == comicInfoName {
                if infoEntry == nil || entry.path.count < infoEntry!.path.count { infoEntry = entry }
            }
        }
        if images.contains(where: \.isEncrypted) { throw DocumentError.encrypted }
        let sorted = images.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        var info = BooksComicInfo()
        if let infoEntry, let data = try? archive.extract(infoEntry), let parsed = BooksComicInfo(data: data) { info = parsed }
        var pages = sorted
        if !info.deletedPages.isEmpty {
            pages = sorted.enumerated().filter { !info.deletedPages.contains($0.offset) }.map(\.element)
            if pages.isEmpty { pages = sorted }
        }
        guard !pages.isEmpty else { throw DocumentError.corrupted(String(localized: "The archive contains no images.")) }
        let knownSizes = pages.count == sorted.count ? info.knownSizes : [:]
        return BooksComicBook(source: BooksZipComicSource(archive: archive, pages: pages), info: info, pageNames: pages.map(\.path), knownSizes: knownSizes)
    }

    static func rarImageEntries(_ rar: BooksRARArchive) -> [BooksRAREntry] {
        rar.entries.filter { !$0.isDirectory && !BooksArchivePaths.isJunk($0.path) && BooksImageTypes.isImage($0.path) }
    }

    static func load(rar: BooksRARArchive) throws -> BooksComicBook {
        if rar.hasEncryptedHeaders { throw DocumentError.encrypted }
        let images = rarImageEntries(rar)
        guard !images.isEmpty else { throw DocumentError.corrupted(String(localized: "The archive contains no images.")) }
        if images.contains(where: \.isEncrypted) { throw DocumentError.encrypted }
        if rar.isMultiVolume || images.contains(where: { !$0.isStored || $0.isSplit || $0.packedSize != $0.unpackedSize }) {
            throw DocumentError.unsupportedFormat(rarCompressionMessage)
        }
        let sorted = images.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        var info = BooksComicInfo()
        if let infoEntry = rar.entries.first(where: { ($0.path as NSString).lastPathComponent.lowercased() == comicInfoName && $0.isReadable }),
           let data = rar.entryData(infoEntry), let parsed = BooksComicInfo(data: data) {
            info = parsed
        }
        var pages = sorted
        if !info.deletedPages.isEmpty {
            pages = sorted.enumerated().filter { !info.deletedPages.contains($0.offset) }.map(\.element)
            if pages.isEmpty { pages = sorted }
        }
        let knownSizes = pages.count == sorted.count ? info.knownSizes : [:]
        return BooksComicBook(source: BooksRARComicSource(archive: rar, pages: pages), info: info, pageNames: pages.map(\.path), knownSizes: knownSizes)
    }
}
