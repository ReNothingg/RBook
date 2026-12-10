import SwiftUI

struct LibraryEmptyStateView: View {
    let kind: LibraryBookListKind
    let query: String
    let isFiltered: Bool

    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.appSettings) private var settings
    @Environment(\.isKidsMode) private var isKidsMode

    var body: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if isFiltered {
            ContentUnavailableView {
                Label("No Matching Books", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No books here match the selected formats.")
            } actions: {
                Button("Clear Filter") {
                    withAnimation(.snappy) { settings.libraryFormatFilter = [] }
                }
                .buttonStyle(.glass)
            }
        } else if isKidsMode {
            ContentUnavailableView {
                Label("No Books for Kids", systemImage: "figure.and.child.holdinghands")
            } description: {
                Text("Ask a parent to allow books in Kids Mode.")
            }
        } else if libraryIsEmpty && !kind.isTrash {
            LibraryWelcomeView()
        } else {
            sectionState
        }
    }

    private var libraryIsEmpty: Bool {
        !store.books.contains(where: \.isVisible)
    }

    @ViewBuilder
    private var sectionState: some View {
        switch kind {
        case .section(.readingNow):
            ContentUnavailableView {
                Label("Nothing in Reading Now", systemImage: LibrarySection.readingNow.systemImage)
            } description: {
                Text("Books you open appear here so you can pick up right where you left off.")
            } actions: {
                Button("Browse Books") { router.select(.allBooks) }
                    .buttonStyle(.glassProminent)
            }
        case .section(.favorites):
            ContentUnavailableView {
                Label("No Favorites", systemImage: "star")
            } description: {
                Text("Tap the star on a book to keep it here.")
            }
        case .section(.toRead):
            ContentUnavailableView {
                Label("Nothing to Read", systemImage: "clock")
            } description: {
                Text("Mark books as To Read to plan what’s next.")
            }
        case .section(.finished):
            ContentUnavailableView {
                Label("No Finished Books", systemImage: "checkmark.circle")
            } description: {
                Text("Books you mark as read appear here.")
            }
        case .section(.downloads):
            ContentUnavailableView {
                Label("No Downloads", systemImage: "arrow.down.circle")
            } description: {
                Text("Books you import or open from other apps appear here.")
            } actions: {
                Button("Import Books") { router.isImporterPresented = true }
                    .buttonStyle(.glassProminent)
            }
        case .section(.trash):
            ContentUnavailableView {
                Label("Trash Is Empty", systemImage: "trash")
            } description: {
                Text("Books you move to the Trash stay here until you delete them permanently.")
            }
        case .collection:
            ContentUnavailableView {
                Label("This Collection Is Empty", systemImage: "books.vertical")
            } description: {
                Text("Add books from their menu, or drag books here from Files or another window.")
            }
        default:
            ContentUnavailableView {
                Label("No Books", systemImage: "book")
            } description: {
                Text("There are no books here yet.")
            }
        }
    }
}

struct LibraryWelcomeView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store

    var body: some View {
        ContentUnavailableView {
            Label("No Books Yet", systemImage: "books.vertical")
        } description: {
            Text("Import books and documents, or add a folder to scan. Books you place in Files › On My iPad › RBook appear here automatically.")
        } actions: {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    Button {
                        router.isImporterPresented = true
                    } label: {
                        Label("Import Books", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.glassProminent)
                    .tint(RBTheme.accent)
                    Button {
                        router.isFolderPickerPresented = true
                    } label: {
                        Label("Add Folder", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
                if store.isScanning {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Scanning your library…")
                            .foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                } else {
                    Button("Scan Library") {
                        LibraryScanScheduler.scanWhenIdle(store)
                    }
                    .font(.footnote)
                }
            }
        }
    }
}
