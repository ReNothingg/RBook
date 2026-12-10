import Foundation
import AppIntents
import CoreSpotlight
import UniformTypeIdentifiers

struct BookEntity: AppEntity, IndexedEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Book", numericFormat: "\(placeholder: .int) books")
    }

    static var defaultQuery: BookEntityQuery { BookEntityQuery() }

    let id: UUID

    @Property(title: "Title")
    var title: String

    @Property(title: "Author")
    var author: String

    @Property(title: "Format")
    var format: String

    @Property(title: "Progress")
    var progress: Int

    @Property(title: "Series")
    var series: String?

    @Property(title: "Favorite")
    var isFavorite: Bool

    @Property(title: "Finished")
    var isFinished: Bool

    var subtitle: String
    var summary: String
    var formatSymbol: String
    var contentTypeIdentifier: String
    var keywords: [String]
    var lastOpenedAt: Date?
    var coverData: Data?

    init(book: Book, coverData: Data?) {
        id = book.id
        subtitle = IntegrationBookText.subtitle(book)
        summary = IntegrationBookText.description(book)
        formatSymbol = book.format.systemImage
        contentTypeIdentifier = IntegrationContentTypes.type(for: book.format).identifier
        keywords = IntegrationBookText.keywords(book)
        lastOpenedAt = book.lastOpenedAt
        self.coverData = coverData
        title = book.title
        author = book.displayAuthors
        format = book.format.displayName
        progress = IntegrationBookText.percent(book)
        series = book.series
        isFavorite = book.isFavorite
        isFinished = book.status == .finished
    }

    var displayRepresentation: DisplayRepresentation {
        let image: DisplayRepresentation.Image
        if let coverData {
            image = DisplayRepresentation.Image(data: coverData)
        } else {
            image = DisplayRepresentation.Image(systemName: formatSymbol)
        }
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(subtitle)",
            image: image
        )
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: UTType(contentTypeIdentifier) ?? .data)
        attributes.title = title
        attributes.displayName = title
        attributes.contentDescription = summary
        attributes.keywords = keywords
        if !author.isEmpty {
            attributes.authorNames = [author]
        }
        attributes.thumbnailData = coverData
        attributes.lastUsedDate = lastOpenedAt
        return attributes
    }
}

nonisolated struct BookEntityQuery: EntityStringQuery {
    init() {}

    func entities(for identifiers: [UUID]) async throws -> [BookEntity] {
        let books = await IntentLibrary.books(for: identifiers)
        return await BookEntityFactory.makeEntities(from: books)
    }

    func suggestedEntities() async throws -> [BookEntity] {
        let books = await IntentLibrary.suggestedBooks()
        return await BookEntityFactory.makeEntities(from: books)
    }

    func entities(matching string: String) async throws -> [BookEntity] {
        let books = await IntentLibrary.search(string)
        return await BookEntityFactory.makeEntities(from: books)
    }
}

nonisolated enum BookEntityFactory {
    static let thumbnailSize = 160

    @concurrent static func makeEntities(from books: [Book]) async -> [BookEntity] {
        books.map(makeEntity(from:))
    }

    static func makeEntity(from book: Book) -> BookEntity {
        let cover = book.hasCover ? IntegrationCoverThumbnail.data(for: book.id, maxPixelSize: thumbnailSize) : nil
        return BookEntity(book: book, coverData: cover)
    }
}

enum IntentLibrary {
    static let suggestionLimit = 12
    static let searchLimit = 60

    static var store: LibraryStore { .shared }

    static var kidsBookID: UUID? {
        guard let id = AppSettings.shared.kidsModeBookID, store.book(id: id)?.isVisible == true else { return nil }
        return id
    }

    static var isKidsMode: Bool { AppSettings.shared.kidsModeBookID != nil }

    static var availableBooks: [Book] {
        if isKidsMode {
            guard let id = kidsBookID, let book = store.book(id: id) else { return [] }
            return [book]
        }
        return store.visibleBooks
    }

    static func books(for identifiers: [UUID]) -> [Book] {
        let allowed: Set<UUID>? = isKidsMode ? Set([kidsBookID].compactMap { $0 }) : nil
        return identifiers.compactMap { id in
            guard let book = store.book(id: id), book.isVisible else { return nil }
            if let allowed, !allowed.contains(id) { return nil }
            return book
        }
    }

    static func suggestedBooks() -> [Book] {
        if isKidsMode { return availableBooks }
        var result: [Book] = []
        var seen = Set<UUID>()
        func append(_ book: Book) {
            guard result.count < suggestionLimit, !seen.contains(book.id) else { return }
            seen.insert(book.id)
            result.append(book)
        }
        for book in store.readingNow.prefix(suggestionLimit) { append(book) }
        if let last = AppSettings.shared.lastOpenedBookID, let book = store.book(id: last), book.isVisible { append(book) }
        let recent = store.visibleBooks.sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        for book in recent.prefix(suggestionLimit) { append(book) }
        return result
    }

    static func search(_ query: String) -> [Book] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return suggestedBooks() }
        if isKidsMode {
            return availableBooks.filter { matches($0, trimmed) }
        }
        let found = store.search(trimmed)
        let ranked = found.sorted { lhs, rhs in
            let l = rank(lhs, trimmed)
            let r = rank(rhs, trimmed)
            if l != r { return l < r }
            return (lhs.lastOpenedAt ?? lhs.addedAt) > (rhs.lastOpenedAt ?? rhs.addedAt)
        }
        return Array(ranked.prefix(searchLimit))
    }

    static func currentBook() -> Book? {
        if isKidsMode { return availableBooks.first }
        if let first = store.readingNow.first { return first }
        if let last = AppSettings.shared.lastOpenedBookID, let book = store.book(id: last), book.isVisible { return book }
        return nil
    }

    static func book(for entity: BookEntity) throws -> Book {
        guard let book = store.book(id: entity.id), book.isVisible else {
            throw IntegrationIntentError.bookNotFound
        }
        if isKidsMode, kidsBookID != book.id {
            throw IntegrationIntentError.kidsModeActive
        }
        return book
    }

    static func requireFullAccess() throws {
        if isKidsMode { throw IntegrationIntentError.kidsModeActive }
    }

    private static func matches(_ book: Book, _ query: String) -> Bool {
        book.title.localizedStandardContains(query)
            || book.displayAuthors.localizedStandardContains(query)
            || (book.series ?? "").localizedStandardContains(query)
            || book.fileName.localizedStandardContains(query)
    }

    private static func rank(_ book: Book, _ query: String) -> Int {
        let title = book.title
        if title.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return 0 }
        if title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil { return 1 }
        if title.localizedStandardContains(query) { return 2 }
        if book.displayAuthors.localizedStandardContains(query) { return 3 }
        return 4
    }
}

nonisolated enum IntegrationIntentError: Error, CustomLocalizedStringResourceConvertible {
    case bookNotFound
    case noBookInProgress
    case kidsModeActive
    case noSupportedFiles
    case importFailed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .bookNotFound:
            "This book is no longer in your library."
        case .noBookInProgress:
            "You are not reading any book right now."
        case .kidsModeActive:
            "This action is not available while Kids Mode is on."
        case .noSupportedFiles:
            "None of the files are in a format RBook can open."
        case .importFailed:
            "The books could not be imported."
        }
    }
}
