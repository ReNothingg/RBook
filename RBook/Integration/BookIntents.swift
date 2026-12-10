import Foundation
import AppIntents
import UniformTypeIdentifiers

struct OpenBookIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Book"
    static var description: IntentDescription? {
        IntentDescription("Opens a book from your RBook library.", categoryName: "Reading")
    }
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Book", requestValueDialog: "Which book do you want to open?")
    var target: BookEntity

    init() {}

    init(book: BookEntity) {
        target = book
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$target)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let book = try IntentLibrary.book(for: target)
        IntentRouter.shared.requestOpen(book.id)
        return .result()
    }
}

struct ContinueReadingIntent: AppIntent {
    static let title: LocalizedStringResource = "Continue Reading"
    static var description: IntentDescription? {
        IntentDescription("Opens the book you are currently reading at the page where you stopped.", categoryName: "Reading")
    }
    static let supportedModes: IntentModes = .foreground

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let book = IntentLibrary.currentBook() else {
            return .result(dialog: IntentDialog(IntegrationIntentError.noBookInProgress.localizedStringResource))
        }
        IntentRouter.shared.requestOpen(book.id)
        let title = book.title
        return .result(dialog: "Opening \(title).")
    }
}

struct ToggleFavoriteIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Favorite"
    static var description: IntentDescription? {
        IntentDescription("Adds a book to Favorites, or removes it if it is already there.", categoryName: "Library")
    }
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Book", requestValueDialog: "Which book?")
    var book: BookEntity

    init() {}

    init(book: BookEntity) {
        self.book = book
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Toggle favorite for \(\.$book)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> & ProvidesDialog {
        try IntentLibrary.requireFullAccess()
        let current = try IntentLibrary.book(for: book)
        let store = LibraryStore.shared
        store.toggleFavorite(current.id)
        await IntentLibraryPersistence.commit(store)
        let isFavorite = store.book(id: current.id)?.isFavorite ?? !current.isFavorite
        let title = current.title
        if isFavorite {
            return .result(value: true, dialog: "Added \(title) to Favorites.")
        }
        return .result(value: false, dialog: "Removed \(title) from Favorites.")
    }
}

struct MarkBookAsReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark Book as Read"
    static var description: IntentDescription? {
        IntentDescription("Moves a book to Have Read.", categoryName: "Library")
    }
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Book", requestValueDialog: "Which book did you finish?")
    var book: BookEntity

    init() {}

    init(book: BookEntity) {
        self.book = book
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Mark \(\.$book) as read")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<BookEntity> & ProvidesDialog {
        try IntentLibrary.requireFullAccess()
        let current = try IntentLibrary.book(for: book)
        let store = LibraryStore.shared
        if current.status != .finished {
            store.setStatus(.finished, for: [current.id])
        }
        await IntentLibraryPersistence.commit(store)
        let updated = store.book(id: current.id) ?? current
        let entity = await BookEntityFactory.makeEntities(from: [updated]).first ?? book
        let title = current.title
        return .result(value: entity, dialog: "Marked \(title) as read.")
    }
}

struct AddToToReadIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to To Read"
    static var description: IntentDescription? {
        IntentDescription("Adds a book to your To Read list.", categoryName: "Library")
    }
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Book", requestValueDialog: "Which book do you want to read later?")
    var book: BookEntity

    init() {}

    init(book: BookEntity) {
        self.book = book
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$book) to To Read")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<BookEntity> & ProvidesDialog {
        try IntentLibrary.requireFullAccess()
        let current = try IntentLibrary.book(for: book)
        let store = LibraryStore.shared
        if current.status != .toRead {
            store.setStatus(.toRead, for: [current.id])
        }
        await IntentLibraryPersistence.commit(store)
        let updated = store.book(id: current.id) ?? current
        let entity = await BookEntityFactory.makeEntities(from: [updated]).first ?? book
        let title = current.title
        return .result(value: entity, dialog: "Added \(title) to To Read.")
    }
}

