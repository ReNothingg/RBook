import SwiftUI
import UIKit
import Observation

nonisolated enum LibraryBookSheet: Identifiable, Hashable, Sendable {
    case about(UUID)
    case review(UUID)
    case collections([UUID])

    var id: String {
        switch self {
        case .about(let id): return "about-" + id.uuidString
        case .review(let id): return "review-" + id.uuidString
        case .collections(let ids): return "collections-" + ids.map(\.uuidString).joined(separator: ",")
        }
    }
}

nonisolated enum LibrarySheetHostRole: Hashable, Sendable {
    case library
    case external
}

@Observable
final class LibrarySheetPresenterRegistry {
    static let shared = LibrarySheetPresenterRegistry()

    private(set) var stacks: [ObjectIdentifier: [UUID]] = [:]

    func push(_ token: UUID, for router: AppRouter) {
        let key = ObjectIdentifier(router)
        var stack = stacks[key] ?? []
        stack.removeAll { $0 == token }
        stack.append(token)
        stacks[key] = stack
    }

    func remove(_ token: UUID, for router: AppRouter) {
        let key = ObjectIdentifier(router)
        guard var stack = stacks[key] else { return }
        stack.removeAll { $0 == token }
        stacks[key] = stack.isEmpty ? nil : stack
    }

    func isActive(_ token: UUID, for router: AppRouter) -> Bool {
        stacks[ObjectIdentifier(router)]?.last == token
    }
}

final class LibraryRouterDirectoryEntry {
    weak var router: AppRouter?
    weak var scene: UIWindowScene?

    init(router: AppRouter, scene: UIWindowScene) {
        self.router = router
        self.scene = scene
    }
}

@Observable
final class LibraryRouterDirectory {
    static let shared = LibraryRouterDirectory()

    private var generation = 0
    @ObservationIgnored private var entries: [LibraryRouterDirectoryEntry] = []

    func register(_ router: AppRouter, for scene: UIWindowScene) {
        if entries.contains(where: { $0.router === router && $0.scene === scene }) { return }
        entries.removeAll { $0.router == nil || $0.scene == nil || $0.router === router || $0.scene === scene }
        entries.append(LibraryRouterDirectoryEntry(router: router, scene: scene))
        generation += 1
    }

    func router(for scene: UIWindowScene) -> AppRouter? {
        _ = generation
        return entries.last { $0.scene === scene && $0.router != nil }?.router
    }
}

nonisolated struct LibrarySheetsHostedKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

final class LibrarySceneProbeView: UIView {
    var onSceneChange: ((UIWindowScene?) -> Void)?
    private weak var reportedScene: UIWindowScene?
    private var hasReported = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let scene = window?.windowScene
        guard !hasReported || scene !== reportedScene else { return }
        hasReported = true
        reportedScene = scene
        let callback = onSceneChange
        Task { callback?(scene) }
    }
}

struct LibrarySceneProbe: UIViewRepresentable {
    let onSceneChange: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> LibrarySceneProbeView {
        let view = LibrarySceneProbeView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = .clear
        view.onSceneChange = onSceneChange
        return view
    }

    func updateUIView(_ uiView: LibrarySceneProbeView, context: Context) {
        uiView.onSceneChange = onSceneChange
    }
}

extension AppRouter {
    var libraryHasBookSheet: Bool {
        aboutBookID != nil || reviewBookID != nil || !(collectionPickerBookIDs ?? []).isEmpty
    }
}

extension EnvironmentValues {
    @Entry var librarySheetAllowsOpen = false
}

struct LibraryBookSheetsModifier: ViewModifier {
    var explicitRouter: AppRouter?
    var role: LibrarySheetHostRole

    @Environment(AppRouter.self) private var environmentRouter: AppRouter?
    @State private var scene: UIWindowScene?
    @State private var isHostedInside = false

