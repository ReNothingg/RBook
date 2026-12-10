import SwiftUI

struct LibraryBookCollectionView: View {
    let kind: LibraryBookListKind

    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.appSettings) private var settings
    @Environment(\.isKidsMode) private var isKidsMode
    @Environment(\.openBook) private var openBook

    @State private var memo = LibraryQueryMemo<LibraryBookQueryKey, LibraryBookQueryResult>()
    @State private var isSelecting = false
    @State private var selection: Set<UUID> = []
    @State private var width: CGFloat = 0
    @State private var isDropTargeted = false

    private var isCompact: Bool { width > 0 && width < 560 }
    private var horizontalPadding: CGFloat { isCompact ? 16 : 24 }

    var body: some View {
        @Bindable var router = router
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let key = LibraryBookQueryKey(
            kind: kind,
            query: router.searchText.libraryTrimmed,
            sort: settings.librarySort,
            ascending: settings.librarySortAscending,
            filter: settings.libraryFormatFilter,
            kidsMode: isKidsMode)
        let result = memo.value(for: key, frozen: router.libraryIsCovered) { LibraryBookQuery.run(key, store: store) }
        let hero = heroBook(in: result, key: key)
        let items = hero.map { lead in result.books.filter { $0.id != lead.id } } ?? result.books
        let selectedBooks = isSelecting ? result.books.filter { selection.contains($0.id) } : []

        content(result: result, key: key, hero: hero, items: items)
            .navigationTitle(title)
            .navigationSubtitle(subtitle(result: result, key: key, selectedCount: selectedBooks.count))
            .toolbar { toolbarContent(result: result) }
            .searchable(text: $router.searchText, prompt: Text(kind.isReadingNow ? "Search Library" : "Search Books"))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting {
                    LibrarySelectionBar(
                        books: selectedBooks,
                        isTrash: kind.isTrash,
                        compact: isCompact,
                        onFinish: endSelection)
                }
            }
            .overlay {
                if isDropTargeted {
                    LibraryDropHighlight(kind: kind)
                        .transition(.opacity)
                }
            }
            .dropDestination(for: LibraryDroppedFile.self) { files, _ in
                guard kind.acceptsDrops, !isKidsMode else { return false }
                let target = LibraryDropTarget(kind: kind)
                Task { await LibraryDropHandler.handle(files, target: target, store: store, router: router) }
                return true
            } isTargeted: { targeted in
                let active = targeted && kind.acceptsDrops && !isKidsMode
                withAnimation(.snappy) { isDropTargeted = active }
            }
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newValue in
                width = newValue
            }
            .onChange(of: isKidsMode) {
                endSelection()
            }
            .animation(.snappy, value: isSelecting)
    }

    @ViewBuilder
    private func content(result: LibraryBookQueryResult, key: LibraryBookQueryKey, hero: Book?, items: [Book]) -> some View {
        if result.books.isEmpty {
            LibraryEmptyStateView(kind: kind, query: key.query, isFiltered: key.isFiltering && result.unfilteredCount > 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top) {
                    if key.isFiltering {
                        LibraryFilterChips()
                            .padding(.horizontal, horizontalPadding)
                    }
                }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let hero {
                        LibraryContinueReadingHero(book: hero, compact: isCompact)
                        if !items.isEmpty {
                            Text("Also Reading")
                                .font(.title2.bold())
                                .padding(.horizontal, horizontalPadding)
                                .padding(.top, 8)
                                .padding(.bottom, 14)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                    if key.isFiltering {
                        LibraryFilterChips()
                            .padding(.horizontal, horizontalPadding)
                            .padding(.top, 8)
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: settings.libraryLayout == .grid ? 28 : 16) {
                        ForEach(items) { book in
                            item(book)
                        }
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, hero == nil ? 16 : 0)
                    .padding(.bottom, 32)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .refreshable {
                await store.scan()
            }
        }
    }

    private var columns: [GridItem] {
        switch settings.libraryLayout {
        case .grid:
            [GridItem(.adaptive(minimum: isCompact ? 112 : 148, maximum: 210), spacing: isCompact ? 16 : 24, alignment: .top)]
        case .list:
            [GridItem(.adaptive(minimum: isCompact ? 280 : 420), spacing: 16, alignment: .top)]
        }
    }

    @ViewBuilder
    private func item(_ book: Book) -> some View {
        let state: LibrarySelectionState = isSelecting ? (selection.contains(book.id) ? .selected : .unselected) : .none
        Group {
            switch settings.libraryLayout {
            case .grid:
                LibraryBookGridItem(book: book, selection: state, showsSeriesIndex: kind.isSeries) {
                    activate(book)
                }
            case .list:
                LibraryBookCard(book: book, selection: state, compact: isCompact, isTrash: kind.isTrash, showsSeriesIndex: kind.isSeries) {
                    activate(book)
                }
            }
        }
        .contextMenu {
            LibraryBookMenuItems(book: book)
        } preview: {
            LibraryBookMenuPreview(book: book)
        }
        .modifier(LibraryBookDragSource(book: book, isEnabled: !isKidsMode))
        .accessibilityAction(named: Text(book.isFavorite ? "Remove from Favorites" : "Add to Favorites")) {
            store.toggleFavorite(book.id)
        }
        .accessibilityAction(named: Text("About Document")) {
            router.aboutBookID = book.id
        }
    }

    private func heroBook(in result: LibraryBookQueryResult, key: LibraryBookQueryKey) -> Book? {
        guard kind.isReadingNow, !key.isSearching, !isSelecting else { return nil }
        return result.books.first
    }

    private func activate(_ book: Book) {
        if isSelecting {
            withAnimation(.snappy) {
                if selection.contains(book.id) {
                    selection.remove(book.id)
                } else {
                    selection.insert(book.id)
                }
            }
            return
        }
        if book.isTrashed {
            center.trashedBookID = book.id
            return
        }
        openBook(book.id)
    }

    private func endSelection() {
        withAnimation(.snappy) {
            isSelecting = false
            selection = []
        }
    }

    private var title: String {
        switch kind {
        case .section(let section): return section.title
        case .author(let name): return name
        case .series(let name): return name
        case .collection(let id): return store.collection(id: id)?.name ?? String(localized: "Collection")
        case .format(let format): return format.displayName
        case .folder(let group):
            if group.path.isEmpty { return group.locationName }
            return (group.path as NSString).lastPathComponent
        }
    }

    private func subtitle(result: LibraryBookQueryResult, key: LibraryBookQueryKey, selectedCount: Int) -> Text {
        if isSelecting {
            return Text("\(selectedCount) selected")
        }
        if case .folder(let group) = kind, !group.path.isEmpty {
            return Text("\(group.locationName) · \(result.books.count) books")
        }
        if key.isFiltering || key.isSearching {
            return Text("\(result.books.count) of \(result.unfilteredCount) books")
        }
        return Text("\(result.books.count) books")
    }

    @ToolbarContentBuilder
    private func toolbarContent(result: LibraryBookQueryResult) -> some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                let allIDs = Set(result.books.map(\.id))
                let allSelected = !allIDs.isEmpty && allIDs.isSubset(of: selection)
                Button(allSelected ? String(localized: "Deselect All") : String(localized: "Select All")) {
                    withAnimation(.snappy) {
                        selection = allSelected ? [] : allIDs
                    }
                }
                .keyboardShortcut("a", modifiers: .command)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: endSelection)
                    .keyboardShortcut(.cancelAction)
            }
        } else {
            ToolbarItemGroup(placement: .primaryAction) {
                LibraryLayoutMenu()
                if kind.allowsSorting {
                    LibrarySortMenu()
                }
                if kind.allowsFormatFilter {
                    LibraryFormatFilterMenu(formats: result.availableFormats)
                }
            }
            if case .collection(let id) = kind, !isKidsMode {
                ToolbarItem(placement: .primaryAction) {
                    LibraryCollectionOptionsMenu(collectionID: id)
                }
            }
            if !isKidsMode && !result.books.isEmpty {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    Button("Select") {
                        withAnimation(.snappy) { isSelecting = true }
                    }
                    .help(Text("Select Books"))
                }
            }
            if kind.isTrash && !isKidsMode && !result.books.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button("Empty Trash", role: .destructive) {
                        center.isEmptyTrashPresented = true
                    }
                    .tint(.red)
                }
            }
            if !isKidsMode && !kind.isTrash {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                if store.isScanning || store.backgroundTaskCount > 0 {
                    ToolbarItem(placement: .primaryAction) {
                        LibraryBusyIndicator()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    LibraryAddMenu()
                }
            }
        }
    }
}

