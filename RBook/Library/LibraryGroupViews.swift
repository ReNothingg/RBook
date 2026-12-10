import SwiftUI

struct LibraryAlphabetSection<Item: Identifiable>: Identifiable {
    var letter: String
    var items: [Item]
    var id: String { letter }
}

nonisolated struct LibrarySeriesSummary: Identifiable, Hashable, Sendable {
    var name: String
    var count: Int
    var authors: [String]
    var lead: Book?
    var id: String { name }
}

nonisolated struct LibraryFolderSection: Identifiable, Hashable, Sendable {
    nonisolated enum Location: Hashable, Sendable {
        case onDevice
        case scanFolder(ScanFolder)
        case external
    }

    var location: Location
    var title: String
    var groups: [FolderGroup]

    var id: String {
        switch location {
        case .onDevice: return "device"
        case .scanFolder(let folder): return folder.id.uuidString
        case .external: return "external"
        }
    }
}

enum LibraryGrouping {
    static func scopedBooks(store: LibraryStore, kidsMode: Bool) -> [Book] {
        kidsMode ? store.kidsBooks : store.visibleBooks
    }

    static func authors(in books: [Book]) -> [AuthorGroup] {
        var counts: [String: Int] = [:]
        for book in books {
            for author in book.authors where !author.isEmpty { counts[author, default: 0] += 1 }
        }
        return counts.map { AuthorGroup(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func series(in books: [Book]) -> [LibrarySeriesSummary] {
        var groups: [String: (count: Int, authors: Set<String>, lead: Book?)] = [:]
        for book in books {
            guard let name = book.series, !name.isEmpty else { continue }
            var entry = groups[name] ?? (0, [], nil)
            entry.count += 1
            entry.authors.formUnion(book.authors)
            if let lead = entry.lead {
                let leadIndex = lead.seriesIndex ?? .greatestFiniteMagnitude
                let index = book.seriesIndex ?? .greatestFiniteMagnitude
                if index < leadIndex || (!lead.hasCover && book.hasCover && index == leadIndex) {
                    entry.lead = book
                }
            } else {
                entry.lead = book
            }
            groups[name] = entry
        }
        return groups.map { LibrarySeriesSummary(name: $0.key, count: $0.value.count, authors: $0.value.authors.sorted(), lead: $0.value.lead) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func formats(in books: [Book]) -> [FormatGroup] {
        var counts: [BookFormat: Int] = [:]
        for book in books { counts[book.format, default: 0] += 1 }
        return counts.map { FormatGroup(format: $0.key, count: $0.value) }
            .sorted { $0.format.displayName < $1.format.displayName }
    }

    static func folderSections(in books: [Book], store: LibraryStore, kidsMode: Bool) -> [LibraryFolderSection] {
        var device: [String: Int] = [:]
        var scanned: [UUID: [String: Int]] = [:]
        var external: [String: Int] = [:]
        for book in books {
            switch book.source {
            case .documents: device[book.folderPath, default: 0] += 1
            case .folder(let id, _): scanned[id, default: [:]][book.folderPath, default: 0] += 1
            case .external: external[book.folderPath, default: 0] += 1
            }
        }
        func groups(_ counts: [String: Int], location: String) -> [FolderGroup] {
            counts.map { FolderGroup(path: $0.key, locationName: location, count: $0.value) }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        var sections: [LibraryFolderSection] = []
        let deviceName = String(localized: "On My iPad")
        if !device.isEmpty || !kidsMode {
            sections.append(LibraryFolderSection(location: .onDevice, title: deviceName, groups: groups(device, location: deviceName)))
        }
        for folder in store.scanFolders {
            let counts = scanned[folder.id] ?? [:]
            if kidsMode && counts.isEmpty { continue }
            sections.append(LibraryFolderSection(location: .scanFolder(folder), title: folder.displayName, groups: groups(counts, location: folder.displayName)))
        }
        if !external.isEmpty {
            let name = String(localized: "Opened in Place")
            sections.append(LibraryFolderSection(location: .external, title: name, groups: groups(external, location: name)))
        }
        return sections
    }

    static func alphabetSections<Item: Identifiable>(_ items: [Item], name: (Item) -> String) -> [LibraryAlphabetSection<Item>] {
        var order: [String] = []
        var buckets: [String: [Item]] = [:]
        for item in items {
            let letter = initial(of: name(item))
            if buckets[letter] == nil { order.append(letter) }
            buckets[letter, default: []].append(item)
        }
        let sortedLetters = order.sorted { lhs, rhs in
            if lhs == "#" { return false }
            if rhs == "#" { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        return sortedLetters.map { LibraryAlphabetSection(letter: $0, items: buckets[$0] ?? []) }
    }

    static func initial(of name: String) -> String {
        guard let first = name.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "#" }
        let folded = String(first).folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current).uppercased()
        guard let scalar = folded.unicodeScalars.first, CharacterSet.letters.contains(scalar) else { return "#" }
        return folded
    }

    static func monogram(for name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" }).filter { !$0.isEmpty }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }
}

struct LibraryAuthorsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode
    @State private var memo = LibraryQueryMemo<Bool, [AuthorGroup]>()

    var body: some View {
        @Bindable var router = router
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let all = memo.value(for: isKidsMode, frozen: router.libraryIsCovered) {
            LibraryGrouping.authors(in: LibraryGrouping.scopedBooks(store: store, kidsMode: isKidsMode))
        }
        let query = router.searchText.libraryTrimmed
        let authors = query.isEmpty ? all : all.filter { $0.name.localizedStandardContains(query) }
        let sections = LibraryGrouping.alphabetSections(authors) { $0.name }
        Group {
            if all.isEmpty {
                ContentUnavailableView {
                    Label("No Authors", systemImage: "person")
                } description: {
                    Text("Authors appear here once your books have author information.")
                }
            } else if authors.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.items) { author in
                                NavigationLink(value: LibraryDestination.author(author.name)) {
                                    LibraryAuthorRow(author: author)
                                }
                            }
                        } header: {
                            Text(section.letter)
                        }
                        .sectionIndexLabel(section.letter)
                    }
                }
                .listStyle(.plain)
                .listSectionIndexVisibility(sections.count > 6 ? .visible : .hidden)
            }
        }
        .navigationTitle(LibrarySection.authors.title)
        .navigationSubtitle(Text("\(all.count) authors"))
        .searchable(text: $router.searchText, prompt: Text("Search Authors"))
    }
}

struct LibraryAuthorRow: View {
    let author: AuthorGroup

