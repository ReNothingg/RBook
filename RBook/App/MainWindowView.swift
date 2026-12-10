import SwiftUI
import CoreSpotlight

struct ReaderPresentation: Identifiable, Hashable {
    let id: UUID
}

struct MainWindowView: View {
    @State private var router = AppRouter()
    @Namespace private var bookNamespace
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("main.readerBookID") private var storedReaderBookID = ""
    @SceneStorage("main.section") private var storedSection = LibrarySection.readingNow.rawValue

    private let settings = AppSettings.shared
    private let store = LibraryStore.shared
    private let intents = IntentRouter.shared

    var body: some View {
        LibraryRootView()
            .environment(router)
            .environment(\.bookTransitionNamespace, bookNamespace)
            .environment(\.openBook, OpenBookAction { id, newWindow in open(id, newWindow: newWindow) })
            .environment(\.isKidsMode, settings.kidsModeBookID != nil)
            .libraryBookSheets()
            .onChange(of: router.isSettingsPresented) { _, presented in
                guard presented else { return }
                router.isSettingsPresented = false
                if let url = AppSettings.systemSettingsURL { openURL(url) }
            }
            .fullScreenCover(item: readerPresentation) { item in
                ReaderScreen(bookID: item.id)
                    .environment(router)
                    .environment(\.openBook, OpenBookAction { id, newWindow in open(id, newWindow: newWindow) })
                    .environment(\.closeReader, CloseReaderAction { router.readerBookID = nil })
                    .environment(\.isKidsMode, settings.kidsModeBookID == item.id)
                    .libraryBookSheets()
                    .readingUserActivity(bookID: item.id)
                    .navigationTransition(.zoom(sourceID: item.id, in: bookNamespace))
                    .preferredColorScheme(settings.appearance.colorScheme)
            }
            .preferredColorScheme(settings.appearance.colorScheme)
            .onOpenURL { url in
                Task {
                    if let id = await SystemIntegration.handleOpenURL(url) {
                        open(id, newWindow: false)
                    }
                }
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if let id = SpotlightIndexer.bookID(from: activity) { open(id, newWindow: false) }
            }
            .onContinueUserActivity(ReadingActivity.type) { activity in
                if let id = SpotlightIndexer.bookID(from: activity) { open(id, newWindow: false) }
            }
            .onChange(of: intents.pendingBookID) { _, id in
                guard id != nil, let id = intents.consumeBookID() else { return }
                open(id, newWindow: false)
            }
            .onChange(of: intents.pendingAction) { _, action in
                guard action != nil, let action = intents.consumeAction() else { return }
                handle(action)
            }
            .onChange(of: router.readerBookID) { _, id in
                storedReaderBookID = id?.uuidString ?? ""
            }
            .onChange(of: router.section) { _, section in
                if let section { storedSection = section.rawValue }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    LaunchCoordinator.shared.sceneBecameActive()
                case .background:
                    store.saveNow()
                default:
                    break
                }
            }
            .task {
                restoreSceneState()
                await LaunchCoordinator.shared.runLaunchTasks { id in open(id, newWindow: false) }
                if let id = intents.consumeBookID() {
                    open(id, newWindow: false)
                }
                if let action = intents.consumeAction() {
                    handle(action)
                }
            }
    }

    private var readerPresentation: Binding<ReaderPresentation?> {
        Binding(
            get: { router.readerBookID.map(ReaderPresentation.init(id:)) },
            set: { router.readerBookID = $0?.id }
        )
    }

    private func restoreSceneState() {
        if let section = LibrarySection(rawValue: storedSection) {
            router.section = section
        }
        if router.readerBookID == nil, let id = UUID(uuidString: storedReaderBookID), store.book(id: id)?.isVisible == true {
            router.readerBookID = id
        }
    }

    private func open(_ id: UUID, newWindow: Bool) {
        guard store.book(id: id) != nil else { return }
        if let kidsBook = settings.kidsModeBookID, kidsBook != id { return }
        if newWindow || (settings.multiDocumentMode && router.readerBookID == nil && settings.kidsModeBookID == nil) {
            openWindow(id: AppSceneID.reader, value: id)
        } else {
            router.readerBookID = id
        }
    }

    private func handle(_ action: IntentPendingAction) {
        switch action {
        case .importBooks:
            router.readerBookID = nil
            router.isImporterPresented = true
        case .continueReading:
            if let id = store.readingNow.first?.id { open(id, newWindow: false) }
        case .scan:
            Task { await store.scan() }
        }
    }
}

struct ReaderWindowView: View {
    let bookID: UUID?
    @State private var router = AppRouter()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @Environment(\.dismissWindow) private var dismissWindow

    private let settings = AppSettings.shared

    var body: some View {
        Group {
            if let bookID, LibraryStore.shared.book(id: bookID) != nil {
                ReaderScreen(bookID: bookID)
                    .environment(router)
                    .environment(\.openBook, OpenBookAction { id, _ in openWindow(id: AppSceneID.reader, value: id) })
                    .environment(\.closeReader, CloseReaderAction { dismissWindow() })
                    .environment(\.isKidsMode, settings.kidsModeBookID == bookID)
                    .libraryBookSheets()
                    .readingUserActivity(bookID: bookID)
            } else {
                ContentUnavailableView {
                    Label("Book Not Found", systemImage: "book.closed")
                } description: {
                    Text("This book is no longer in your library.")
                } actions: {
                    Button("Close Window") { dismissWindow() }
                        .buttonStyle(.glassProminent)
                }
            }
        }
        .preferredColorScheme(settings.appearance.colorScheme)
        .onChange(of: router.isSettingsPresented) { _, presented in
            guard presented else { return }
            router.isSettingsPresented = false
            if let url = AppSettings.systemSettingsURL { openURL(url) }
        }
    }
}

@MainActor
final class LaunchCoordinator {
    static let shared = LaunchCoordinator()

    private var didRunLaunchTasks = false
    private var lastActivationScan: Date?

    func runLaunchTasks(open: (UUID) -> Void) async {
        guard !didRunLaunchTasks else { return }
        didRunLaunchTasks = true
        let settings = AppSettings.shared
        let store = LibraryStore.shared
        if let kidsBook = settings.kidsModeBookID {
            if store.book(id: kidsBook)?.isVisible == true {
                open(kidsBook)
            } else {
                settings.kidsModeBookID = nil
            }
        } else if settings.openLastBookOnLaunch, let last = settings.lastOpenedBookID, store.book(id: last)?.isVisible == true {
            open(last)
        }
        lastActivationScan = .now
        if settings.scanAutoLaunch {
            await store.scan()
        }
        store.performAutoBackupIfNeeded()
    }

    func sceneBecameActive() {
        guard didRunLaunchTasks, AppSettings.shared.scanAutoLaunch else { return }
        if let last = lastActivationScan, Date().timeIntervalSince(last) < 30 { return }
        lastActivationScan = .now
        Task { await LibraryStore.shared.scan() }
    }
}
