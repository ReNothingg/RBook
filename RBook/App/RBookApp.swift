import SwiftUI
import UIKit

@main
struct RBookApp: App {
    @UIApplicationDelegateAdaptor(RBookAppDelegate.self) private var appDelegate

    init() {
        AppBootstrap.configure()
    }

    var body: some Scene {
        WindowGroup(id: AppSceneID.library) {
            MainWindowView()
        }
        .handlesExternalEvents(matching: ["*"])
        .commands {
            RBookCommands()
        }

        WindowGroup(id: AppSceneID.reader, for: UUID.self) { $bookID in
            ReaderWindowView(bookID: bookID)
        }
        .handlesExternalEvents(matching: [])
    }
}

enum AppSceneID {
    static let library = "library"
    static let reader = "reader"
}

enum AppBootstrap {
    private static var didConfigure = false

    static func configure() {
        guard !didConfigure else { return }
        didConfigure = true
        ParserRegistry.parsers = BookParsersA.all + BookParsersB.all + [DjVuParser.self]
        ReaderEngineFactory.register()
        FileLocations.ensureDirectory(FileLocations.books)
        FileLocations.ensureDirectory(FileLocations.downloads)
        SystemIntegration.onLaunch(store: .shared, settings: .shared)
    }
}

enum ReaderEngineFactory {
    static func register() {
        ReaderEngineRegistry.factory = { document, book, host, appearance in
            switch document {
            case .pdf(let url):
                return PDFReaderEngine(url: url, book: book, host: host, appearance: appearance)
            case .reflowable(let reflowable):
                return ReflowReaderEngine(document: reflowable, book: book, host: host, appearance: appearance)
            case .imagePages(let pages):
                return ImagePagesReaderEngine(document: pages, book: book, host: host, appearance: appearance)
            case .quickLook(let url):
                return QuickLookReaderEngine(url: url, book: book, host: host)
            }
        }
    }
}

extension AppAppearance {
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
