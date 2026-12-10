import SwiftUI
import UniformTypeIdentifiers
import Synchronization

nonisolated struct LibraryBackupEntry: Identifiable, Hashable, Sendable {
    var url: URL
    var date: Date
    var isAuto: Bool
    var fileSize: Int64?
    var bookCount: Int?
    var annotationCount: Int?
    var isReadable: Bool

    var id: URL { url }

    init(url: URL, date: Date, isAuto: Bool, fileSize: Int64? = nil, bookCount: Int? = nil, annotationCount: Int? = nil, isReadable: Bool = true) {
        self.url = url
        self.date = date
        self.isAuto = isAuto
        self.fileSize = fileSize
        self.bookCount = bookCount
        self.annotationCount = annotationCount
        self.isReadable = isReadable
    }

    init(info: BackupInfo) {
        self.init(url: info.url, date: info.date, isAuto: info.isAuto)
    }

    var backupInfo: BackupInfo {
        BackupInfo(url: url, date: date, isAuto: isAuto, bookCount: bookCount ?? 0)
    }
}

nonisolated enum LibraryBackupInspector {
    private struct Summary: Decodable {
        var createdAt: Date
        var isAuto: Bool
        var snapshot: Snapshot
    }

    private struct Snapshot: Decodable {
        var books: [BookStub]
    }

    private struct BookStub: Decodable {
        var annotationCount: Int

        enum CodingKeys: String, CodingKey {
            case annotations
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let annotations = try? container.decodeIfPresent([Empty].self, forKey: .annotations)
            annotationCount = annotations?.count ?? 0
        }
    }

    private struct Empty: Decodable {
        init(from decoder: any Decoder) throws {}
    }

    private struct CacheKey: Hashable {
        var path: String
        var modified: Date?
        var size: Int64
    }

    private static let cache = Mutex<[CacheKey: LibraryBackupEntry]>([:])

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    @concurrent static func inspect(_ infos: [BackupInfo]) async -> [LibraryBackupEntry] {
        infos.map { inspect($0) }
    }

    @concurrent static func isValidBackup(at url: URL) async -> Bool {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return (try? decoder().decode(Summary.self, from: data)) != nil
    }

    private static func inspect(_ info: BackupInfo) -> LibraryBackupEntry {
        let values = try? info.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let key = CacheKey(path: info.url.path, modified: values?.contentModificationDate, size: size)
        if let cached = cache.withLock({ $0[key] }) {
            return cached
        }
        var entry = LibraryBackupEntry(info: info)
        entry.fileSize = size
        if let data = try? Data(contentsOf: info.url, options: .mappedIfSafe),
           let summary = try? decoder().decode(Summary.self, from: data) {
            entry.date = summary.createdAt
            entry.isAuto = summary.isAuto
            entry.bookCount = summary.snapshot.books.count
            entry.annotationCount = summary.snapshot.books.reduce(0) { $0 + $1.annotationCount }
            entry.isReadable = true
        } else {
            entry.isReadable = false
        }
        cache.withLock { $0[key] = entry }
        return entry
    }
}

struct LibraryBackupAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

struct LibraryBackupBanner: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let isError: Bool
}

