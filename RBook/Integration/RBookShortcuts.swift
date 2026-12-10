import AppIntents

struct RBookShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .teal

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ContinueReadingIntent(),
            phrases: [
                "Continue reading in \(.applicationName)",
                "Resume my book in \(.applicationName)",
                "Open my current book in \(.applicationName)",
                "Keep reading in \(.applicationName)"
            ],
            shortTitle: "Continue Reading",
            systemImageName: "book.fill"
        )
        AppShortcut(
            intent: OpenBookIntent(),
            phrases: [
                "Open \(\.$target) in \(.applicationName)",
                "Read \(\.$target) in \(.applicationName)",
                "Open a book in \(.applicationName)"
            ],
            shortTitle: "Open Book",
            systemImageName: "book.closed"
        )
        AppShortcut(
            intent: GetReadingProgressIntent(),
            phrases: [
                "How far am I in \(.applicationName)",
                "Get my reading progress in \(.applicationName)",
                "How much have I read in \(.applicationName)"
            ],
            shortTitle: "Reading Progress",
            systemImageName: "chart.bar.fill"
        )
        AppShortcut(
            intent: ToggleFavoriteIntent(),
            phrases: [
                "Favorite \(\.$book) in \(.applicationName)",
                "Toggle favorite in \(.applicationName)"
            ],
            shortTitle: "Toggle Favorite",
            systemImageName: "star"
        )
        AppShortcut(
            intent: MarkBookAsReadIntent(),
            phrases: [
                "Mark \(\.$book) as read in \(.applicationName)",
                "Mark a book as read in \(.applicationName)"
            ],
            shortTitle: "Mark as Read",
            systemImageName: "checkmark.circle"
        )
        AppShortcut(
            intent: AddToToReadIntent(),
            phrases: [
                "Add \(\.$book) to To Read in \(.applicationName)",
                "Save a book for later in \(.applicationName)"
            ],
            shortTitle: "Add to To Read",
            systemImageName: "clock"
        )
        AppShortcut(
            intent: ImportBookIntent(),
            phrases: [
                "Import books into \(.applicationName)",
                "Add books to \(.applicationName)"
            ],
            shortTitle: "Import Books",
            systemImageName: "square.and.arrow.down"
        )
        AppShortcut(
            intent: ScanLibraryIntent(),
            phrases: [
                "Scan library in \(.applicationName)",
                "Find new books in \(.applicationName)"
            ],
            shortTitle: "Scan Library",
            systemImageName: "arrow.clockwise"
        )
    }
}