struct GetReadingProgressIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Reading Progress"
    static var description: IntentDescription? {
        IntentDescription("Tells you how much of a book you have read, as a percentage. If no book is chosen, the book you are reading now is used.", categoryName: "Reading")
    }
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Book")
    var book: BookEntity?

    init() {}

    init(book: BookEntity?) {
        self.book = book
    }

    static var parameterSummary: some ParameterSummary {
        Summary("Get reading progress of \(\.$book)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let current: Book
        if let book {
            current = try IntentLibrary.book(for: book)
        } else if let book = IntentLibrary.currentBook() {
            current = book
        } else {
            throw IntegrationIntentError.noBookInProgress
        }
        let percent = IntegrationBookText.percent(current)
        let title = current.title
        if current.status == .finished {
            return .result(value: 100, dialog: "You have finished \(title).")
        }
        if let pages = current.pageCount, pages > 1, current.progress.isFinite {
            let fraction = min(max(current.progress, 0), 1)
            let page = min(max(Int((fraction * Double(pages)).rounded(.up)), 1), pages)
            return .result(value: percent, dialog: "You have read \(percent)% of \(title), page \(page) of \(pages).")
        }
        return .result(value: percent, dialog: "You have read \(percent)% of \(title).")
    }
}

struct ImportBookIntent: AppIntent {
    static let title: LocalizedStringResource = "Import Books"
    static var description: IntentDescription? {
        IntentDescription("Copies books and documents into your RBook library.", categoryName: "Library")
    }
    static let supportedModes: IntentModes = .background