    func body(content: Content) -> some View {
        let directRouter = explicitRouter ?? environmentRouter
        let router = directRouter ?? scene.flatMap { LibraryRouterDirectory.shared.router(for: $0) }
        let suppressed = role == .external && isHostedInside
        let needsProbe = directRouter == nil && !suppressed
        content
            .onPreferenceChange(LibrarySheetsHostedKey.self) { [$isHostedInside] hosted in
                if $isHostedInside.wrappedValue != hosted { $isHostedInside.wrappedValue = hosted }
            }
            .background {
                if needsProbe {
                    LibrarySceneProbe { [$scene] newScene in
                        $scene.wrappedValue = newScene
                    }
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                }
            }
            .modifier(LibraryBookSheetsPresenter(router: suppressed ? nil : router, role: role))
    }
}

struct LibraryBookSheetsPresenter: ViewModifier {
    let router: AppRouter?
    let role: LibrarySheetHostRole

    @Environment(\.openBook) private var openBook
    @Environment(\.isKidsMode) private var isKidsMode
    @Environment(\.appSettings) private var settings
    @State private var token = UUID()
    @State private var registeredRouter: AppRouter?
    @State private var pendingOpen: UUID?

    func body(content: Content) -> some View {
        let registry = LibrarySheetPresenterRegistry.shared
        let isActive = router.map { registry.isActive(token, for: $0) } ?? false
        content
            .sheet(item: activeSheet(isActive: isActive), onDismiss: flushPendingOpen) { sheet in
                if let router {
                    sheetContent(sheet, router: router)
                }
            }
            .onAppear {
                register(router)
            }
            .onDisappear {
                register(nil)
            }
            .onChange(of: router.map(ObjectIdentifier.init)) {
                register(router)
            }
    }

    private func sheetContent(_ sheet: LibraryBookSheet, router: AppRouter) -> some View {
        Group {
            switch sheet {
            case .about(let id):
                AboutDocumentView(bookID: id)
            case .review(let id):
                BookReviewView(bookID: id)
            case .collections(let ids):
                CollectionPickerView(bookIDs: ids)
            }
        }
        .overlay(alignment: .bottom) {
            LibraryToastOverlay(placement: .sheet)
        }
        .environment(router)
        .environment(\.isKidsMode, isKidsMode || settings.kidsModeBookID != nil)
        .environment(\.librarySheetAllowsOpen, role == .library)
        .environment(\.openBook, OpenBookAction { [$pendingOpen, openBook] id, newWindow in
            if newWindow {
                openBook(id, newWindow: true)
                return
            }
            $pendingOpen.wrappedValue = id
            router.aboutBookID = nil
            router.reviewBookID = nil
            router.collectionPickerBookIDs = nil
        })
    }

    private func register(_ newRouter: AppRouter?) {
        let registry = LibrarySheetPresenterRegistry.shared
        if let current = registeredRouter, current !== newRouter {
            registry.remove(token, for: current)
        }
        registeredRouter = newRouter
        if let newRouter {
            registry.push(token, for: newRouter)
        }
    }

    private func flushPendingOpen() {
        guard let id = pendingOpen else { return }
        pendingOpen = nil
        openBook(id)
    }

    private func activeSheet(isActive: Bool) -> Binding<LibraryBookSheet?> {
        Binding {
            guard isActive, let router else { return nil }
            if let id = router.aboutBookID { return .about(id) }
            if let id = router.reviewBookID { return .review(id) }
            if let ids = router.collectionPickerBookIDs, !ids.isEmpty { return .collections(ids) }
            return nil
        } set: { value in
            guard isActive, value == nil, let router else { return }
            router.aboutBookID = nil
            router.reviewBookID = nil
            router.collectionPickerBookIDs = nil
        }
    }
}

extension View {
    func libraryBookSheets() -> some View {
        modifier(LibraryBookSheetsModifier(explicitRouter: nil, role: .external))
    }

    func libraryBookSheets(router: AppRouter) -> some View {
        modifier(LibraryBookSheetsModifier(explicitRouter: router, role: .external))
    }

    func libraryHostedBookSheets(router: AppRouter) -> some View {
        modifier(LibraryBookSheetsModifier(explicitRouter: router, role: .library))
            .preference(key: LibrarySheetsHostedKey.self, value: true)
    }
}
