import SwiftUI
import Observation
import UIKit

nonisolated enum LibraryBookListKind: Hashable, Sendable {
    case section(LibrarySection)
    case author(String)
    case series(String)
    case collection(UUID)
    case format(BookFormat)
    case folder(FolderGroup)

    init(destination: LibraryDestination) {
        switch destination {
        case .author(let name): self = .author(name)
        case .series(let name): self = .series(name)
        case .collection(let id): self = .collection(id)
        case .format(let format): self = .format(format)
        case .folder(let group): self = .folder(group)
        }
    }

    var isTrash: Bool { self == .section(.trash) }
    var isReadingNow: Bool { self == .section(.readingNow) }

    var isSeries: Bool {
        if case .series = self { return true }
        return false
    }

    var collectionID: UUID? {
        if case .collection(let id) = self { return id }
        return nil
    }

    var allowsSorting: Bool { !isReadingNow && !isSeries }

    var allowsFormatFilter: Bool {
        if case .format = self { return false }
        return !isReadingNow
    }

    var acceptsDrops: Bool { !isTrash }
}

nonisolated enum LibrarySelectionState: Hashable, Sendable {
    case none
    case unselected
    case selected
}

struct LibraryBookQueryKey: Equatable {
    var kind: LibraryBookListKind
    var query: String
    var sort: LibrarySortOrder
    var ascending: Bool
    var filter: Set<BookFormat>
    var kidsMode: Bool

    var isSearching: Bool { !query.isEmpty }
    var isFiltering: Bool { kind.allowsFormatFilter && !filter.isEmpty }
}

struct LibraryBookQueryResult {
    var books: [Book]
    var availableFormats: [BookFormat]
    var unfilteredCount: Int
}

enum LibraryBookQuery {
    static func run(_ key: LibraryBookQueryKey, store: LibraryStore) -> LibraryBookQueryResult {
        var list = base(for: key.kind, searching: key.isSearching, store: store)
        if key.kidsMode { list = list.filter(\.isKidsAllowed) }
        var formats = Set<BookFormat>()
        for book in list { formats.insert(book.format) }
        let unfilteredCount = list.count
        if key.isFiltering {
            list = list.filter { key.filter.contains($0.format) }
        }
        if key.isSearching {
            list = store.search(key.query, in: list)
        }
        if key.kind.allowsSorting || (key.isSearching && key.kind.isReadingNow) {
            list = store.sorted(list, by: key.sort, ascending: key.ascending)
        }
        let orderedFormats = formats.sorted { $0.displayName < $1.displayName }
        return LibraryBookQueryResult(books: list, availableFormats: orderedFormats, unfilteredCount: unfilteredCount)
    }

    private static func base(for kind: LibraryBookListKind, searching: Bool, store: LibraryStore) -> [Book] {
        switch kind {
        case .section(let section):
            switch section {
            case .readingNow: return searching ? store.visibleBooks : store.readingNow
            case .allBooks: return store.visibleBooks
            case .favorites: return store.favorites
            case .toRead: return store.toRead
            case .finished: return store.finished
            case .downloads: return store.downloads
            case .trash: return store.trash
            case .authors, .series, .collections, .formats, .folders: return store.visibleBooks
            }
        case .author(let name): return store.books(byAuthor: name)
        case .series(let name): return store.books(inSeries: name)
        case .collection(let id): return store.books(inCollection: id)
        case .format(let format): return store.books(format: format)
        case .folder(let group): return store.books(inFolder: group)
        }
    }
}

nonisolated final class LibraryMemoFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var dirty = true

    var isDirty: Bool { lock.withLock { dirty } }

    func markDirty() { lock.withLock { dirty = true } }

    func reset() { lock.withLock { dirty = false } }
}

final class LibraryQueryMemo<Key: Equatable, Value> {
    private let flag = LibraryMemoFlag()
    private var key: Key?
    private var cached: Value?

    func value(for key: Key, frozen: Bool = false, compute: () -> Value) -> Value {
        if let cached, self.key == key, frozen || !flag.isDirty { return cached }
        flag.reset()
        let flag = self.flag
        let result = withObservationTracking(compute, onChange: { flag.markDirty() })
        self.key = key
        self.cached = result
        return result
    }
}

@Observable
final class LibraryActionCenter {
    var permanentDeletionIDs: [UUID]?
    var isEmptyTrashPresented = false
    var trashedBookID: UUID?
    var collectionPrompt: LibraryCollectionPrompt?
    var collectionDeletionID: UUID?
    var symbolPickerCollectionID: UUID?
    var scanFolderRemovalID: UUID?
    var isBackupsPresented = false
}

enum LibraryScanScheduler {
    private static var isQueued = false
    private static var worker: Task<Void, Never>?

