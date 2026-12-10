import SwiftUI

struct CollectionPickerView: View {
    let bookIDs: [UUID]

    @Environment(\.libraryStore) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var feedbackTrigger = 0
    @FocusState private var isNameFocused: Bool

    init(bookIDs: [UUID]) {
        self.bookIDs = bookIDs
    }

    var body: some View {
        let books = bookIDs.compactMap { store.book(id: $0) }
        let collections = store.collections.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let counts = collectionCounts()
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.title2)
                            .foregroundStyle(RBTheme.accent)
                            .accessibilityHidden(true)
                        TextField("New Collection", text: $newName)
                            .focused($isNameFocused)
                            .submitLabel(.done)
                            .textInputAutocapitalization(.words)
                            .onSubmit(create)
                        if !newName.libraryTrimmed.isEmpty {
                            Button("Create", action: create)
                                .buttonStyle(.glassProminent)
                                .tint(RBTheme.accent)
                                .controlSize(.small)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .animation(.snappy, value: newName.libraryTrimmed.isEmpty)
                } footer: {
                    Text("Creates the collection and adds the selected books to it.")
                }

                Section {
                    if collections.isEmpty {
                        Text("No collections yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(collections) { collection in
                        let state = membership(of: collection, in: books)
                        Button {
                            toggle(collection, state: state)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: collection.symbol)
                                    .font(.title3)
                                    .foregroundStyle(RBTheme.accent)
                                    .frame(width: 30)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(collection.name)
                                        .foregroundStyle(.primary)
                                    Text("\(counts[collection.id] ?? 0) books")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .contentTransition(.numericText(value: Double(counts[collection.id] ?? 0)))
                                }
                                Spacer(minLength: 8)
                                Image(systemName: state.symbol)
                                    .font(.title3)
                                    .foregroundStyle(state == .none ? Color.secondary.opacity(0.5) : RBTheme.accent)
                                    .contentTransition(.symbolEffect(.replace))
                                    .accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(collection.name))
                        .accessibilityValue(Text(state.accessibilityValue))
                        .accessibilityAddTraits(state == .all ? [.isButton, .isSelected] : .isButton)
                    }
                } header: {
                    Text("Collections")
                }
            }
            .navigationTitle("Add to Collection")
            .navigationBarTitleDisplayMode(.inline)
            .navigationSubtitle(subtitle(books))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sensoryFeedback(.selection, trigger: feedbackTrigger)
        }
    }

    private func subtitle(_ books: [Book]) -> Text {
        if books.count == 1, let book = books.first {
            return Text(book.title)
        }
        return Text("\(books.count) books")
    }

    private func collectionCounts() -> [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for book in store.books where book.isVisible {
            for id in book.collectionIDs { counts[id, default: 0] += 1 }
        }
        return counts
    }

    private func membership(of collection: BookCollection, in books: [Book]) -> LibraryMembershipState {
        guard !books.isEmpty else { return .none }
        let members = books.reduce(0) { $0 + ($1.collectionIDs.contains(collection.id) ? 1 : 0) }
        if members == books.count { return .all }
        return members > 0 ? .some : .none
    }

    private func toggle(_ collection: BookCollection, state: LibraryMembershipState) {
        withAnimation(.snappy) {
            store.setCollection(collection.id, member: state != .all, for: bookIDs)
        }
        feedbackTrigger += 1
    }

    private func create() {
        let name = newName.libraryTrimmed
        guard !name.isEmpty else { return }
        withAnimation(.snappy) {
            let collection = store.createCollection(named: name)
            store.setCollection(collection.id, member: true, for: bookIDs)
        }
        newName = ""
        isNameFocused = false
        feedbackTrigger += 1
    }
}

nonisolated enum LibraryMembershipState: Hashable, Sendable {
    case none
    case some
    case all

    var symbol: String {
        switch self {
        case .none: "circle"
        case .some: "minus.circle.fill"
        case .all: "checkmark.circle.fill"
        }
    }

    var accessibilityValue: String {
        switch self {
        case .none: String(localized: "Not added")
        case .some: String(localized: "Some selected books added")
        case .all: String(localized: "Added")
        }
    }
}
