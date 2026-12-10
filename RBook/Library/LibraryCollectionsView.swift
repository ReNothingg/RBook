import SwiftUI

nonisolated struct LibraryCollectionSummary: Identifiable, Hashable, Sendable {
    var collection: BookCollection
    var count: Int
    var lead: [Book]
    var id: UUID { collection.id }
}

enum LibraryCollectionSummaries {
    static func make(store: LibraryStore, kidsMode: Bool) -> [LibraryCollectionSummary] {
        var counts: [UUID: Int] = [:]
        var leads: [UUID: [Book]] = [:]
        for book in LibraryGrouping.scopedBooks(store: store, kidsMode: kidsMode) {
            for id in book.collectionIDs {
                counts[id, default: 0] += 1
                if leads[id, default: []].count < 4 { leads[id, default: []].append(book) }
            }
        }
        return store.collections
            .map { LibraryCollectionSummary(collection: $0, count: counts[$0.id] ?? 0, lead: leads[$0.id] ?? []) }
            .filter { !kidsMode || $0.count > 0 }
            .sorted { $0.collection.name.localizedStandardCompare($1.collection.name) == .orderedAscending }
    }
}

struct LibraryCollectionsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode
    @State private var memo = LibraryQueryMemo<Bool, [LibraryCollectionSummary]>()
    @State private var width: CGFloat = 0

    var body: some View {
        @Bindable var router = router
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let all = memo.value(for: isKidsMode, frozen: router.libraryIsCovered) { LibraryCollectionSummaries.make(store: store, kidsMode: isKidsMode) }
        let query = router.searchText.libraryTrimmed
        let summaries = query.isEmpty ? all : all.filter { $0.collection.name.localizedStandardContains(query) }
        let compact = width > 0 && width < 560
        Group {
            if all.isEmpty {
                ContentUnavailableView {
                    Label("No Collections", systemImage: "books.vertical")
                } description: {
                    Text("Group books into collections like “Science Fiction” or “Work”, then find them here and in the sidebar.")
                } actions: {
                    if !isKidsMode {
                        Button {
                            center.collectionPrompt = .create(bookIDs: [], reveal: false)
                        } label: {
                            Label("New Collection", systemImage: "plus")
                        }
                        .buttonStyle(.glassProminent)
                        .tint(RBTheme.accent)
                    }
                }
            } else if summaries.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 140 : 190), spacing: compact ? 16 : 24, alignment: .top)], spacing: 28) {
                        ForEach(summaries) { summary in
                            LibraryCollectionTile(summary: summary)
                        }
                    }
                    .padding(.horizontal, compact ? 16 : 24)
                    .padding(.vertical, 16)
                }
            }
        }
        .navigationTitle(LibrarySection.collections.title)
        .navigationSubtitle(Text("\(all.count) collections"))
        .searchable(text: $router.searchText, prompt: Text("Search Collections"))
        .toolbar {
            if !isKidsMode {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        center.collectionPrompt = .create(bookIDs: [], reveal: false)
                    } label: {
                        Label("New Collection", systemImage: "plus")
                    }
                    .help(Text("New Collection"))
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newValue in
            width = newValue
        }
    }
}

