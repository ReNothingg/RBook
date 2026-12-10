import SwiftUI
import UniformTypeIdentifiers

nonisolated enum LibraryPickerKind: Hashable, Sendable {
    case books
    case folder
}

struct LibraryRootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.appSettings) private var settings
    @Environment(\.isKidsMode) private var isKidsMode

    @State private var center = LibraryActionCenter()
    @State private var pickerKind: LibraryPickerKind = .books
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    init() {}

    var body: some View {
        @Bindable var router = router
        let section = router.section ?? .readingNow
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 250, ideal: 290, max: 360)
        } detail: {
            NavigationStack(path: $router.path) {
                LibrarySectionScreen(section: section)
                    .id(section)
                    .navigationDestination(for: LibraryDestination.self) { destination in
                        LibraryDestinationScreen(destination: destination)
                    }
            }
        }
        .environment(center)
        .overlay(alignment: .bottom) {
            LibraryToastOverlay(placement: .root)
        }
        .fileImporter(
            isPresented: importerBinding,
            allowedContentTypes: router.isFolderPickerPresented ? [.folder] : BookFormat.supportedContentTypes,
            allowsMultipleSelection: !router.isFolderPickerPresented
        ) { result in
            handlePicked(result)
        }
        .onChange(of: router.isImporterPresented) { _, presented in
            if presented { pickerKind = .books }
        }
        .onChange(of: router.isFolderPickerPresented) { _, presented in
            if presented { pickerKind = .folder }
        }
        .modifier(LibraryActionDialogs(center: center))
        .libraryHostedBookSheets(router: router)
        .background {
            LibrarySceneProbe { [router] scene in
                if let scene { LibraryRouterDirectory.shared.register(router, for: scene) }
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .focusedSceneValue(\.libraryActions, isKidsMode ? nil : commandActions)
        .onChange(of: router.section) {
            router.searchText = ""
        }
        .onChange(of: router.path) {
            router.searchText = ""
        }
        .onChange(of: isKidsMode, initial: true) { _, kids in
            if kids, let current = router.section, current.libraryHiddenInKidsMode {
                router.select(.readingNow)
            }
        }
        .onChange(of: LibraryScanSignature(settings)) {
            LibraryScanScheduler.scanWhenIdle(store)
        }
    }

    private var importerBinding: Binding<Bool> {
        Binding {
            router.isImporterPresented || router.isFolderPickerPresented
        } set: { presented in
            if !presented {
                router.isImporterPresented = false
                router.isFolderPickerPresented = false
            }
        }
    }

    private var commandActions: LibraryCommandActions {
        let router = router
        let store = store
        let settings = settings
        return LibraryCommandActions(
            importBooks: { router.isImporterPresented = true },
            addFolder: { router.isFolderPickerPresented = true },
            scan: { LibraryScanScheduler.scanWhenIdle(store) },
            setLayout: { layout in withAnimation(.snappy) { settings.libraryLayout = layout } },
            setSort: { order in withAnimation(.snappy) { settings.librarySort = order } },
            select: { section in router.select(section) },
            showSettings: { router.isSettingsPresented = true })
    }

    private func handlePicked(_ result: Result<[URL], Error>) {
        let kind = pickerKind
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            switch kind {
            case .books:
                Task { await LibraryDropHandler.importPicked(urls, store: store, router: router) }
            case .folder:
                guard let url = urls.first else { return }
                let store = store
                let router = router
                Task { await LibraryScanFolderAdder.add(url, store: store, router: router) }
            }
        case .failure(let error):
            let nsError = error as NSError
            if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError { return }
            router.showToast(error.localizedDescription)
        }
    }
}

struct LibrarySectionScreen: View {
    let section: LibrarySection
    @Environment(\.isKidsMode) private var isKidsMode

    var body: some View {
        if isKidsMode && section.libraryHiddenInKidsMode {
            ContentUnavailableView {
                Label("Not Available in Kids Mode", systemImage: "lock")
            } description: {
                Text("This part of the library is hidden while Kids Mode is on.")
            }
            .navigationTitle(section.title)
        } else {
            switch section {
            case .authors: LibraryAuthorsView()
            case .series: LibrarySeriesListView()
            case .collections: LibraryCollectionsView()
            case .formats: LibraryFormatsView()
            case .folders: LibraryFoldersView()
            default: LibraryBookCollectionView(kind: .section(section))
            }
        }
    }
}

struct LibraryDestinationScreen: View {
    let destination: LibraryDestination

    var body: some View {
        LibraryBookCollectionView(kind: LibraryBookListKind(destination: destination))
    }
}

nonisolated enum LibraryToastPlacement: Hashable, Sendable {
    case root
    case sheet
}

struct LibraryToastOverlay: View {
    var placement: LibraryToastPlacement = .root

    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store

    var body: some View {
        let suppressed = placement == .root && router.libraryHasBookSheet
        let message = suppressed ? nil : (router.toast ?? store.lastError)
        let isError = router.toast == nil && store.lastError != nil
        ZStack {
            if let message {
                Button {
                    dismiss(isError: isError)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(isError ? Color.orange : RBTheme.accent)
                        Text(message)
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(maxWidth: 520)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.horizontal, 24)
                .padding(.bottom, 28)
                .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
                .accessibilityAddTraits(.isStaticText)
                .accessibilityHint(Text("Dismisses the message"))
                .id(message)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: message)
        .task(id: message) {
            guard let message else { return }
            AccessibilityNotification.Announcement(message).post()
            try? await Task.sleep(for: .seconds(isError ? 5 : 3))
            guard !Task.isCancelled else { return }
            dismiss(isError: isError)
        }
    }

    private func dismiss(isError: Bool) {
        if isError {
            store.lastError = nil
        } else {
            router.toast = nil
        }
    }
}

struct LibraryActionDialogs: ViewModifier {
    @Bindable var center: LibraryActionCenter

    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.openBook) private var openBook
    @State private var collectionName = ""

