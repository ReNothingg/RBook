import SwiftUI

struct RBookCommands: Commands {
    @FocusedValue(\.libraryActions) private var library
    @FocusedValue(\.readerActions) private var reader

    private let settings = AppSettings.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import Books…", systemImage: "square.and.arrow.down") {
                library?.importBooks()
            }
            .keyboardShortcut("o", modifiers: .command)
            .disabled(!isLibraryAvailable)

            Button("Add Folder…", systemImage: "folder.badge.plus") {
                library?.addFolder()
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .disabled(!isLibraryAvailable)

            Button("Scan Library", systemImage: "arrow.clockwise") {
                library?.scan()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!isLibraryAvailable)
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings…", systemImage: "gearshape") {
                library?.showSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(!isLibraryAvailable)
        }

        CommandMenu("Library") {
            ForEach(Array(LibrarySection.allCases.enumerated()), id: \.element) { index, section in
                sectionButton(section, index: index)
            }

            Divider()

            Picker("View As", selection: layoutBinding) {
                Label("View as Grid", systemImage: "square.grid.2x2")
                    .tag(LibraryLayout.grid)
                Label("View as List", systemImage: "rectangle.grid.1x2")
                    .tag(LibraryLayout.list)
            }
            .pickerStyle(.inline)
            .disabled(!isLibraryAvailable)

            Menu("Sort By") {
                Picker("Sort By", selection: sortBinding) {
                    ForEach(LibrarySortOrder.allCases) { order in
                        Label(order.commandTitle, systemImage: order.commandSystemImage)
                            .tag(order)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Toggle("Ascending", isOn: ascendingBinding)
            }
            .disabled(!isLibraryAvailable)
        }

        CommandMenu("Reader") {
            Group {
                pageButton("Next Page", systemImage: "chevron.right", key: .rightArrow) {
                    reader?.nextPage()
                }

                pageButton("Previous Page", systemImage: "chevron.left", key: .leftArrow) {
                    reader?.previousPage()
                }

                Divider()

                Button("Contents", systemImage: "list.bullet") {
                    reader?.toggleContents()
                }
                .keyboardShortcut("t", modifiers: .command)

                Button("Find in Book", systemImage: "magnifyingglass") {
                    reader?.search()
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("Toggle Bookmark", systemImage: "bookmark") {
                    reader?.toggleBookmark()
                }
                .keyboardShortcut("d", modifiers: .command)

                Divider()

                Button("Bigger", systemImage: "textformat.size.larger") {
                    reader?.increaseFont()
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Smaller", systemImage: "textformat.size.smaller") {
                    reader?.decreaseFont()
                }
                .keyboardShortcut("-", modifiers: .command)

                Divider()

                Button("Read Aloud", systemImage: "speaker.wave.2") {
                    reader?.toggleSpeech()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button("Markup", systemImage: "pencil.tip.crop.circle") {
                    reader?.toggleMarkup()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])

                Button("Day/Night", systemImage: "circle.lefthalf.filled") {
                    reader?.toggleDayNight()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                Button("Show or Hide Controls", systemImage: "rectangle.topthird.inset.filled") {
                    reader?.toggleChrome()
                }

                Button("Reading Settings…", systemImage: "textformat") {
                    reader?.showSettings()
                }
                .keyboardShortcut(",", modifiers: [.command, .option])

                Divider()

                Button("Close Book", systemImage: "xmark") {
                    reader?.close()
                }
                .keyboardShortcut("w", modifiers: .command)
            }
            .disabled(reader == nil)
        }
    }

    @ViewBuilder
    private func sectionButton(_ section: LibrarySection, index: Int) -> some View {
        let button = Button(section.title, systemImage: section.systemImage) {
            library?.select(section)
        }
        .disabled(!isLibraryAvailable)
        if index < 9 {
            button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        } else {
            button
        }
    }

    @ViewBuilder
    private func pageButton(_ title: LocalizedStringKey, systemImage: String, key: KeyEquivalent, action: @escaping () -> Void) -> some View {
        let button = Button(title, systemImage: systemImage, action: action)
        if settings.keyboardPageTurning {
            button.keyboardShortcut(key, modifiers: [])
        } else {
            button
        }
    }

    private var isLibraryAvailable: Bool {
        library != nil && reader == nil && settings.kidsModeBookID == nil
    }

    private var layoutBinding: Binding<LibraryLayout> {
        Binding(
            get: { settings.libraryLayout },
            set: { library?.setLayout($0) }
        )
    }

    private var sortBinding: Binding<LibrarySortOrder> {
        Binding(
            get: { settings.librarySort },
            set: { library?.setSort($0) }
        )
    }

    private var ascendingBinding: Binding<Bool> {
        Binding(
            get: { settings.librarySortAscending },
            set: { settings.librarySortAscending = $0 }
        )
    }
}

private extension LibrarySortOrder {
    var commandTitle: String {
        switch self {
        case .recentlyOpened: String(localized: "Recently Opened")
        case .title: String(localized: "Title")
        case .author: String(localized: "Author")
        case .dateAdded: String(localized: "Date Added")
        case .fileSize: String(localized: "File Size")
        case .format: String(localized: "Format")
        case .progress: String(localized: "Progress")
        case .fileName: String(localized: "File Name")
        }
    }

    var commandSystemImage: String {
        switch self {
        case .recentlyOpened: "clock.arrow.circlepath"
        case .title: "textformat"
        case .author: "person"
        case .dateAdded: "calendar.badge.plus"
        case .fileSize: "internaldrive"
        case .format: "doc"
        case .progress: "chart.bar.fill"
        case .fileName: "doc.text"
        }
    }
}