struct LibraryCollectionTile: View {
    let summary: LibraryCollectionSummary

    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode
    @State private var isTargeted = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RBTheme.cardCornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 10) {
            Button {
                router.path.append(.collection(summary.id))
            } label: {
                LibraryCollectionMosaic(books: summary.lead, symbol: summary.collection.symbol)
                    .aspectRatio(1, contentMode: .fit)
                    .padding(12)
                    .background(LibraryPalette.cardFill, in: shape)
                    .overlay {
                        if isTargeted {
                            shape.strokeBorder(RBTheme.accent, lineWidth: 3)
                        }
                    }
                    .contentShape(.hoverEffect, shape)
                    .hoverEffect(.lift)
            }
            .buttonStyle(LibraryPressableButtonStyle())
            .accessibilityLabel(Text(summary.collection.name))
            .accessibilityValue(Text("\(summary.count) books"))
            .accessibilityHint(Text("Opens the collection"))

            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text(summary.collection.name)
                        .font(.headline)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: summary.collection.symbol)
                        .foregroundStyle(RBTheme.accent)
                }
                Text("\(summary.count) books")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText(value: Double(summary.count)))
            }
            .accessibilityHidden(true)
        }
        .contextMenu {
            Button("Open", systemImage: "books.vertical") {
                router.path.append(.collection(summary.id))
            }
            if !isKidsMode {
                Button("Rename…", systemImage: "pencil") {
                    center.collectionPrompt = .rename(summary.id)
                }
                Button("Change Symbol…", systemImage: "square.grid.3x3") {
                    center.symbolPickerCollectionID = summary.id
                }
                Divider()
                Button("Delete Collection…", systemImage: "trash", role: .destructive) {
                    center.collectionDeletionID = summary.id
                }
            }
        }
        .dropDestination(for: LibraryDroppedFile.self) { files, _ in
            guard !isKidsMode else { return false }
            Task { await LibraryDropHandler.handle(files, target: .collection(summary.id), store: store, router: router) }
            return true
        } isTargeted: { targeted in
            withAnimation(.snappy) { isTargeted = targeted && !isKidsMode }
        }
    }
}

struct LibraryCollectionMosaic: View {
    let books: [Book]
    let symbol: String

    var body: some View {
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                cell(0)
                cell(1)
            }
            GridRow {
                cell(2)
                cell(3)
            }
        }
        .overlay {
            if books.isEmpty {
                Image(systemName: symbol)
                    .font(.system(size: 44, weight: .regular))
                    .foregroundStyle(RBTheme.accent)
            }
        }
        .accessibilityHidden(true)
    }

    private func cell(_ index: Int) -> some View {
        Color.clear
            .overlay {
                if index < books.count {
                    BookCoverView(book: books[index], cornerRadius: 4)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.secondary.opacity(0.1))
                }
            }
    }
}

struct LibraryCollectionSymbolPicker: View {
    let collectionID: UUID

    @Environment(\.libraryStore) private var store
    @Environment(\.dismiss) private var dismiss

    static let symbols: [String] = [
        "books.vertical", "book", "book.closed", "text.book.closed", "bookmark", "magazine",
        "newspaper", "doc.text", "graduationcap", "studentdesk", "pencil.and.scribble", "highlighter",
        "star", "heart", "flame", "sparkles", "lightbulb", "brain.head.profile",
        "atom", "flask", "function", "chart.bar", "laptopcomputer", "cpu",
        "globe.europe.africa", "airplane", "map", "mountain.2", "leaf", "tree",
        "pawprint", "tortoise", "hare", "fish", "bird", "ladybug",
        "music.note", "paintpalette", "theatermasks", "film", "camera", "gamecontroller",
        "sportscourt", "figure.run", "fork.knife", "cup.and.saucer", "house", "building.columns",
        "briefcase", "banknote", "cross.case", "stethoscope", "hammer", "wrench.and.screwdriver",
        "moon.stars", "sun.max", "cloud", "snowflake", "crown", "shield",
        "puzzlepiece", "figure.and.child.holdinghands", "person.2", "quote.bubble", "scroll", "archivebox"
    ]

    var body: some View {
        let current = store.collection(id: collectionID)?.symbol
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 12)], spacing: 12) {
                    ForEach(Self.symbols, id: \.self) { symbol in
                        let isSelected = symbol == current
                        Button {
                            store.setCollectionSymbol(collectionID, symbol: symbol)
                            dismiss()
                        } label: {
                            Image(systemName: symbol)
                                .font(.title2)
                                .frame(width: 56, height: 56)
                                .foregroundStyle(isSelected ? Color.white : RBTheme.accent)
                                .background(isSelected ? AnyShapeStyle(RBTheme.accent) : AnyShapeStyle(Color.secondary.opacity(0.12)), in: .circle)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(Text(symbol.replacingOccurrences(of: ".", with: " ")))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(20)
            }
            .navigationTitle("Choose Symbol")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
    }
}