    static func scanWhenIdle(_ store: LibraryStore = .shared) {
        isQueued = true
        guard worker == nil else { return }
        worker = Task {
            while isQueued {
                while store.isScanning {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                isQueued = false
                await store.scan()
            }
            worker = nil
        }
    }
}

nonisolated struct LibraryScanSignature: Equatable, Sendable {
    var scope: ScanScope
    var exclusions: [String]
    var txtDetection: TXTDetection
    var showHidden: Bool

    @MainActor init(_ settings: AppSettings) {
        scope = settings.scanScope
        exclusions = settings.scanExclusions
        txtDetection = settings.txtDetection
        showHidden = settings.showHiddenFiles
    }
}

enum LibrarySystemSettings {
    static var url: URL? {
        AppSettings.systemSettingsURL
    }
}

nonisolated enum LibraryCollectionPrompt: Hashable, Identifiable, Sendable {
    case create(bookIDs: [UUID], reveal: Bool)
    case rename(UUID)

    var id: String {
        switch self {
        case .create(let ids, _): return "create-" + ids.map(\.uuidString).joined(separator: ",")
        case .rename(let id): return "rename-" + id.uuidString
        }
    }

    var isCreate: Bool {
        if case .create = self { return true }
        return false
    }
}

nonisolated struct LibraryCollectionSymbolTarget: Identifiable, Hashable, Sendable {
    var id: UUID
}

nonisolated enum LibraryText {
    static func percent(_ progress: Double) -> String {
        let clamped = min(max(progress, 0), 1)
        let floored = (clamped * 100).rounded(.down) / 100
        return floored.formatted(.percent.precision(.fractionLength(0)))
    }

    static func readingTime(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return String(localized: "Under a minute") }
        let duration = Duration.seconds(seconds)
        if seconds >= 3600 {
            return duration.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
        }
        return duration.formatted(.units(allowed: [.minutes], width: .abbreviated))
    }

    static func seriesNumber(_ index: Double) -> String {
        index.formatted(.number.precision(.fractionLength(0...2)))
    }

    static func subtitle(for book: Book) -> String {
        book.authors.isEmpty ? book.formatAndSize : book.displayAuthors
    }

    static func accessibilityLabel(for book: Book) -> String {
        var parts: [String] = [book.title]
        if !book.authors.isEmpty {
            parts.append(String(localized: "by \(book.displayAuthors)"))
        }
        if book.status == .finished {
            parts.append(String(localized: "Have read"))
        } else if book.progress > 0 {
            parts.append(String(localized: "\(percent(book.progress)) read"))
        }
        if book.status == .toRead {
            parts.append(String(localized: "To read"))
        }
        if book.isFavorite {
            parts.append(String(localized: "Favorite"))
        }
        if let series = book.series, let index = book.seriesIndex {
            parts.append(String(localized: "\(series), book \(seriesNumber(index))"))
        }
        return parts.joined(separator: ", ")
    }

    static func bookCount(_ count: Int) -> String {
        String(localized: "\(count) books")
    }

    static func languageName(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    static func plainSummary(_ summary: String) -> String {
        let text = summary.contains("<") ? HTMLTextExtractor.plainText(fromHTML: summary) : summary
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum LibraryPalette {
    static func hue(for title: String) -> Double {
        var hash: UInt64 = 5381
        for byte in title.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return Double(hash % 360) / 360.0
    }

    static func gradient(for title: String) -> LinearGradient {
        let hue = hue(for: title)
        return LinearGradient(
            colors: [Color(hue: hue, saturation: 0.55, brightness: 0.62), Color(hue: hue, saturation: 0.7, brightness: 0.38)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let cardFill = Color(uiColor: .secondarySystemBackground)
}

extension LibrarySortOrder {
    var libraryTitle: String {
        switch self {
        case .recentlyOpened: String(localized: "Recently Opened")
        case .title: String(localized: "Title")
        case .author: String(localized: "Author")
        case .dateAdded: String(localized: "Date Added")
        case .fileSize: String(localized: "File Size")
        case .format: String(localized: "Format")
        case .progress: String(localized: "Progress")
        case .fileName: String(localized: "File Name")
        }
    }

    var librarySystemImage: String {
        switch self {
        case .recentlyOpened: "clock.arrow.circlepath"
        case .title: "textformat"
        case .author: "person"
        case .dateAdded: "calendar.badge.plus"
        case .fileSize: "internaldrive"
        case .format: "doc"
        case .progress: "chart.bar.fill"
        case .fileName: "doc.text"
        }
    }
}

extension LibraryLayout {
    var libraryTitle: String {
        switch self {
        case .grid: String(localized: "Grid")
        case .list: String(localized: "List")
        }
    }

    var librarySystemImage: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .list: "rectangle.grid.1x2"
        }
    }
}

extension LibrarySection {
    var libraryHiddenInKidsMode: Bool {
        switch self {
        case .folders, .downloads, .trash: true
        default: false
        }
    }
}

extension AppRouter {
    var libraryIsCovered: Bool { readerBookID != nil }
}

extension LibraryStore {
    func libraryObserveContents() -> Bool {
        _ = books
        _ = collections
        _ = scanFolders
        return false
    }
}

extension String {
    var libraryTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct LibraryTransitionSource: ViewModifier {
    let id: UUID
    var cornerRadius: CGFloat = RBTheme.coverCornerRadius
    @Environment(\.bookTransitionNamespace) private var namespace

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content
        }
    }
}

struct LibraryPressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct LibraryFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