struct LibraryBackupsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.libraryStore) private var store
    @Environment(\.appSettings) private var settings
    @Environment(\.openURL) private var openURL

    @State private var entries: [LibraryBackupEntry] = []
    @State private var isLoading = true
    @State private var isImporterPresented = false
    @State private var isDeleteAllPresented = false
    @State private var isWorking = false
    @State private var alert: LibraryBackupAlert?
    @State private var importedEntry: LibraryBackupEntry?
    @State private var banner: LibraryBackupBanner?
    @State private var feedbackTrigger = 0
    @State private var reloadGeneration = 0

    init() {}

    var body: some View {
        NavigationStack {
            Form {
                actionsSection
                backupsSection
                automaticSection
                if !entries.isEmpty {
                    deleteAllSection
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Backups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bannerView
            }
            .alert(
                "Backup Imported",
                isPresented: Binding(get: { importedEntry != nil }, set: { if !$0 { importedEntry = nil } }),
                presenting: importedEntry
            ) { entry in
                Button("Restore Library and Settings") {
                    restore(entry, includeSettings: true)
                }
                Button("Restore Library Only") {
                    restore(entry, includeSettings: false)
                }
                Button("Later", role: .cancel) {}
            } message: { entry in
                Text("Restore reading data from the backup made on \(entry.date.formatted(date: .long, time: .shortened))?")
            }
        }
        .task {
            await reload()
        }
        .fileImporter(isPresented: $isImporterPresented, allowedContentTypes: [.json, .data]) { result in
            Task { await importBackup(result) }
        }
        .alert(
            alert?.title ?? "",
            isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } }),
            presenting: alert
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
        .sensoryFeedback(.success, trigger: feedbackTrigger)
        .presentationSizing(.form)
    }

    private var actionsSection: some View {
        Section {
            Button(action: createBackup) {
                Label("Create Backup Now", systemImage: "plus.circle.fill")
            }
            .disabled(isWorking)
            Button {
                isImporterPresented = true
            } label: {
                Label("Import Backup File…", systemImage: "square.and.arrow.down")
            }
            .disabled(isWorking)
        } footer: {
            Text("Backups contain your reading positions, bookmarks, highlights, notes, reviews, collections and settings, but not the book files themselves.")
        }
    }

    private var backupsSection: some View {
        Section {
            if entries.isEmpty {
                if isLoading {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                } else {
                    Text("No Backups")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(entries) { entry in
                    LibraryBackupRow(
                        entry: entry,
                        onRestore: { includeSettings in restore(entry, includeSettings: includeSettings) },
                        onDelete: { delete(entry) }
                    )
                }
            }
        } header: {
            Text("Backups on This iPad")
        } footer: {
            Text("Backups are stored in Files › On My iPad › RBook › Backups.")
        }
    }

    private var automaticSection: some View {
        Section {
            LabeledContent("Automatic Backups") {
                Text(settings.autoBackup ? String(localized: "On") : String(localized: "Off"))
            }
            Button {
                if let url = LibrarySystemSettings.url { openURL(url) }
            } label: {
                HStack(spacing: 8) {
                    Label("Change in Settings", systemImage: "gear")
                    Spacer(minLength: 8)
                    Image(systemName: "arrow.up.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .accessibilityHint(Text("Opens RBook settings in the Settings app"))
        } footer: {
            if let last = settings.lastAutoBackupAt {
                Text("RBook makes an automatic backup once a day and keeps the five most recent ones. Last automatic backup: \(last.formatted(date: .abbreviated, time: .shortened)).")
            } else {
                Text("RBook makes an automatic backup once a day and keeps the five most recent ones.")
            }
        }
    }

    private var deleteAllSection: some View {
        Section {
            Button(role: .destructive) {
                isDeleteAllPresented = true
            } label: {
                Label("Delete All Backups", systemImage: "trash")
                    .foregroundStyle(.red)
            }
            .confirmationDialog("Delete All Backups?", isPresented: $isDeleteAllPresented, titleVisibility: .visible) {
                Button("Delete All Backups", role: .destructive) {
                    store.deleteAllBackups()
                    withAnimation { entries = [] }
                    Task { await reload() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(entries.count) backups will be deleted from this iPad. This can’t be undone.")
            }
        }
    }

    @ViewBuilder
    private var bannerView: some View {
        ZStack {
            if let banner {
                HStack(spacing: 10) {
                    Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(banner.isError ? Color.orange : RBTheme.accent)
                        .accessibilityHidden(true)
                    Text(banner.message)
                        .font(.subheadline.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular.interactive(), in: .capsule)
                .onTapGesture { self.banner = nil }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .id(banner.id)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: banner)
        .task(id: banner?.id) {
            guard let banner else { return }
            AccessibilityNotification.Announcement(banner.message).post()
            try? await Task.sleep(for: .seconds(banner.isError ? 5 : 3.5))
            guard !Task.isCancelled, self.banner?.id == banner.id else { return }
            self.banner = nil
        }
    }

    private func reload() async {
        reloadGeneration += 1
        let generation = reloadGeneration
        let infos = store.backups()
        if entries.isEmpty {
            entries = infos.map(LibraryBackupEntry.init(info:))
        }
        let detailed = await LibraryBackupInspector.inspect(infos)
        guard generation == reloadGeneration else { return }
        withAnimation {
            entries = detailed.sorted { $0.date > $1.date }
        }
        isLoading = false
    }

    private func createBackup() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await store.createBackup(isAuto: false)
                feedbackTrigger += 1
                banner = LibraryBackupBanner(message: String(localized: "Backup Created"), isError: false)
                await reload()
            } catch {
                alert = LibraryBackupAlert(title: String(localized: "Could Not Create Backup"), message: error.localizedDescription)
            }
        }
    }

    private func delete(_ entry: LibraryBackupEntry) {
        store.deleteBackup(entry.backupInfo)
        withAnimation {
            entries.removeAll { $0.id == entry.id }
        }
        Task { await reload() }
    }

    private func restore(_ entry: LibraryBackupEntry, includeSettings: Bool) {
        let kidsModeBookID = settings.kidsModeBookID
        let parentalControlEnabled = settings.parentalControlEnabled
        do {
            let count = try store.restoreBackup(at: entry.url, restoreSettings: includeSettings)
            if includeSettings {
                settings.kidsModeBookID = kidsModeBookID
                settings.parentalControlEnabled = parentalControlEnabled
            }
            LibraryScanScheduler.scanWhenIdle(store)
            feedbackTrigger += 1
            banner = LibraryBackupBanner(message: String(localized: "Reading data for \(count) books was restored."), isError: false)
        } catch {
            banner = LibraryBackupBanner(message: String(localized: "Could not restore the backup. \(error.localizedDescription)"), isError: true)
        }
    }

    private func importBackup(_ result: Result<URL, Error>) async {
        let url: URL
        switch result {
        case .failure(let error):
            let nsError = error as NSError
            if !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                alert = LibraryBackupAlert(title: String(localized: "Could Not Import Backup"), message: error.localizedDescription)
            }
            return
        case .success(let picked):
            url = picked
        }
        isWorking = true
        defer { isWorking = false }
        guard await LibraryBackupInspector.isValidBackup(at: url) else {
            alert = LibraryBackupAlert(
                title: String(localized: "Not an RBook Backup"),
                message: String(localized: "“\(url.lastPathComponent)” can’t be read as an RBook backup.")
            )
            return
        }
        let backupsFolder = FileLocations.backups.standardizedFileURL.resolvingSymlinksInPath().path
        let pickedFolder = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
        var destination = url
        if pickedFolder != backupsFolder || url.pathExtension.lowercased() != "rbbackup" {
            do {
                destination = try store.importBackupFile(from: url)
                if destination.pathExtension.lowercased() != "rbbackup" {
                    let base = destination.deletingPathExtension().lastPathComponent
                    let target = FileLocations.uniqueURL(for: "\(base).rbbackup", in: FileLocations.backups)
                    try FileManager.default.moveItem(at: destination, to: target)
                    destination = target
                }
            } catch {
                alert = LibraryBackupAlert(title: String(localized: "Could Not Import Backup"), message: error.localizedDescription)
                return
            }
        }
        let inspected = await LibraryBackupInspector.inspect([BackupInfo(url: destination, date: .now, isAuto: false, bookCount: 0)])
        await reload()
        importedEntry = inspected.first ?? LibraryBackupEntry(url: destination, date: .now, isAuto: false)
    }
}

private struct LibraryBackupRow: View {
    let entry: LibraryBackupEntry
    let onRestore: (Bool) -> Void
    let onDelete: () -> Void
    @State private var isRestoreDialogPresented = false
    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 34

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.isAuto ? "clock.arrow.circlepath" : "archivebox.fill")
                .font(.system(size: badgeSize * 0.5, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: badgeSize, height: badgeSize)
                .background(badgeColor.gradient, in: .rect(cornerRadius: badgeSize * 0.27, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.date.formatted(date: .long, time: .omitted))
                    .font(.body.weight(.medium))
                Text(detailLine)
                    .font(.footnote)
                    .foregroundStyle(entry.isReadable ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.orange))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            ShareLink(item: entry.url, preview: SharePreview(Text("RBook Backup"), image: Image(systemName: "archivebox"))) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body.weight(.medium))
                    .frame(width: 36, height: 36)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .hoverEffect(.highlight)
            .accessibilityLabel(Text("Share Backup"))
            .help(Text("Share Backup"))
            Button("Restore") {
                isRestoreDialogPresented = true
            }
            .buttonStyle(.glass)
            .disabled(!entry.isReadable)
            .confirmationDialog("Restore Backup?", isPresented: $isRestoreDialogPresented, titleVisibility: .visible) {
                Button("Restore Library and Settings") { onRestore(true) }
                Button("Restore Library Only") { onRestore(false) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Reading positions, bookmarks, highlights, notes and collections from this backup will be merged into your library.")
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .contextMenu {
            Button {
                isRestoreDialogPresented = true
            } label: {
                Label("Restore…", systemImage: "arrow.counterclockwise")
            }
            .disabled(!entry.isReadable)
            ShareLink(item: entry.url, preview: SharePreview(Text("RBook Backup"), image: Image(systemName: "archivebox"))) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(entry.date.formatted(date: .long, time: .shortened)), \(kindTitle)"))
    }

    private var badgeColor: Color {
        guard entry.isReadable else { return .orange }
        return entry.isAuto ? .green : RBTheme.accent
    }

    private var kindTitle: String {
        entry.isAuto ? String(localized: "Automatic") : String(localized: "Manual")
    }

    private var detailLine: String {
        guard entry.isReadable else {
            return String(localized: "Damaged or unsupported file")
        }
        var parts = [entry.date.formatted(date: .omitted, time: .shortened), kindTitle]
        if let count = entry.bookCount {
            parts.append(String(localized: "\(count) books"))
        }
        if let notes = entry.annotationCount, notes > 0 {
            parts.append(String(localized: "\(notes) highlights"))
        }
        if let size = entry.fileSize, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }
}
