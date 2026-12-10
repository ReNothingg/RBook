import Foundation

nonisolated enum BooksZipParser: DocumentParser {
    static var supportedFormats: Set<BookFormat> { [.zip] }

    enum Plan {
        case epub
        case comic(ZipArchive)
        case fb2(Data)
        case delegate(ZipArchive.Entry, BookFormat, ZipArchive)
    }

    static let weakFormats: Set<BookFormat> = [.txt, .html, .markdown]
    static let preference: [BookFormat] = [.epub, .fb2, .azw3, .mobi, .pdf, .djvu, .docx, .odt, .rtf, .doc, .cbz, .cbr, .chm, .markdown, .html, .txt]

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        try BooksExtraction.ensureReadable(url)
        switch try plan(for: url) {
        case .epub:
            return try BooksEPUBParser.readMetadata(from: url, format: .epub)
        case .comic(let archive):
            let book = try BooksComicParser.load(archive: archive)
            var metadata = book.metadata
            if let data = book.source.pageData(at: book.coverIndex) {
                metadata.coverImageData = ImageDownscaler.jpegThumbnail(from: data, maxPixelSize: 900) ?? data
            }
            return metadata
        case .fb2(let data):
            return BooksFB2Metadata.read(data)
        case .delegate(let entry, let innerFormat, let archive):
            let extracted = try BooksExtraction.extractedURL(for: entry, in: archive, sourceURL: url)
            var metadata = try DocumentLoader.metadata(for: extracted, format: innerFormat)
            if metadata.title == nil {
                metadata.title = Book.titleFromFileName(extracted.lastPathComponent)
            }
            return metadata
        }
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        try BooksExtraction.ensureReadable(url)
        switch try plan(for: url) {
        case .epub:
            return try BooksEPUBParser.open(url: url, format: .epub)
        case .comic(let archive):
            let book = try BooksComicParser.load(archive: archive)
            let loader = BooksComicPageLoader(source: book.source, knownSizes: book.knownSizes)
            return .imagePages(ImagePageDocument(metadata: book.metadata, loader: loader, toc: book.toc, isRightToLeft: book.info.isRightToLeft))
        case .fb2(let data):
            return .reflowable(try BooksFB2Converter.makeDocument(from: data))
        case .delegate(let entry, let innerFormat, let archive):
            let extracted = try BooksExtraction.extractedURL(for: entry, in: archive, sourceURL: url)
            return try DocumentLoader.open(url: extracted, format: innerFormat)
        }
    }

    static func plan(for url: URL) throws -> Plan {
        let archive: ZipArchive
        do {
            archive = try ZipArchive(url: url)
        } catch DocumentError.notFound {
            throw DocumentError.notFound
        } catch {
            throw DocumentError.corrupted(String(localized: "The ZIP archive cannot be read."))
        }
        if BooksEPUBParser.isEPUBArchive(archive) { return .epub }
        let files = archive.entries.filter { !$0.isDirectory && !BooksArchivePaths.isJunk($0.path) }
        guard !files.isEmpty else {
            throw DocumentError.corrupted(String(localized: "The archive is empty."))
        }
        if files.contains(where: \.isEncrypted) && files.allSatisfy(\.isEncrypted) {
            throw DocumentError.encrypted
        }
        let images = files.filter { BooksImageTypes.isImage($0.path) }
        var books: [(entry: ZipArchive.Entry, format: BookFormat)] = []
        for file in files {
            guard let detected = BookFormat.detect(fileName: file.fileName), detected != .zip else { continue }
            books.append((file, detected))
        }
        let strong = books.filter { !weakFormats.contains($0.format) }
        if let chosen = choose(strong) {
            return try makePlan(entry: chosen.entry, format: chosen.format, archive: archive)
        }
        if strong.count > 1 {
            throw DocumentError.unsupportedFormat(String(localized: "ZIP archive with several books"))
        }
        if images.count >= 2 && images.count * 2 > files.count {
            return .comic(archive)
        }
        if let chosen = choose(books) {
            return try makePlan(entry: chosen.entry, format: chosen.format, archive: archive)
        }
        if !images.isEmpty && books.isEmpty {
            return .comic(archive)
        }
        if files.count == 1, let data = try? archive.extract(files[0]), BooksFB2Parser.looksLikeFB2(data) {
            return .fb2(data)
        }
        throw DocumentError.unsupportedFormat(BookFormat.zip.displayName)
    }

    private static func choose(_ candidates: [(entry: ZipArchive.Entry, format: BookFormat)]) -> (entry: ZipArchive.Entry, format: BookFormat)? {
        if candidates.count == 1 { return candidates[0] }
        guard candidates.count > 1 else { return nil }
        let bases = Set(candidates.map { baseName($0.entry.fileName) })
        guard bases.count == 1 else { return nil }
        return candidates.min { a, b in
            let ia = preference.firstIndex(of: a.format) ?? preference.count
            let ib = preference.firstIndex(of: b.format) ?? preference.count
            return ia < ib
        }
    }

    private static func baseName(_ name: String) -> String {
        let lower = name.lowercased()
        for compound in [".fb2.zip", ".epub.zip"] where lower.hasSuffix(compound) {
            return String(lower.dropLast(compound.count))
        }
        return (lower as NSString).deletingPathExtension
    }

    private static func makePlan(entry: ZipArchive.Entry, format: BookFormat, archive: ZipArchive) throws -> Plan {
        if entry.isEncrypted { throw DocumentError.encrypted }
        if format == .fb2 && entry.fileName.lowercased().hasSuffix(".fb2") && entry.uncompressedSize < 64 * 1024 * 1024 {
            return .fb2(try archive.extract(entry))
        }
        return .delegate(entry, format, archive)
    }
}
