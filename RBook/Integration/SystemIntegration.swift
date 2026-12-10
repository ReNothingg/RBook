import Foundation
import UIKit
import Observation
import AppIntents

enum SystemIntegration {
    nonisolated static let urlScheme = "rbook"

    private static var didLaunch = false

    static func onLaunch(store: LibraryStore, settings: AppSettings) {
        guard !didLaunch else { return }
        didLaunch = true
        Task { @MainActor in
            await Task.yield()
            SystemIntegrationMonitor.shared.start(store: store, settings: settings)
        }
    }

    static func handleOpenURL(_ url: URL) async -> UUID? {
        let store = LibraryStore.shared
        if url.isFileURL {
            return await store.openExternalFile(url)
        }
        guard url.scheme?.lowercased() == urlScheme else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let pathParts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        var command = (components?.host ?? "").lowercased()
        var arguments = pathParts
        if command.isEmpty, let first = arguments.first {
            command = first.lowercased()
            arguments.removeFirst()
        }
        let queryItems = components?.queryItems ?? []
        func query(_ name: String) -> String? {
            queryItems.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }

        switch command {
        case "open", "book", "read":
            let raw = query("id") ?? query("book") ?? arguments.first
            guard let raw, let id = UUID(uuidString: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            guard let book = store.book(id: id), book.isVisible else { return nil }
            return id
        case "continue", "resume":
            return IntentLibrary.currentBook()?.id
        case "import":
            if !IntentLibrary.isKidsMode {
                IntentRouter.shared.request(.importBooks)
            }
            return nil
        case "scan":
            if !IntentLibrary.isKidsMode {
                IntentRouter.shared.request(.scan)
            }
            return nil
        default:
            return nil
        }
    }

    static func openURL(for bookID: UUID) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "id", value: bookID.uuidString)]
        return components.url
    }

    static var continueURL: URL? {
        URL(string: "\(urlScheme)://continue")
    }
}

@MainActor
final class SystemIntegrationMonitor {
    static let shared = SystemIntegrationMonitor()

    private weak var store: LibraryStore?
    private var settings: AppSettings?
    private var quickActionsTask: Task<Void, Never>?
    private var shortcutsTask: Task<Void, Never>?
    private var shortcutSignature: Int?
    private var observers: [NSObjectProtocol] = []
    private var isStarted = false

    func start(store: LibraryStore, settings: AppSettings) {
        guard !isStarted else { return }
        isStarted = true
        self.store = store
        self.settings = settings

        SpotlightIndexer.start(store: store)
        QuickActions.update(store: store)
        scheduleShortcutParameterUpdate(delay: .seconds(3))

        store.addChangeHandler { [weak self] _ in
            self?.libraryDidChange()
        }

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification
        ]
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    SystemIntegrationMonitor.shared.flushQuickActions()
                }
            }
            observers.append(token)
        }

        observeSettings()
    }

    private func libraryDidChange() {
        scheduleQuickActionsUpdate()
        scheduleShortcutParameterUpdate(delay: .seconds(5))
    }

    private func scheduleQuickActionsUpdate() {
        quickActionsTask?.cancel()
        quickActionsTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flushQuickActions()
        }
    }

    func flushQuickActions() {
        quickActionsTask?.cancel()
        quickActionsTask = nil
        guard let store else { return }
        QuickActions.update(store: store)
    }

    private func scheduleShortcutParameterUpdate(delay: Duration) {
        shortcutsTask?.cancel()
        shortcutsTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.updateShortcutParametersIfNeeded()
        }
    }

    private func updateShortcutParametersIfNeeded() {
        let suggestions = IntentLibrary.suggestedBooks()
        var hasher = Hasher()
        hasher.combine(AppSettings.shared.kidsModeBookID)
        for book in suggestions {
            hasher.combine(book.id)
            hasher.combine(book.title)
            hasher.combine(book.displayAuthors)
        }
        let signature = hasher.finalize()
        guard signature != shortcutSignature else { return }
        shortcutSignature = signature
        RBookShortcuts.updateAppShortcutParameters()
    }

    private func observeSettings() {
        guard let settings else { return }
        withObservationTracking {
            _ = settings.kidsModeBookID
        } onChange: {
            Task { @MainActor in
                let monitor = SystemIntegrationMonitor.shared
                monitor.flushQuickActions()
                monitor.scheduleShortcutParameterUpdate(delay: .milliseconds(500))
                monitor.observeSettings()
            }
        }
    }
}