struct LibraryDropHighlight: View {
    let kind: LibraryBookListKind
    @Environment(\.libraryStore) private var store

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: RBTheme.panelCornerRadius, style: .continuous)
                .strokeBorder(RBTheme.accent, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                .background(RBTheme.accent.opacity(0.08), in: .rect(cornerRadius: RBTheme.panelCornerRadius, style: .continuous))
            Label(message, systemImage: "square.and.arrow.down.on.square")
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .glassEffect(.regular.tint(RBTheme.accent.opacity(0.2)), in: .capsule)
        }
        .padding(12)
        .allowsHitTesting(false)
    }

    private var message: String {
        switch LibraryDropTarget(kind: kind) {
        case .library: return String(localized: "Drop to Import")
        case .collection(let id): return String(localized: "Add to “\(store.collection(id: id)?.name ?? "")”")
        case .favorites: return String(localized: "Add to Favorites")
        case .toRead: return String(localized: "Add to To Read")
        case .finished: return String(localized: "Mark as Read")
        }
    }
}

struct LibraryCollectionOptionsMenu: View {
    let collectionID: UUID
    @Environment(LibraryActionCenter.self) private var center

    var body: some View {
        Menu {
            Button("Rename…", systemImage: "pencil") {
                center.collectionPrompt = .rename(collectionID)
            }
            Button("Change Symbol…", systemImage: "square.grid.3x3") {
                center.symbolPickerCollectionID = collectionID
            }
            Divider()
            Button("Delete Collection…", systemImage: "trash", role: .destructive) {
                center.collectionDeletionID = collectionID
            }
        } label: {
            Label("Collection Options", systemImage: "ellipsis")
        }
        .help(Text("Collection Options"))
    }
}
