import SwiftUI
import Observation

nonisolated enum LibrarySection: String, Hashable, Codable, CaseIterable, Sendable, Identifiable {
    case readingNow
    case allBooks
    case favorites
    case toRead
    case finished
    case authors
    case series
    case collections
    case formats
    case folders
    case downloads
    case trash

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readingNow: String(localized: "Reading Now")
        case .allBooks: String(localized: "Books & Documents")
        case .favorites: String(localized: "Favorites")
        case .toRead: String(localized: "To Read")
        case .finished: String(localized: "Have Read")
        case .authors: String(localized: "Authors")
        case .series: String(localized: "Series")
        case .collections: String(localized: "Collections")
        case .formats: String(localized: "Formats")
        case .folders: String(localized: "Folders")
        case .downloads: String(localized: "Downloads")
        case .trash: String(localized: "Trash")
        }
    }

    var systemImage: String {
        switch self {
        case .readingNow: "arrow.triangle.2.circlepath"
        case .allBooks: "book"
        case .favorites: "star"
        case .toRead: "clock"
        case .finished: "checkmark.circle"
        case .authors: "person"
        case .series: "tag"
        case .collections: "books.vertical"
        case .formats: "square.stack.3d.up"
        case .folders: "folder"
        case .downloads: "arrow.down.circle"
        case .trash: "trash"
        }
    }
}

nonisolated enum LibraryDestination: Hashable, Sendable {
    case author(String)
    case series(String)
    case collection(UUID)
    case format(BookFormat)
    case folder(FolderGroup)
}

@Observable
final class AppRouter {
    var section: LibrarySection? = .readingNow
    var path: [LibraryDestination] = []
    var readerBookID: UUID?
    var isSettingsPresented = false
    var aboutBookID: UUID?
    var reviewBookID: UUID?
    var collectionPickerBookIDs: [UUID]?
    var isImporterPresented = false
    var isFolderPickerPresented = false
    var searchText = ""
    var toast: String?

    func select(_ section: LibrarySection) {
        self.section = section
        path = []
    }

    func showToast(_ message: String) {
        toast = message
    }
}

struct OpenBookAction {
    let handler: (UUID, Bool) -> Void

    func callAsFunction(_ id: UUID, newWindow: Bool = false) {
        handler(id, newWindow)
    }
}

struct CloseReaderAction {
    let handler: () -> Void

    func callAsFunction() {
        handler()
    }
}

extension EnvironmentValues {
    @Entry var openBook = OpenBookAction { _, _ in }
    @Entry var closeReader = CloseReaderAction {}
    @Entry var bookTransitionNamespace: Namespace.ID? = nil
    @Entry var libraryStore: LibraryStore = .shared
    @Entry var appSettings: AppSettings = .shared
    @Entry var isKidsMode: Bool = false
}
