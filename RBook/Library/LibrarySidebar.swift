import SwiftUI

nonisolated enum LibrarySidebarItem: Hashable, Sendable {
    case section(LibrarySection)
    case collection(UUID)
}

struct LibrarySidebarCounts {
    var sections: [LibrarySection: Int] = [:]
    var collections: [UUID: Int] = [:]
    var visibleTotal = 0

    init() {}

    init(store: LibraryStore, kidsMode: Bool) {
        var readingNow = 0, all = 0, favorites = 0, toRead = 0, finished = 0, downloads = 0, trash = 0
        var authors = Set<String>()
        var series = Set<String>()
        var formats = Set<BookFormat>()
        var folders = Set<String>()
        var collections: [UUID: Int] = [:]
        for book in store.books {
            if book.trashedAt != nil {
                if !kidsMode { trash += 1 }
                continue
            }
            guard book.isVisible else { continue }
            if kidsMode && !book.isKidsAllowed { continue }
            all += 1
            if book.isReadingNow { readingNow += 1 }
            if book.isFavorite { favorites += 1 }
            switch book.status {
            case .toRead: toRead += 1
            case .finished: finished += 1
            case .none: break
            }
            for author in book.authors where !author.isEmpty { authors.insert(author) }
            if let name = book.series, !name.isEmpty { series.insert(name) }
            formats.insert(book.format)
            folders.insert(LibrarySidebarCounts.folderKey(for: book))
            if LibrarySidebarCounts.isDownload(book) { downloads += 1 }
            for id in book.collectionIDs { collections[id, default: 0] += 1 }
        }
        sections = [
            .readingNow: readingNow,
            .allBooks: all,
            .favorites: favorites,
            .toRead: toRead,
            .finished: finished,
            .authors: authors.count,
            .series: series.count,
            .collections: kidsMode ? store.collections.filter { (collections[$0.id] ?? 0) > 0 }.count : store.collections.count,
            .formats: formats.count,
            .folders: folders.count,
            .downloads: downloads,
            .trash: trash
        ]
        self.collections = collections
        visibleTotal = all
    }

    func count(_ section: LibrarySection) -> Int { sections[section] ?? 0 }

    private static func folderKey(for book: Book) -> String {
        switch book.source {
        case .documents: return "doc:" + book.folderPath
        case .folder(let id, _): return "folder:\(id.uuidString):" + book.folderPath
        case .external: return "ext:" + book.folderPath
        }
    }

    private static func isDownload(_ book: Book) -> Bool {
        if book.origin != .scanned { return true }
        if case .documents(let path) = book.source {
            return path.hasPrefix("Downloads/") || path.hasPrefix("Inbox/")
        }
        return false
    }
}

struct LibrarySidebar: View {
    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode
    @Environment(\.openURL) private var openURL

    @State private var memo = LibraryQueryMemo<Bool, LibrarySidebarCounts>()
    @State private var dropTarget: LibrarySidebarItem?
    @SceneStorage("library.sidebar.collectionsExpanded") private var collectionsExpanded = true