    @Parameter(
        title: "Files",
        description: "Books or documents to add to the library.",
        supportedContentTypes: [
            .pdf,
            .epub,
            .plainText,
            .rtf,
            .html,
            .zip,
            UTType(importedAs: "com.renothingg.rbook.fb2"),
            UTType(importedAs: "com.amazon.mobi"),
            UTType(importedAs: "com.amazon.azw3"),
            UTType(importedAs: "com.lizardtech.djvu"),
            UTType(importedAs: "com.renothingg.rbook.cbz"),
            UTType(importedAs: "com.renothingg.rbook.cbr"),
            UTType(importedAs: "net.daringfireball.markdown"),
            UTType(importedAs: "org.openxmlformats.wordprocessingml.document"),
            UTType(importedAs: "com.microsoft.word.doc"),
            UTType(importedAs: "org.oasis-open.opendocument.text")
        ],
        requestValueDialog: "Which files do you want to import?",
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var files: [IntentFile]

    init() {}

    static var parameterSummary: some ParameterSummary {
        Summary("Import \(\.$files) into the library")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[BookEntity]> & ProvidesDialog {
        try await IntentLibrary.requireFullAccess()
        let staged = try await IntentFileStager.stage(files)
        defer { IntentFileStager.cleanUp(staged.directory) }
        guard !staged.urls.isEmpty else { throw IntegrationIntentError.noSupportedFiles }
        let outcome = await IntentImportRunner.importFiles(staged.urls)
        guard !outcome.books.isEmpty else { throw IntegrationIntentError.importFailed }
        let entities = await BookEntityFactory.makeEntities(from: outcome.books)
        let added = entities.filter { outcome.newIDs.contains($0.id) }
        if added.isEmpty {
            if entities.count == 1, let first = entities.first {
                let title = first.title
                return .result(value: entities, dialog: "\(title) is already in your library.")
            }
            return .result(value: entities, dialog: "These books are already in your library.")
        }
        if added.count == 1, let first = added.first {
            let title = first.title
            return .result(value: entities, dialog: "Added \(title) to your library.")
        }
        let count = added.count
        return .result(value: entities, dialog: "Added \(count) books to your library.")
    }
}

struct ScanLibraryIntent: AppIntent {
    static let title: LocalizedStringResource = "Scan Library"
    static var description: IntentDescription? {
        IntentDescription("Looks for new books in RBook's Documents folder and in the folders you added.", categoryName: "Library")
    }
    static let supportedModes: IntentModes = .background

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        try IntentLibrary.requireFullAccess()
        let store = LibraryStore.shared
        if store.isScanning {
            return .result(value: 0, dialog: "RBook is already scanning your library.")
        }
        let before = Set(store.books.map(\.id))
        await store.scan()
        await IntentLibraryPersistence.commit(store)
        let added = store.visibleBooks.filter { !before.contains($0.id) }.count
        if added == 0 {
            return .result(value: 0, dialog: "Your library is up to date.")
        }
        if added == 1 {
            return .result(value: 1, dialog: "Found 1 new book.")
        }
        return .result(value: added, dialog: "Found \(added) new books.")
    }
}

nonisolated struct IntentStagedFiles: Sendable {
    var directory: URL
    var urls: [URL]
}

nonisolated enum IntentFileStager {
    @concurrent static func stage(_ files: [IntentFile]) async throws -> IntentStagedFiles {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("RBookIntentImport-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var urls: [URL] = []
        var usedNames = Set<String>()
        for file in files {
            guard let name = fileName(for: file) else { continue }
            var candidate = name
            var counter = 2
            let parts = splitName(name)
            while usedNames.contains(candidate.lowercased()) {
                candidate = parts.ext.isEmpty ? "\(parts.base) \(counter)" : "\(parts.base) \(counter).\(parts.ext)"
                counter += 1
            }
            usedNames.insert(candidate.lowercased())
            let destination = directory.appendingPathComponent(candidate)
            if write(file, to: destination) {
                urls.append(destination)
            }
        }
        return IntentStagedFiles(directory: directory, urls: urls)
    }

    static func cleanUp(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func write(_ file: IntentFile, to destination: URL) -> Bool {
        if let source = file.fileURL {
            let started = source.startAccessingSecurityScopedResource()
            defer { if started { source.stopAccessingSecurityScopedResource() } }
            if (try? copy(from: source, to: destination)) != nil {
                return true
            }
            try? FileManager.default.removeItem(at: destination)
        }
        let data = file.data
        guard !data.isEmpty else { return false }
        return (try? data.write(to: destination, options: .atomic)) != nil
    }

    private static func splitName(_ name: String) -> (base: String, ext: String) {
        let lower = name.lowercased()
        for compound in [".fb2.zip", ".epub.zip"] where lower.hasSuffix(compound) && lower.count > compound.count {
            return (String(name.dropLast(compound.count)), String(name.suffix(compound.count - 1)))
        }
        return ((name as NSString).deletingPathExtension, (name as NSString).pathExtension)
    }

    private static func fileName(for file: IntentFile) -> String? {
        var name = (file.filename as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "/" || name == "." {
            name = String(localized: "Imported Book")
        }
        if BookFormat.detect(fileName: name) != nil {
            return name
        }
        if let ext = IntegrationContentTypes.fileExtension(for: file.type) {
            let candidate = "\(name).\(ext)"
            if BookFormat.detect(fileName: candidate) != nil { return candidate }
        }
        return nil
    }

    private static func copy(from source: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { url in
            do {
                try FileManager.default.copyItem(at: url, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }
}

nonisolated struct IntentImportOutcome: Sendable {
    var books: [Book]
    var newIDs: Set<UUID>
}

enum IntentImportRunner {
    static func importFiles(_ urls: [URL]) async -> IntentImportOutcome {
        let store = LibraryStore.shared
        let existing = Set(store.books.map(\.id))
        let ids = await store.importFiles(urls)
        await IntentLibraryPersistence.commit(store)
        var seen = Set<UUID>()
        let books = ids.compactMap { id -> Book? in
            guard seen.insert(id).inserted else { return nil }
            return store.book(id: id)
        }
        let newIDs = Set(books.map(\.id)).subtracting(existing)
        return IntentImportOutcome(books: books, newIDs: newIDs)
    }
}

enum IntentLibraryPersistence {
    static func commit(_ store: LibraryStore) async {
        let revision = store.revision
        let snapshot = store.snapshot
        store.saveNow()
        await write(snapshot)
        if store.revision != revision {
            store.saveNow()
        }
    }

    @concurrent private static func write(_ snapshot: LibrarySnapshot) async {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: FileLocations.libraryFile, options: .atomic)
    }
}
