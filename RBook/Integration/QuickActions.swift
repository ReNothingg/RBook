import UIKit

enum QuickActions {
    static let continueType = "com.renothingg.RBook.quick.continue"
    static let openBookType = "com.renothingg.RBook.quick.open"
    static let importType = "com.renothingg.RBook.quick.import"
    static let scanType = "com.renothingg.RBook.quick.scan"
    static let bookIDKey = "bookID"
    static let maximumItems = 4
    static let maximumRecentBooks = 3

    private static var lastSignature: [String]?

    static func update(store: LibraryStore) {
        let items = makeItems(store: store, settings: .shared)
        let signature = items.map { "\($0.type)|\($0.localizedTitle)|\($0.localizedSubtitle ?? "")|\(($0.userInfo?[bookIDKey] as? String) ?? "")" }
        guard signature != lastSignature else { return }
        lastSignature = signature
        UIApplication.shared.shortcutItems = items
    }

    static func handle(_ item: UIApplicationShortcutItem) -> Bool {
        let router = IntentRouter.shared
        let store = LibraryStore.shared
        switch item.type {
        case continueType:
            if let id = bookID(from: item), !IntentLibrary.books(for: [id]).isEmpty {
                router.requestOpen(id)
            } else if let current = IntentLibrary.currentBook() {
                router.requestOpen(current.id)
            } else {
                router.request(.continueReading)
            }
            return true
        case openBookType:
            guard let id = bookID(from: item), !IntentLibrary.books(for: [id]).isEmpty else {
                update(store: store)
                return false
            }
            router.requestOpen(id)
            return true
        case importType:
            guard !IntentLibrary.isKidsMode else {
                update(store: store)
                return false
            }
            router.request(.importBooks)
            return true
        case scanType:
            guard !IntentLibrary.isKidsMode else {
                update(store: store)
                return false
            }
            router.request(.scan)
            return true
        default:
            return false
        }
    }

    private static func bookID(from item: UIApplicationShortcutItem) -> UUID? {
        guard let value = item.userInfo?[bookIDKey] as? String else { return nil }
        return UUID(uuidString: value)
    }

    private static func makeItems(store: LibraryStore, settings: AppSettings) -> [UIApplicationShortcutItem] {
        if let kidsID = settings.kidsModeBookID {
            guard let book = store.book(id: kidsID), book.isVisible else { return [] }
            return [continueItem(for: book)]
        }
        var items: [UIApplicationShortcutItem] = []
        var recent = store.readingNow
        if recent.isEmpty, let last = settings.lastOpenedBookID, let book = store.book(id: last), book.isVisible {
            recent = [book]
        }
        if let current = recent.first {
            items.append(continueItem(for: current))
        }
        let slotsForBooks = max(0, maximumItems - items.count - 1)
        for book in recent.dropFirst().prefix(min(maximumRecentBooks, slotsForBooks)) {
            items.append(openItem(for: book))
        }
        items.append(importItem())
        return items
    }

    private static func continueItem(for book: Book) -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: continueType,
            localizedTitle: String(localized: "Continue Reading"),
            localizedSubtitle: book.title,
            icon: UIApplicationShortcutIcon(systemImageName: "book.fill"),
            userInfo: [bookIDKey: book.id.uuidString as NSString]
        )
    }

    private static func openItem(for book: Book) -> UIApplicationShortcutItem {
        let subtitle = book.authors.isEmpty ? IntegrationBookText.progressText(book) : book.displayAuthors
        return UIApplicationShortcutItem(
            type: openBookType,
            localizedTitle: book.title,
            localizedSubtitle: subtitle,
            icon: UIApplicationShortcutIcon(systemImageName: "book.closed"),
            userInfo: [bookIDKey: book.id.uuidString as NSString]
        )
    }

    private static func importItem() -> UIApplicationShortcutItem {
        UIApplicationShortcutItem(
            type: importType,
            localizedTitle: String(localized: "Import Books"),
            localizedSubtitle: nil,
            icon: UIApplicationShortcutIcon(systemImageName: "square.and.arrow.down"),
            userInfo: nil
        )
    }
}

final class RBookAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: connectingSceneSession.configuration.name, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = RBookSceneDelegate.self
        }
        return configuration
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.shared.supportedMask
    }
}

final class RBookSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        if let item = connectionOptions.shortcutItem {
            _ = QuickActions.handle(item)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(QuickActions.handle(shortcutItem))
    }
}