    func body(content: Content) -> some View {
        content
            .alert(Text("Delete Permanently?"), isPresented: presence(\.permanentDeletionIDs), presenting: center.permanentDeletionIDs) { ids in
                Button("Delete", role: .destructive) {
                    store.deletePermanently(ids)
                    router.showToast(String(localized: "Deleted \(ids.count) books"))
                }
                Button("Cancel", role: .cancel) {}
            } message: { ids in
                Text("\(ids.count) documents will be removed from the library and deleted from this iPad. This can’t be undone.")
            }
            .alert(Text("Empty Trash?"), isPresented: $center.isEmptyTrashPresented) {
                Button("Empty Trash", role: .destructive) {
                    let count = store.trash.count
                    store.emptyTrash()
                    router.showToast(String(localized: "Deleted \(count) books"))
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All documents in the Trash will be deleted permanently. This can’t be undone.")
            }
            .alert(trashedTitle, isPresented: presence(\.trashedBookID), presenting: center.trashedBookID) { id in
                Button("Restore and Open") {
                    store.restoreFromTrash([id])
                    openBook(id)
                }
                Button("Restore") {
                    store.restoreFromTrash([id])
                }
                Button("Delete Permanently", role: .destructive) {
                    store.deletePermanently([id])
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Restore it to read it again. Deleting it permanently also removes the file from this iPad.")
            }
            .alert(collectionPromptTitle, isPresented: presence(\.collectionPrompt), presenting: center.collectionPrompt) { prompt in
                TextField("Name", text: $collectionName)
                    .textInputAutocapitalization(.words)
                Button(prompt.isCreate ? String(localized: "Create") : String(localized: "Rename")) {
                    commit(prompt)
                }
                .disabled(collectionName.libraryTrimmed.isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                if prompt.isCreate {
                    Text("Enter a name for the new collection.")
                }
            }
            .onChange(of: center.collectionPrompt) { _, prompt in
                switch prompt {
                case .rename(let id): collectionName = store.collection(id: id)?.name ?? ""
                default: collectionName = ""
                }
            }
            .alert(collectionDeletionTitle, isPresented: presence(\.collectionDeletionID), presenting: center.collectionDeletionID) { id in
                Button("Delete", role: .destructive) {
                    withAnimation(.snappy) {
                        router.path.removeAll { $0 == .collection(id) }
                        store.deleteCollection(id)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The books in this collection won’t be deleted.")
            }
            .alert(folderRemovalTitle, isPresented: presence(\.scanFolderRemovalID), presenting: center.scanFolderRemovalID) { id in
                Button("Remove", role: .destructive) {
                    let name = store.scanFolders.first { $0.id == id }?.displayName ?? ""
                    router.path.removeAll { destination in
                        if case .folder(let group) = destination { return group.locationName == name }
                        return false
                    }
                    store.removeScanFolder(id)
                    router.showToast(String(localized: "Removed “\(name)”"))
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Books from this folder will be removed from the library. The files themselves stay where they are.")
            }
            .sheet(item: symbolTarget) { target in
                LibraryCollectionSymbolPicker(collectionID: target.id)
            }
            .sheet(isPresented: $center.isBackupsPresented) {
                LibraryBackupsView()
            }
    }

    private func presence<Value>(_ keyPath: ReferenceWritableKeyPath<LibraryActionCenter, Value?>) -> Binding<Bool> {
        Binding {
            center[keyPath: keyPath] != nil
        } set: { presented in
            if !presented { center[keyPath: keyPath] = nil }
        }
    }

    private var symbolTarget: Binding<LibraryCollectionSymbolTarget?> {
        Binding {
            center.symbolPickerCollectionID.map(LibraryCollectionSymbolTarget.init(id:))
        } set: { value in
            center.symbolPickerCollectionID = value?.id
        }
    }

    private var trashedTitle: Text {
        let title = center.trashedBookID.flatMap { store.book(id: $0)?.title } ?? ""
        return Text("“\(title)” Is in the Trash")
    }

    private var collectionPromptTitle: Text {
        switch center.collectionPrompt {
        case .rename: return Text("Rename Collection")
        default: return Text("New Collection")
        }
    }

    private var collectionDeletionTitle: Text {
        let name = center.collectionDeletionID.flatMap { store.collection(id: $0)?.name } ?? ""
        return Text("Delete “\(name)”?")
    }

    private var folderRemovalTitle: Text {
        let name = center.scanFolderRemovalID.flatMap { id in store.scanFolders.first { $0.id == id }?.displayName } ?? ""
        return Text("Remove “\(name)”?")
    }

    private func commit(_ prompt: LibraryCollectionPrompt) {
        let name = collectionName.libraryTrimmed
        guard !name.isEmpty else { return }
        switch prompt {
        case .create(let ids, let reveal):
            let collection = store.createCollection(named: name)
            if !ids.isEmpty {
                store.setCollection(collection.id, member: true, for: ids)
            }
            if reveal {
                router.section = .collections
                router.path = [.collection(collection.id)]
            }
        case .rename(let id):
            store.renameCollection(id, to: name)
        }
        collectionName = ""
    }
}
