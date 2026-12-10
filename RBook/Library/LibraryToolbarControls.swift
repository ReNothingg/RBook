import SwiftUI

struct LibraryLayoutMenu: View {
    @Environment(\.appSettings) private var settings

    var body: some View {
        @Bindable var settings = settings
        Menu {
            Picker(selection: Binding(get: { settings.libraryLayout }, set: { value in
                withAnimation(.snappy) { settings.libraryLayout = value }
            })) {
                ForEach(LibraryLayout.allCases, id: \.self) { layout in
                    Label(layout.libraryTitle, systemImage: layout.librarySystemImage)
                        .tag(layout)
                }
            } label: {
                Text("Layout")
            }
            .pickerStyle(.inline)
        } label: {
            Label("Layout", systemImage: settings.libraryLayout.librarySystemImage)
        }
        .help(Text("Layout"))
    }
}

struct LibrarySortMenu: View {
    @Environment(\.appSettings) private var settings

    var body: some View {
        Menu {
            Picker(selection: Binding(get: { settings.librarySort }, set: { value in
                withAnimation(.snappy) { settings.librarySort = value }
            })) {
                ForEach(LibrarySortOrder.allCases) { order in
                    Label(order.libraryTitle, systemImage: order.librarySystemImage)
                        .tag(order)
                }
            } label: {
                Text("Sort By")
            }
            .pickerStyle(.inline)
            Picker(selection: Binding(get: { settings.librarySortAscending }, set: { value in
                withAnimation(.snappy) { settings.librarySortAscending = value }
            })) {
                Label("Ascending", systemImage: "arrow.up").tag(true)
                Label("Descending", systemImage: "arrow.down").tag(false)
            } label: {
                Text("Order")
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .help(Text("Sort"))
    }
}

struct LibraryFormatFilterMenu: View {
    let formats: [BookFormat]
    @Environment(\.appSettings) private var settings

    var body: some View {
        let filter = settings.libraryFormatFilter
        let options = Array(Set(formats).union(filter)).sorted { $0.displayName < $1.displayName }
        Menu {
            Button {
                withAnimation(.snappy) { settings.libraryFormatFilter = [] }
            } label: {
                if filter.isEmpty {
                    Label("All Formats", systemImage: "checkmark")
                } else {
                    Text("All Formats")
                }
            }
            Section("Formats") {
                ForEach(options) { format in
                    Toggle(isOn: Binding(get: { filter.contains(format) }, set: { isOn in
                        withAnimation(.snappy) {
                            if isOn {
                                settings.libraryFormatFilter.insert(format)
                            } else {
                                settings.libraryFormatFilter.remove(format)
                            }
                        }
                    })) {
                        Label(format.displayName, systemImage: format.systemImage)
                    }
                }
            }
        } label: {
            Label("Filter", systemImage: filter.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuActionDismissBehavior(.disabled)
        .help(Text("Filter by Format"))
    }
}

struct LibraryAddMenu: View {
    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center: LibraryActionCenter?
    @Environment(\.libraryStore) private var store

    var body: some View {
        Menu {
            Button("Import Files…", systemImage: "square.and.arrow.down") {
                router.isImporterPresented = true
            }
            Button("Add Folder…", systemImage: "folder.badge.plus") {
                router.isFolderPickerPresented = true
            }
            Divider()
            if store.isScanning {
                Button("Scanning…", systemImage: "arrow.clockwise") {}
                    .disabled(true)
            } else {
                Button("Scan Library", systemImage: "arrow.clockwise") {
                    LibraryScanScheduler.scanWhenIdle(store)
                }
            }
            if let center {
                Divider()
                Button("Backups…", systemImage: "archivebox") {
                    center.isBackupsPresented = true
                }
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .help(Text("Add Books"))
    }
}

struct LibraryBusyIndicator: View {
    var body: some View {
        ProgressView()
            .controlSize(.small)
            .accessibilityLabel(Text("Updating library"))
            .help(Text("Updating library"))
    }
}

struct LibraryFilterChips: View {
    @Environment(\.appSettings) private var settings

    var body: some View {
        let formats = settings.libraryFormatFilter.sorted { $0.displayName < $1.displayName }
        GlassEffectContainer(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    ForEach(formats) { format in
                        Button {
                            withAnimation(.snappy) { _ = settings.libraryFormatFilter.remove(format) }
                        } label: {
                            HStack(spacing: 6) {
                                Text(format.displayName)
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.bold))
                            }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(RBTheme.accent.opacity(0.2)).interactive(), in: .capsule)
                        .accessibilityLabel(Text("Remove \(format.displayName) filter"))
                    }
                    Button("Clear") {
                        withAnimation(.snappy) { settings.libraryFormatFilter = [] }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
                .padding(.vertical, 4)
            }
        }
    }
}

struct LibrarySelectionBar: View {
    let books: [Book]
    let isTrash: Bool
    let compact: Bool
    let onFinish: () -> Void

    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            ViewThatFits(in: .horizontal) {
                buttonRow
                    .padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    buttonRow
                        .padding(.horizontal, 16)
                        .padding(.vertical, 4)
                }
                .scrollClipDisabled()
            }
            .labelStyle(LibraryAdaptiveLabelStyle(compact: compact))
            .controlSize(compact ? .regular : .large)
        }
        .padding(.bottom, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var buttonRow: some View {
        let ids = books.map(\.id)
        return HStack(spacing: compact ? 8 : 10) {
            if isTrash {
                barButton(String(localized: "Restore"), systemImage: "arrow.uturn.backward") {
                    withAnimation(.snappy) { store.restoreFromTrash(ids) }
                    router.showToast(String(localized: "Restored \(ids.count) books"))
                    onFinish()
                }
                barButton(String(localized: "Delete"), systemImage: "trash", role: .destructive) {
                    center.permanentDeletionIDs = ids
                }
            } else {
                let allFavorite = !books.isEmpty && books.allSatisfy(\.isFavorite)
                barButton(allFavorite ? String(localized: "Unfavorite") : String(localized: "Favorite"),
                          systemImage: allFavorite ? "star.slash" : "star") {
                    withAnimation(.snappy) { store.setFavorite(!allFavorite, for: ids) }
                }
                let allToRead = !books.isEmpty && books.allSatisfy { $0.status == .toRead }
                barButton(String(localized: "To Read"), systemImage: allToRead ? "clock.fill" : "clock") {
                    withAnimation(.snappy) { store.setStatus(allToRead ? .none : .toRead, for: ids) }
                }
                let allFinished = !books.isEmpty && books.allSatisfy { $0.status == .finished }
                barButton(String(localized: "Have Read"), systemImage: allFinished ? "checkmark.circle.fill" : "checkmark.circle") {
                    withAnimation(.snappy) { store.setStatus(allFinished ? .none : .finished, for: ids) }
                }
                barButton(String(localized: "Collection"), systemImage: "books.vertical") {
                    router.collectionPickerBookIDs = ids
                }
                ShareLink(items: books.map(LibraryBookTransfer.init(book:))) { item in
                    SharePreview(item.title)
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.glass)
                .disabled(books.isEmpty)
                .help(Text("Share"))
                barButton(String(localized: "Trash"), systemImage: "trash", role: .destructive) {
                    withAnimation(.snappy) { store.moveToTrash(ids) }
                    router.showToast(String(localized: "Moved \(ids.count) books to Trash"))
                    onFinish()
                }
                .keyboardShortcut(.delete, modifiers: .command)
            }
        }
    }

    private func barButton(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(.glass)
        .tint(role == .destructive ? .red : nil)
        .disabled(books.isEmpty)
        .help(Text(title))
    }
}

struct LibraryAdaptiveLabelStyle: LabelStyle {
    let compact: Bool

    func makeBody(configuration: Configuration) -> some View {
        if compact {
            Label(configuration).labelStyle(.iconOnly)
        } else {
            Label(configuration).labelStyle(.titleAndIcon)
        }
    }
}
