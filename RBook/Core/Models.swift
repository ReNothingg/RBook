import Foundation
import CoreGraphics
import UniformTypeIdentifiers

nonisolated enum RendererKind: String, Codable, Sendable {
    case pdf
    case reflowable
    case imagePages
    case quickLook
}

nonisolated enum BookFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case pdf, epub, fb2, mobi, azw3, djvu, txt, rtf, doc, docx, odt, html, markdown, cbz, cbr, chm, zip

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .pdf: "PDF"
        case .epub: "EPUB"
        case .fb2: "FB2"
        case .mobi: "MOBI"
        case .azw3: "AZW3"
        case .djvu: "DJVU"
        case .txt: "TXT"
        case .rtf: "RTF"
        case .doc: "DOC"
        case .docx: "DOCX"
        case .odt: "ODT"
        case .html: "HTML"
        case .markdown: "MD"
        case .cbz: "CBZ"
        case .cbr: "CBR"
        case .chm: "CHM"
        case .zip: "ZIP"
        }
    }

    var fileExtensions: [String] {
        switch self {
        case .pdf: ["pdf"]
        case .epub: ["epub"]
        case .fb2: ["fb2"]
        case .mobi: ["mobi", "prc"]
        case .azw3: ["azw3", "azw"]
        case .djvu: ["djvu", "djv"]
        case .txt: ["txt", "text"]
        case .rtf: ["rtf"]
        case .doc: ["doc"]
        case .docx: ["docx"]
        case .odt: ["odt"]
        case .html: ["html", "htm", "xhtml"]
        case .markdown: ["md", "markdown"]
        case .cbz: ["cbz"]
        case .cbr: ["cbr"]
        case .chm: ["chm"]
        case .zip: ["zip"]
        }
    }

    var renderer: RendererKind {
        switch self {
        case .pdf: .pdf
        case .djvu, .cbz, .cbr: .imagePages
        case .doc, .chm: .quickLook
        default: .reflowable
        }
    }

    var systemImage: String {
        switch self {
        case .pdf: "doc.richtext"
        case .epub, .fb2, .mobi, .azw3: "book.closed"
        case .djvu: "doc.viewfinder"
        case .txt, .markdown: "doc.plaintext"
        case .rtf, .doc, .docx, .odt: "doc.text"
        case .html: "globe"
        case .cbz, .cbr: "photo.on.rectangle.angled"
        case .chm: "questionmark.folder"
        case .zip: "doc.zipper"
        }
    }

    static func detect(fileName: String) -> BookFormat? {
        let lower = fileName.lowercased()
        if lower.hasSuffix(".fb2.zip") { return .fb2 }
        if lower.hasSuffix(".epub.zip") { return .epub }
        let ext = (lower as NSString).pathExtension
        guard !ext.isEmpty else { return nil }
        return BookFormat.allCases.first { $0.fileExtensions.contains(ext) }
    }

    static func detect(url: URL) -> BookFormat? {
        detect(fileName: url.lastPathComponent)
    }

    static var supportedContentTypes: [UTType] {
        var types: [UTType] = [.pdf, .epub, .plainText, .rtf, .html, .zip]
        let identifiers = [
            "com.renothingg.rbook.fb2", "com.amazon.mobi", "com.amazon.azw3", "com.lizardtech.djvu",
            "com.renothingg.rbook.cbz", "com.renothingg.rbook.cbr", "net.daringfireball.markdown",
            "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc",
            "org.oasis-open.opendocument.text"
        ]
        for id in identifiers {
            if let t = UTType(id) { types.append(t) }
        }
        for format in BookFormat.allCases {
            for ext in format.fileExtensions {
                if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
            }
        }
        return types
    }
}

nonisolated enum ReadingStatus: String, Codable, Sendable, CaseIterable {
    case none
    case toRead
    case finished
}

nonisolated enum BookOrigin: String, Codable, Sendable {
    case scanned
    case imported
    case openedInPlace
}

nonisolated enum BookSource: Codable, Hashable, Sendable {
    case documents(relativePath: String)
    case folder(folderID: UUID, relativePath: String)
    case external(bookmark: Data, displayPath: String)

    var displayPath: String {
        switch self {
        case .documents(let path): return path
        case .folder(_, let path): return path
        case .external(_, let path): return path
        }
    }

    var folderPath: String {
        let path = displayPath
        let parent = (path as NSString).deletingLastPathComponent
        return parent
    }
}