    var body: some View {
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let counts = memo.value(for: isKidsMode, frozen: router.libraryIsCovered) { LibrarySidebarCounts(store: store, kidsMode: isKidsMode) }
        let collections = store.collections
            .filter { !isKidsMode || (counts.collections[$0.id] ?? 0) > 0 }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        List(selection: selection) {
            Section {
                row(.readingNow, counts: counts)
                row(.allBooks, counts: counts, drop: .library)
                row(.favorites, counts: counts, drop: .favorites)
                row(.toRead, counts: counts, drop: .toRead)
                row(.finished, counts: counts, drop: .finished)
            }

            Section("Browse") {
                row(.authors, counts: counts)
                row(.series, counts: counts)
                row(.collections, counts: counts, expansion: $collectionsExpanded)
                if collectionsExpanded {
                    ForEach(collections) { collection in
                        collectionRow(collection, count: counts.collections[collection.id] ?? 0)
                    }
                    if !isKidsMode {
                        Button {
                            center.collectionPrompt = .create(bookIDs: [], reveal: true)
                        } label: {
                            Label("New Collection…", systemImage: "plus")
                                .foregroundStyle(RBTheme.accent)
                                .padding(.leading, 20)
                        }
                        .selectionDisabled()
                    }
                }
            }

            Section("Files") {
                row(.formats, counts: counts)
                if !isKidsMode {
                    row(.folders, counts: counts)
                    row(.downloads, counts: counts)
                    row(.trash, counts: counts)
                }
            }

            if !isKidsMode {
                Section {
                    Button {
                        if let url = LibrarySystemSettings.url { openURL(url) }
                    } label: {
                        HStack(spacing: 8) {
                            Label("Settings", systemImage: "gear")
                            Spacer(minLength: 8)
                            Image(systemName: "arrow.up.forward")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .selectionDisabled()
                    .accessibilityLabel(Text("Settings"))
                    .accessibilityHint(Text("Opens RBook settings in the Settings app"))
                    .help(Text("Open RBook Settings in the Settings App"))
                }
                .foregroundStyle(.primary)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Library")
        .toolbar(removing: .title)
        .animation(.snappy, value: collections.map(\.id))
    }

    private var selection: Binding<LibrarySidebarItem?> {
        Binding {
            guard let section = router.section else { return nil }
            if section == .collections, case .collection(let id)? = router.path.first {
                return .collection(id)
            }
            return .section(section)
        } set: { item in
            switch item {
            case .section(let section):
                if router.section != section || !router.path.isEmpty {
                    router.select(section)
                }
            case .collection(let id):
                router.section = .collections
                router.path = [.collection(id)]
            case nil:
                break
            }
        }
    }

    private func row(_ section: LibrarySection, counts: LibrarySidebarCounts, drop: LibraryDropTarget? = nil, expansion: Binding<Bool>? = nil) -> some View {
        let item = LibrarySidebarItem.section(section)
        return HStack(spacing: 4) {
            LibrarySidebarRow(title: section.title, systemImage: section.systemImage, count: counts.count(section), unit: section.librarySidebarCountUnit, isDropTarget: dropTarget == item)
            if let expansion {
                Button {
                    withAnimation(.snappy) { expansion.wrappedValue.toggle() }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expansion.wrappedValue ? 90 : 0))
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(expansion.wrappedValue ? Text("Collapse Collections") : Text("Expand Collections"))
            }
        }
            .tag(item)
            .modifier(LibrarySidebarDropModifier(target: isKidsMode ? nil : drop, item: item, dropTarget: $dropTarget))
    }

    private func collectionRow(_ collection: BookCollection, count: Int) -> some View {
        let item = LibrarySidebarItem.collection(collection.id)
        return LibrarySidebarRow(title: collection.name, systemImage: collection.symbol, count: count, isDropTarget: dropTarget == item)
            .padding(.leading, 20)
            .tag(item)
            .modifier(LibrarySidebarDropModifier(target: isKidsMode ? nil : .collection(collection.id), item: item, dropTarget: $dropTarget))
            .contextMenu {
                if !isKidsMode {
                    Button("Rename…", systemImage: "pencil") {
                        center.collectionPrompt = .rename(collection.id)
                    }
                    Button("Change Symbol…", systemImage: "square.grid.3x3") {
                        center.symbolPickerCollectionID = collection.id
                    }
                    Divider()
                    Button("Delete Collection…", systemImage: "trash", role: .destructive) {
                        center.collectionDeletionID = collection.id
                    }
                }
            }
    }
}

nonisolated enum LibrarySidebarCountUnit: Hashable, Sendable {
    case books
    case authors
    case series
    case collections
    case formats
    case folders

    func describe(_ count: Int) -> String {
        switch self {
        case .books: LibraryText.bookCount(count)
        case .authors: String(localized: "\(count) authors")
        case .series: String(localized: "\(count) series")
        case .collections: String(localized: "\(count) collections")
        case .formats: String(localized: "\(count) formats")
        case .folders: String(localized: "\(count) folders")
        }
    }
}

extension LibrarySection {
    var librarySidebarCountUnit: LibrarySidebarCountUnit {
        switch self {
        case .authors: .authors
        case .series: .series
        case .collections: .collections
        case .formats: .formats
        case .folders: .folders
        default: .books
        }
    }
}

struct LibrarySidebarRow: View {
    let title: String
    let systemImage: String
    let count: Int
    var unit: LibrarySidebarCountUnit = .books
    var isDropTarget: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
            Spacer(minLength: 8)
            if count > 0 {
                Text(count, format: .number)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(count)))
            }
        }
        .padding(.vertical, 2)
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(RBTheme.accent.opacity(0.18))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -4)
            }
        }
        .animation(.snappy, value: count)
        .animation(.snappy, value: isDropTarget)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(unit.describe(count)))
    }
}

struct LibrarySidebarDropModifier: ViewModifier {
    let target: LibraryDropTarget?
    let item: LibrarySidebarItem
    @Binding var dropTarget: LibrarySidebarItem?

    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store

    func body(content: Content) -> some View {
        if let target {
            content
                .dropDestination(for: LibraryDroppedFile.self) { files, _ in
                    Task { await LibraryDropHandler.handle(files, target: target, store: store, router: router) }
                    return true
                } isTargeted: { targeted in
                    if targeted {
                        dropTarget = item
                    } else if dropTarget == item {
                        dropTarget = nil
                    }
                }
        } else {
            content
        }
    }
}