    var body: some View {
        HStack(spacing: 14) {
            Text(LibraryGrouping.monogram(for: author.name))
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(LibraryPalette.gradient(for: author.name), in: .circle)
                .accessibilityHidden(true)
            Text(author.name)
                .font(.body.weight(.medium))
                .lineLimit(2)
            Spacer(minLength: 8)
            Text(author.count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(author.name))
        .accessibilityValue(Text("\(author.count) books"))
    }
}

struct LibrarySeriesListView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode
    @State private var memo = LibraryQueryMemo<Bool, [LibrarySeriesSummary]>()

    var body: some View {
        @Bindable var router = router
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let all = memo.value(for: isKidsMode, frozen: router.libraryIsCovered) {
            LibraryGrouping.series(in: LibraryGrouping.scopedBooks(store: store, kidsMode: isKidsMode))
        }
        let query = router.searchText.libraryTrimmed
        let series = query.isEmpty ? all : all.filter { summary in
            summary.name.localizedStandardContains(query) || summary.authors.contains { $0.localizedStandardContains(query) }
        }
        Group {
            if all.isEmpty {
                ContentUnavailableView {
                    Label("No Series", systemImage: "tag")
                } description: {
                    Text("Books that belong to a series are grouped here automatically.")
                }
            } else if series.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List(series) { summary in
                    NavigationLink(value: LibraryDestination.series(summary.name)) {
                        LibrarySeriesRow(summary: summary)
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(LibrarySection.series.title)
        .navigationSubtitle(Text("\(all.count) series"))
        .searchable(text: $router.searchText, prompt: Text("Search Series"))
    }
}

struct LibrarySeriesRow: View {
    let summary: LibrarySeriesSummary

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let lead = summary.lead {
                    BookCoverView(book: lead, cornerRadius: 4)
                } else {
                    Image(systemName: "tag")
                        .font(.title3)
                        .foregroundStyle(RBTheme.accent)
                }
            }
            .frame(width: 42, height: 60)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                if !summary.authors.isEmpty {
                    Text(summary.authors.joined(separator: ", "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(summary.count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(summary.authors.isEmpty ? summary.name : "\(summary.name), \(summary.authors.joined(separator: ", "))"))
        .accessibilityValue(Text("\(summary.count) books"))
    }
}

struct LibraryFormatsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode
    @State private var memo = LibraryQueryMemo<Bool, [FormatGroup]>()

    var body: some View {
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let formats = memo.value(for: isKidsMode, frozen: router.libraryIsCovered) {
            LibraryGrouping.formats(in: LibraryGrouping.scopedBooks(store: store, kidsMode: isKidsMode))
        }
        Group {
            if formats.isEmpty {
                ContentUnavailableView {
                    Label("No Formats", systemImage: LibrarySection.formats.systemImage)
                } description: {
                    Text("Formats appear here once you add books.")
                }
            } else {
                List {
                    Section {
                        ForEach(formats) { group in
                            NavigationLink(value: LibraryDestination.format(group.format)) {
                                LibraryFormatRow(group: group)
                            }
                        }
                    } footer: {
                        Text("RBook reads PDF, EPUB, FB2, MOBI, AZW3, DJVU, DOCX, ODT, RTF, TXT, HTML, Markdown, comic archives and more.")
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(LibrarySection.formats.title)
        .navigationSubtitle(Text("\(formats.count) formats"))
    }
}

struct LibraryFormatRow: View {
    let group: FormatGroup

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: group.format.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(RBTheme.accent.gradient, in: .rect(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            Text(group.format.displayName)
                .font(.body.weight(.medium))
            Spacer(minLength: 8)
            Text(group.count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(group.format.displayName))
        .accessibilityValue(Text("\(group.count) books"))
    }
}

struct LibraryFoldersView: View {
    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.appSettings) private var settings
    @Environment(\.isKidsMode) private var isKidsMode
    @Environment(\.openURL) private var openURL
    @State private var memo = LibraryQueryMemo<Bool, [LibraryFolderSection]>()
    @State private var folderStatus: [UUID: LibraryFolderStatus] = [:]
    @State private var exclusionCandidate: String?

    var body: some View {
        let _ = router.libraryIsCovered || store.libraryObserveContents()
        let sections = memo.value(for: isKidsMode, frozen: router.libraryIsCovered) {
            LibraryGrouping.folderSections(in: LibraryGrouping.scopedBooks(store: store, kidsMode: isKidsMode), store: store, kidsMode: isKidsMode)
        }
        List {
            ForEach(sections) { section in
                Section {
                    if section.groups.isEmpty {
                        Text(emptyMessage(for: section))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(section.groups) { group in
                        NavigationLink(value: LibraryDestination.folder(group)) {
                            LibraryFolderRow(group: group)
                        }
                        .contextMenu {
                            groupMenu(group, in: section)
                        }
                    }
                } header: {
                    header(for: section)
                } footer: {
                    if case .onDevice = section.location {
                        Text("Books you place in Files › On My iPad › RBook appear here automatically.")
                    }
                }
            }
            if !isKidsMode {
                scanFoldersSection
                if !settings.scanExclusions.isEmpty {
                    exclusionsSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(LibrarySection.folders.title)
        .toolbar {
            if !isKidsMode {
                if store.isScanning {
                    ToolbarItem(placement: .primaryAction) {
                        LibraryBusyIndicator()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        LibraryScanScheduler.scanWhenIdle(store)
                    } label: {
                        Label("Scan Now", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isScanning)
                    .help(Text("Scan Now"))
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    LibraryAddMenu()
                }
            }
        }
        .refreshable {
            await store.scan()
        }
        .task(id: LibraryFolderProbeKey(ids: store.scanFolders.map(\.id), lastScan: store.lastScanAt)) {
            let status = await LibraryFolderProbe.probe(store.scanFolders)
            guard !Task.isCancelled else { return }
            folderStatus = status
        }
        .alert(exclusionTitle, isPresented: exclusionPresented, presenting: exclusionCandidate) { path in
            Button("Exclude") {
                exclude(path)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Books in this folder will no longer appear in the library. The files stay where they are, and you can include the folder again at any time.")
        }
    }

    private var scanFoldersSection: some View {
        let counts = scanFolderCounts
        let scope = settings.scanScope
        return Section {
            LibraryDeviceFolderRow(scope: scope)
            ForEach(store.scanFolders) { folder in
                LibraryScanFolderRow(
                    folder: folder,
                    count: counts[folder.id] ?? 0,
                    isAvailable: folderStatus[folder.id]?.isAvailable ?? true,
                    isScanned: scope != .downloads)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            center.scanFolderRemovalID = folder.id
                        } label: {
                            Label("Remove Folder", systemImage: "folder.badge.minus")
                        }
                        .tint(.red)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            LibraryScanScheduler.scanWhenIdle(store)
                        } label: {
                            Label("Scan Now", systemImage: "arrow.clockwise")
                        }
                        .tint(RBTheme.accent)
                    }
                    .contextMenu {
                        Button("Scan Now", systemImage: "arrow.clockwise") {
                            LibraryScanScheduler.scanWhenIdle(store)
                        }
                        .disabled(store.isScanning)
                        Divider()
                        Button("Remove Folder…", systemImage: "folder.badge.minus", role: .destructive) {
                            center.scanFolderRemovalID = folder.id
                        }
                    }
                    .accessibilityAction(named: Text("Scan Now")) {
                        LibraryScanScheduler.scanWhenIdle(store)
                    }
                    .accessibilityAction(named: Text("Remove Folder")) {
                        center.scanFolderRemovalID = folder.id
                    }
            }
            Button {
                router.isFolderPickerPresented = true
            } label: {
                Label("Add Folder…", systemImage: "folder.badge.plus")
            }
            Button {
                if let url = LibrarySystemSettings.url { openURL(url) }
            } label: {
                HStack(spacing: 8) {
                    Label("Scanning Options", systemImage: "gear")
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .foregroundStyle(.primary)
            .accessibilityHint(Text("Opens RBook settings in the Settings app"))
        } header: {
            Text("Scanned Folders")
        } footer: {
            Text("Add folders from iCloud Drive, external drives or other apps. RBook remembers access and rescans them for new books. Removing a folder takes its books out of the library without deleting the files. Scan Area and other scanning options are in the Settings app.")
        }
    }

    private var exclusionsSection: some View {
        Section {
            ForEach(uniqueExclusions, id: \.self) { exclusion in
                LibraryExclusionRow(exclusion: exclusion)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button {
                            include([exclusion])
                        } label: {
                            Label("Include in Scanning", systemImage: "eye")
                        }
                        .tint(RBTheme.accent)
                    }
                    .contextMenu {
                        Button("Include in Scanning", systemImage: "eye") {
                            include([exclusion])
                        }
                    }
                    .accessibilityAction(named: Text("Include in Scanning")) {
                        include([exclusion])
                    }
            }
        } header: {
            Text("Excluded from Scanning")
        } footer: {
            Text("Folders with these names or paths are skipped when RBook scans for books.")
        }
    }

    @ViewBuilder
    private func groupMenu(_ group: FolderGroup, in section: LibraryFolderSection) -> some View {
        if !isKidsMode && LibraryScanExclusions.canExclude(group, in: section) {
            let matches = LibraryScanExclusions.matching(path: group.path, in: settings.scanExclusions)
            if matches.isEmpty {
                Button("Exclude from Scanning", systemImage: "eye.slash") {
                    exclusionCandidate = LibraryScanExclusions.normalize(group.path)
                }
            } else {
                Button("Include in Scanning", systemImage: "eye") {
                    include(matches)
                }
            }
        }
    }

    private var uniqueExclusions: [String] {
        var seen = Set<String>()
        return settings.scanExclusions.filter { seen.insert($0).inserted }
    }

    private var scanFolderCounts: [UUID: Int] {
        var counts: [UUID: Int] = [:]
        for book in store.books where book.isVisible {
            if case .folder(let id, _) = book.source {
                counts[id, default: 0] += 1
            }
        }
        return counts
    }

    private var exclusionPresented: Binding<Bool> {
        Binding {
            exclusionCandidate != nil
        } set: { presented in
            if !presented { exclusionCandidate = nil }
        }
    }

    private var exclusionTitle: Text {
        let name = exclusionCandidate.map { ($0 as NSString).lastPathComponent } ?? ""
        return Text("Exclude “\(name)” from Scanning?")
    }

    private func exclude(_ path: String) {
        guard let normalized = LibraryScanExclusions.normalize(path) else { return }
        if settings.scanExclusions.contains(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
            LibraryScanScheduler.scanWhenIdle(store)
        } else {
            withAnimation(.snappy) {
                settings.scanExclusions.append(normalized)
            }
        }
        router.showToast(String(localized: "“\((normalized as NSString).lastPathComponent)” will be skipped when scanning"))
    }

    private func include(_ exclusions: [String]) {
        guard !exclusions.isEmpty else { return }
        let removed = Set(exclusions)
        let before = settings.scanExclusions
        withAnimation(.snappy) {
            settings.scanExclusions.removeAll { removed.contains($0) }
        }
        if settings.scanExclusions == before {
            LibraryScanScheduler.scanWhenIdle(store)
        }
        if exclusions.count == 1, let only = exclusions.first {
            router.showToast(String(localized: "“\((only as NSString).lastPathComponent)” will be scanned again"))
        } else {
            router.showToast(String(localized: "\(exclusions.count) folders will be scanned again"))
        }
    }

    private func emptyMessage(for section: LibraryFolderSection) -> String {
        switch section.location {
        case .onDevice: return String(localized: "No books on this iPad yet.")
        case .scanFolder: return String(localized: "No books found in this folder.")
        case .external: return String(localized: "No books opened in place.")
        }
    }

    @ViewBuilder
    private func header(for section: LibraryFolderSection) -> some View {
        HStack(spacing: 8) {
            switch section.location {
            case .onDevice:
                Label(section.title, systemImage: "ipad")
            case .scanFolder:
                Label(section.title, systemImage: "folder.badge.gearshape")
            case .external:
                Label(section.title, systemImage: "arrow.up.forward.app")
            }
            Spacer(minLength: 8)
            if case .scanFolder(let folder) = section.location, !isKidsMode {
                Menu {
                    Button("Scan Now", systemImage: "arrow.clockwise") {
                        LibraryScanScheduler.scanWhenIdle(store)
                    }
                    .disabled(store.isScanning)
                    Button("Remove Folder…", systemImage: "folder.badge.minus", role: .destructive) {
                        center.scanFolderRemovalID = folder.id
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.body)
                }
                .accessibilityLabel(Text("Folder Options"))
            }
        }
    }
}

struct LibraryFolderRow: View {
    let group: FolderGroup

    var body: some View {
        let name = group.path.isEmpty ? group.locationName : (group.path as NSString).lastPathComponent
        HStack(spacing: 14) {
            Image(systemName: "folder.fill")
                .font(.title3)
                .foregroundStyle(RBTheme.accent)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if !group.path.isEmpty && group.path != name {
                    Text(group.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            Spacer(minLength: 8)
            Text(group.count, format: .number)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(group.path.isEmpty ? name : group.path))
        .accessibilityValue(Text("\(group.count) books"))
    }
}