nonisolated struct ReaderLocator: Codable, Hashable, Sendable {
    var index: Int
    var offset: Double
    var textOffset: Int?
    var progression: Double

    init(index: Int, offset: Double = 0, textOffset: Int? = nil, progression: Double) {
        self.index = index
        self.offset = offset
        self.textOffset = textOffset
        self.progression = progression
    }

    static let start = ReaderLocator(index: 0, offset: 0, textOffset: nil, progression: 0)
}

nonisolated struct Bookmark: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var locator: ReaderLocator
    var title: String
    var createdAt: Date

    init(id: UUID = UUID(), locator: ReaderLocator, title: String, createdAt: Date = .now) {
        self.id = id
        self.locator = locator
        self.title = title
        self.createdAt = createdAt
    }
}

nonisolated enum HighlightColor: String, Codable, CaseIterable, Sendable, Identifiable {
    case yellow, green, blue, pink, purple, orange

    var id: String { rawValue }

    var rgb: (red: Double, green: Double, blue: Double) {
        switch self {
        case .yellow: (1.00, 0.84, 0.04)
        case .green: (0.30, 0.85, 0.39)
        case .blue: (0.35, 0.68, 1.00)
        case .pink: (1.00, 0.42, 0.62)
        case .purple: (0.69, 0.48, 1.00)
        case .orange: (1.00, 0.58, 0.18)
        }
    }

    var hex: String {
        let c = rgb
        return String(format: "#%02X%02X%02X", Int(c.red * 255), Int(c.green * 255), Int(c.blue * 255))
    }
}

nonisolated enum AnnotationStyle: String, Codable, CaseIterable, Sendable {
    case highlight
    case underline
    case strikethrough
}

nonisolated struct TextAnchor: Codable, Hashable, Sendable {
    var index: Int
    var start: Int
    var end: Int
    var rects: [CGRect]?

    init(index: Int, start: Int, end: Int, rects: [CGRect]? = nil) {
        self.index = index
        self.start = start
        self.end = end
        self.rects = rects
    }
}

nonisolated struct Annotation: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var anchor: TextAnchor
    var text: String
    var note: String?
    var color: HighlightColor
    var style: AnnotationStyle
    var progression: Double
    var createdAt: Date
    var modifiedAt: Date

    init(id: UUID = UUID(), anchor: TextAnchor, text: String, note: String? = nil, color: HighlightColor = .yellow, style: AnnotationStyle = .highlight, progression: Double, createdAt: Date = .now, modifiedAt: Date = .now) {
        self.id = id
        self.anchor = anchor
        self.text = text
        self.note = note
        self.color = color
        self.style = style
        self.progression = progression
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }

    var hasNote: Bool { !(note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

nonisolated struct BookReview: Codable, Hashable, Sendable {
    var rating: Int
    var text: String
    var updatedAt: Date
}

nonisolated struct Book: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var source: BookSource
    var origin: BookOrigin
    var fileName: String
    var format: BookFormat
    var fileSize: Int64
    var fileModifiedAt: Date?
    var fingerprint: String

    var title: String
    var authors: [String]
    var series: String?
    var seriesIndex: Double?
    var language: String?
    var publisher: String?
    var year: String?
    var summary: String?
    var genres: [String]
    var identifier: String?
    var hasCover: Bool
    var metadataEdited: Bool

    var addedAt: Date
    var lastOpenedAt: Date?
    var finishedAt: Date?
    var isFavorite: Bool
    var status: ReadingStatus
    var collectionIDs: Set<UUID>
    var trashedAt: Date?
    var isMissing: Bool
    var isKidsAllowed: Bool

    var position: ReaderLocator?
    var progress: Double
    var pageCount: Int?
    var bookmarks: [Bookmark]
    var annotations: [Annotation]
    var review: BookReview?
    var readingTime: TimeInterval

    init(id: UUID = UUID(), source: BookSource, origin: BookOrigin, fileName: String, format: BookFormat, fileSize: Int64, fileModifiedAt: Date?, fingerprint: String) {
        self.id = id
        self.source = source
        self.origin = origin
        self.fileName = fileName
        self.format = format
        self.fileSize = fileSize
        self.fileModifiedAt = fileModifiedAt
        self.fingerprint = fingerprint
        self.title = Book.titleFromFileName(fileName)
        self.authors = []
        self.series = nil
        self.seriesIndex = nil
        self.language = nil
        self.publisher = nil
        self.year = nil
        self.summary = nil
        self.genres = []
        self.identifier = nil
        self.hasCover = false
        self.metadataEdited = false
        self.addedAt = .now
        self.lastOpenedAt = nil
        self.finishedAt = nil
        self.isFavorite = false
        self.status = .none
        self.collectionIDs = []
        self.trashedAt = nil
        self.isMissing = false
        self.isKidsAllowed = false
        self.position = nil
        self.progress = 0
        self.pageCount = nil
        self.bookmarks = []
        self.annotations = []
        self.review = nil
        self.readingTime = 0
    }

    static func titleFromFileName(_ name: String) -> String {
        var base = name
        for suffix in [".fb2.zip", ".epub.zip"] where base.lowercased().hasSuffix(suffix) {
            base = String(base.dropLast(suffix.count))
            return base.replacingOccurrences(of: "_", with: " ")
        }
        base = (base as NSString).deletingPathExtension
        return base.replacingOccurrences(of: "_", with: " ")
    }

    var displayAuthors: String {
        authors.isEmpty ? "" : authors.joined(separator: ", ")
    }

    var displayTitle: String {
        let a = displayAuthors
        return a.isEmpty ? title : "\(a) - \(title)"
    }

    var isTrashed: Bool { trashedAt != nil }

    var isVisible: Bool { trashedAt == nil && !isMissing }

    var isReadingNow: Bool { isVisible && lastOpenedAt != nil && status != .finished }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formatAndSize: String {
        "\(format.displayName), \(formattedSize)"
    }

    var folderPath: String { source.folderPath }
}

nonisolated struct BookCollection: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var createdAt: Date
    var symbol: String

    init(id: UUID = UUID(), name: String, createdAt: Date = .now, symbol: String = "books.vertical") {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.symbol = symbol
    }
}

nonisolated struct ScanFolder: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var displayName: String
    var bookmark: Data
    var addedAt: Date

    init(id: UUID = UUID(), displayName: String, bookmark: Data, addedAt: Date = .now) {
        self.id = id
        self.displayName = displayName
        self.bookmark = bookmark
        self.addedAt = addedAt
    }
}

nonisolated struct BookMetadata: Sendable, Hashable {
    var title: String?
    var authors: [String] = []
    var series: String?
    var seriesIndex: Double?
    var language: String?
    var publisher: String?
    var year: String?
    var summary: String?
    var genres: [String] = []
    var identifier: String?
    var coverImageData: Data?
    var pageCount: Int?

    init(title: String? = nil, authors: [String] = [], series: String? = nil, seriesIndex: Double? = nil, language: String? = nil, publisher: String? = nil, year: String? = nil, summary: String? = nil, genres: [String] = [], identifier: String? = nil, coverImageData: Data? = nil, pageCount: Int? = nil) {
        self.title = title
        self.authors = authors
        self.series = series
        self.seriesIndex = seriesIndex
        self.language = language
        self.publisher = publisher
        self.year = year
        self.summary = summary
        self.genres = genres
        self.identifier = identifier
        self.coverImageData = coverImageData
        self.pageCount = pageCount
    }
}

nonisolated struct AuthorGroup: Identifiable, Hashable, Sendable {
    var name: String
    var count: Int
    var id: String { name }
}

nonisolated struct SeriesGroup: Identifiable, Hashable, Sendable {
    var name: String
    var count: Int
    var authors: [String]
    var id: String { name }
}

nonisolated struct FormatGroup: Identifiable, Hashable, Sendable {
    var format: BookFormat
    var count: Int
    var id: String { format.rawValue }
}

nonisolated struct FolderGroup: Identifiable, Hashable, Sendable {
    var path: String
    var locationName: String
    var count: Int
    var id: String { locationName + "/" + path }
}

nonisolated enum LibrarySortOrder: String, Codable, CaseIterable, Sendable, Identifiable {
    case recentlyOpened
    case title
    case author
    case dateAdded
    case fileSize
    case format
    case progress
    case fileName

    var id: String { rawValue }
}

nonisolated enum LibraryLayout: String, Codable, CaseIterable, Sendable {
    case grid
    case list
}
