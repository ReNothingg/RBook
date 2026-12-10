import Foundation
import Observation
import UIKit

nonisolated struct LibrarySnapshot: Codable, Sendable {
    var version: Int = 1
    var books: [Book]
    var collections: [BookCollection]
    var scanFolders: [ScanFolder]
}

nonisolated struct BackupFile: Codable, Sendable {
    var version: Int = 1
    var createdAt: Date
    var isAuto: Bool
    var snapshot: LibrarySnapshot
    var settings: Data?
}

nonisolated struct BackupInfo: Identifiable, Hashable, Sendable {
    var url: URL
    var date: Date
    var isAuto: Bool
    var bookCount: Int
    var id: URL { url }
}

nonisolated struct DiscoveredFile: Sendable {
    var url: URL
    var source: BookSource
    var format: BookFormat
    var size: Int64
    var modified: Date?
    var key: String
    var fingerprint: String? = nil
}

nonisolated struct ScanPlan: Sendable {
    var scope: ScanScope
    var exclusions: [String]
    var txtDetection: TXTDetection
    var showHidden: Bool
    var folders: [ScanFolder]
}

nonisolated struct ScanOutcome: Sendable {
    var files: [DiscoveredFile]
    var scannedRoots: Set<String>
}

nonisolated struct ExtractedMetadata: Sendable {
    var bookID: UUID
    var metadata: BookMetadata?
    var fingerprint: String
    var coverSaved: Bool
}

nonisolated final class ScanTraversalState: @unchecked Sendable {
    private let lock = NSLock()
    private var failed = false
    var completed: Bool { lock.withLock { !failed } }
    func fail() { lock.withLock { failed = true } }
}

@Observable
final class LibraryStore {
    static let shared = LibraryStore()

    private(set) var books: [Book] = [] {
        didSet { if !preservesBookIndices { rebuildIndex() } }
    }
    private(set) var collections: [BookCollection] = []
    private(set) var scanFolders: [ScanFolder] = []
    private(set) var isScanning = false
    private(set) var backgroundTaskCount = 0
    private(set) var lastScanAt: Date?
    private(set) var revision = 0
    var lastError: String?

    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let coverCache = NSCache<NSUUID, UIImage>()
    @ObservationIgnored private var changeHandlers: [([Book]) -> Void] = []
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var didLoad = false
    @ObservationIgnored private var preservesBookIndices = false
    @ObservationIgnored private var savedRevision = -1
    @ObservationIgnored private let persistenceURL: URL
    @ObservationIgnored private var autoBackupTask: Task<Void, Never>?

    init(settings: AppSettings = .shared, loadFromDisk: Bool = true, persistenceURL: URL = FileLocations.libraryFile) {
        self.settings = settings
        self.persistenceURL = persistenceURL
        coverCache.countLimit = 300
        coverCache.totalCostLimit = 64 * 1024 * 1024
        if loadFromDisk { load() }
    }

    func addChangeHandler(_ handler: @escaping ([Book]) -> Void) {
        changeHandlers.append(handler)
    }

    // MARK: Lookup

    func book(id: UUID) -> Book? {
        guard let i = indexByID[id], books.indices.contains(i) else { return nil }
        return books[i]
    }

    func collection(id: UUID) -> BookCollection? {
        collections.first { $0.id == id }
    }

    private func rebuildIndex() {
        var map: [UUID: Int] = [:]
        map.reserveCapacity(books.count)
        for (i, b) in books.enumerated() { map[b.id] = i }
        indexByID = map
    }

    // MARK: Queries

    var visibleBooks: [Book] { books.filter(\.isVisible) }

    var readingNow: [Book] {
        books.filter(\.isReadingNow).sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
    }

    var favorites: [Book] { visibleBooks.filter(\.isFavorite) }

    var toRead: [Book] { visibleBooks.filter { $0.status == .toRead } }

    var finished: [Book] {
        visibleBooks.filter { $0.status == .finished }.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
    }

    var trash: [Book] {
        books.filter { $0.trashedAt != nil }.sorted { ($0.trashedAt ?? .distantPast) > ($1.trashedAt ?? .distantPast) }
    }

    var downloads: [Book] {
        visibleBooks.filter { book in
            if book.origin != .scanned { return true }
            if case .documents(let path) = book.source {
                return path.hasPrefix("Downloads/") || path.hasPrefix("Inbox/")
            }
            return false
        }.sorted { $0.addedAt > $1.addedAt }
    }

    var kidsBooks: [Book] { visibleBooks.filter(\.isKidsAllowed) }

    var authors: [AuthorGroup] {
        var counts: [String: Int] = [:]
        for b in visibleBooks {
            for a in b.authors where !a.isEmpty { counts[a, default: 0] += 1 }
        }
        return counts.map { AuthorGroup(name: $0.key, count: $0.value) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var series: [SeriesGroup] {
        var groups: [String: (Int, Set<String>)] = [:]
        for b in visibleBooks {
            guard let s = b.series, !s.isEmpty else { continue }
            var entry = groups[s] ?? (0, [])
            entry.0 += 1
            entry.1.formUnion(b.authors)
            groups[s] = entry
        }
        return groups.map { SeriesGroup(name: $0.key, count: $0.value.0, authors: $0.value.1.sorted()) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var formats: [FormatGroup] {
        var counts: [BookFormat: Int] = [:]
        for b in visibleBooks { counts[b.format, default: 0] += 1 }
        return counts.map { FormatGroup(format: $0.key, count: $0.value) }
            .sorted { $0.format.displayName < $1.format.displayName }
    }

    var folders: [FolderGroup] {
        var counts: [String: (String, String, Int)] = [:]
        for b in visibleBooks {
            let location = locationName(for: b.source)
            let path = b.folderPath
            let key = location + "/" + path
            var entry = counts[key] ?? (location, path, 0)
            entry.2 += 1
            counts[key] = entry
        }
        return counts.values.map { FolderGroup(path: $0.1, locationName: $0.0, count: $0.2) }
            .sorted { ($0.locationName + $0.path).localizedStandardCompare($1.locationName + $1.path) == .orderedAscending }
    }

    func locationName(for source: BookSource) -> String {
        switch source {
        case .documents: return String(localized: "On My iPad")
        case .folder(let id, _): return scanFolders.first { $0.id == id }?.displayName ?? String(localized: "Folder")
        case .external: return String(localized: "Opened in Place")
        }
    }

    func books(byAuthor author: String) -> [Book] {
        visibleBooks.filter { $0.authors.contains(author) }
    }

    func books(inSeries name: String) -> [Book] {
        visibleBooks.filter { $0.series == name }.sorted {
            ($0.seriesIndex ?? .greatestFiniteMagnitude, $0.title) < ($1.seriesIndex ?? .greatestFiniteMagnitude, $1.title)
        }
    }

    func books(inCollection id: UUID) -> [Book] {
        visibleBooks.filter { $0.collectionIDs.contains(id) }
    }

    func books(format: BookFormat) -> [Book] {
        visibleBooks.filter { $0.format == format }
    }

    func books(inFolder group: FolderGroup) -> [Book] {
        visibleBooks.filter { locationName(for: $0.source) == group.locationName && $0.folderPath == group.path }
    }

    func count(inCollection id: UUID) -> Int {
        visibleBooks.reduce(0) { $0 + ($1.collectionIDs.contains(id) ? 1 : 0) }
    }

    func search(_ query: String, in source: [Book]? = nil) -> [Book] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = source ?? visibleBooks
        guard !q.isEmpty else { return base }
        return base.filter { b in
            b.title.localizedStandardContains(q)
                || b.authors.contains { $0.localizedStandardContains(q) }
                || (b.series?.localizedStandardContains(q) ?? false)
                || b.fileName.localizedStandardContains(q)
        }
    }

    func sorted(_ list: [Book], by order: LibrarySortOrder, ascending: Bool) -> [Book] {
        let sortedList: [Book]
        switch order {
        case .recentlyOpened:
            sortedList = list.sorted { ($0.lastOpenedAt ?? $0.addedAt) < ($1.lastOpenedAt ?? $1.addedAt) }
        case .title:
            sortedList = list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author:
            sortedList = list.sorted { ($0.authors.first ?? "\u{FFFF}").localizedStandardCompare($1.authors.first ?? "\u{FFFF}") == .orderedAscending }
        case .dateAdded:
            sortedList = list.sorted { $0.addedAt < $1.addedAt }
        case .fileSize:
            sortedList = list.sorted { $0.fileSize < $1.fileSize }
        case .format:
            sortedList = list.sorted { ($0.format.displayName, $0.title) < ($1.format.displayName, $1.title) }
        case .progress:
            sortedList = list.sorted { $0.progress < $1.progress }
        case .fileName:
            sortedList = list.sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
        }
        return ascending ? sortedList : sortedList.reversed()
    }

    var totalDocuments: Int { visibleBooks.count }
    var totalAuthors: Int { authors.count }
    var totalSeries: Int { series.count }

    // MARK: Mutations

    func update(_ id: UUID, _ mutate: (inout Book) -> Void) {
        guard let i = indexByID[id], books.indices.contains(i) else { return }
        var b = books[i]
        mutate(&b)
        guard b != books[i] else { return }
        preservesBookIndices = b.id == id
        books[i] = b
        preservesBookIndices = false
        scheduleSave()
    }

    func updateMany(_ ids: some Sequence<UUID>, _ mutate: (inout Book) -> Void) {
        var copy = books
        for id in ids {
            guard let i = indexByID[id], copy.indices.contains(i) else { continue }
            mutate(&copy[i])
        }
        books = copy
        scheduleSave()
    }

    func toggleFavorite(_ id: UUID) {
        update(id) { $0.isFavorite.toggle() }
    }

    func setFavorite(_ value: Bool, for ids: [UUID]) {
        updateMany(ids) { $0.isFavorite = value }
    }

    func setStatus(_ status: ReadingStatus, for ids: [UUID]) {
        updateMany(ids) { b in
            b.status = status
            b.finishedAt = status == .finished ? .now : nil
        }
    }

    func toggleStatus(_ status: ReadingStatus, for id: UUID) {
        guard let b = book(id: id) else { return }
        setStatus(b.status == status ? .none : status, for: [id])
    }

    func markOpened(_ id: UUID) {
        update(id) { $0.lastOpenedAt = .now }
        settings.lastOpenedBookID = id
    }

    func removeFromReadingNow(_ ids: [UUID]) {
        updateMany(ids) { $0.lastOpenedAt = nil }
    }

    func savePosition(_ id: UUID, locator: ReaderLocator, pageCount: Int? = nil) {
        guard locator.progression.isFinite, locator.offset.isFinite else { return }
        update(id) { b in
            b.position = locator
            b.progress = min(max(locator.progression, 0), 1)
            if let pageCount { b.pageCount = pageCount }
        }
    }

    func addReadingTime(_ seconds: TimeInterval, to id: UUID) {
        guard settings.readingStatisticsEnabled, seconds.isFinite, seconds > 0 else { return }
        update(id) { $0.readingTime += seconds }
    }

    func addBookmark(_ bookmark: Bookmark, to id: UUID) {
        update(id) { $0.bookmarks.append(bookmark) }
    }

    func removeBookmark(_ bookmarkID: UUID, from id: UUID) {
        update(id) { $0.bookmarks.removeAll { $0.id == bookmarkID } }
    }

    func renameBookmark(_ bookmarkID: UUID, in id: UUID, title: String) {
        update(id) { b in
            if let i = b.bookmarks.firstIndex(where: { $0.id == bookmarkID }) { b.bookmarks[i].title = title }
        }
    }

    func addAnnotation(_ annotation: Annotation, to id: UUID) {
        update(id) { $0.annotations.append(annotation) }
    }

    func updateAnnotation(_ annotation: Annotation, in id: UUID) {
        update(id) { b in
            if let i = b.annotations.firstIndex(where: { $0.id == annotation.id }) {
                var a = annotation
                a.modifiedAt = .now
                b.annotations[i] = a
            }
        }
    }

    func removeAnnotation(_ annotationID: UUID, from id: UUID) {
        update(id) { $0.annotations.removeAll { $0.id == annotationID } }
    }

    func setReview(_ review: BookReview?, for id: UUID) {
        update(id) { $0.review = review }
    }

    func updateMetadata(_ id: UUID, title: String, authors: [String], series: String?, seriesIndex: Double?) {
        update(id) { b in
            b.title = title
            b.authors = authors
            b.series = (series?.isEmpty ?? true) ? nil : series
            b.seriesIndex = seriesIndex
            b.metadataEdited = true
        }
    }

    func setKidsAllowed(_ allowed: Bool, for ids: [UUID]) {
        updateMany(ids) { $0.isKidsAllowed = allowed }
    }

    func setCover(_ imageData: Data, for id: UUID) {
        guard let jpeg = ImageDownscaler.jpegThumbnail(from: imageData, maxPixelSize: 900) else { return }
        try? jpeg.write(to: FileLocations.cover(for: id), options: .atomic)
        coverCache.removeObject(forKey: id as NSUUID)
        update(id) { $0.hasCover = true }
    }

    // MARK: Collections

    @discardableResult
    func createCollection(named name: String, symbol: String = "books.vertical") -> BookCollection {
        let c = BookCollection(name: name, symbol: symbol)
        collections.append(c)
        scheduleSave()
        return c
    }

    func renameCollection(_ id: UUID, to name: String) {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[i].name = name
        scheduleSave()
    }

    func setCollectionSymbol(_ id: UUID, symbol: String) {
        guard let i = collections.firstIndex(where: { $0.id == id }) else { return }
        collections[i].symbol = symbol
        scheduleSave()
    }

    func deleteCollection(_ id: UUID) {
        collections.removeAll { $0.id == id }
        var copy = books
        for i in copy.indices where copy[i].collectionIDs.contains(id) {
            copy[i].collectionIDs.remove(id)
        }
        books = copy
        scheduleSave()
    }

    func toggleCollection(_ collectionID: UUID, for bookID: UUID) {
        update(bookID) { b in
            if b.collectionIDs.contains(collectionID) { b.collectionIDs.remove(collectionID) } else { b.collectionIDs.insert(collectionID) }
        }
    }

    func setCollection(_ collectionID: UUID, member: Bool, for ids: [UUID]) {
        updateMany(ids) { b in
            if member { b.collectionIDs.insert(collectionID) } else { b.collectionIDs.remove(collectionID) }
        }
    }

    // MARK: Trash

    func moveToTrash(_ ids: [UUID]) {
        updateMany(ids) { $0.trashedAt = .now }
    }

    func restoreFromTrash(_ ids: [UUID]) {
        updateMany(ids) { $0.trashedAt = nil }
    }

    func deletePermanently(_ ids: [UUID]) {
        let targets = ids.compactMap { book(id: $0) }
        for b in targets {
            switch b.source {
            case .documents, .folder:
                if let access = fileAccess(for: b) {
                    try? FileManager.default.removeItem(at: access.url)
                }
            case .external:
                break
            }
            try? FileManager.default.removeItem(at: FileLocations.cover(for: b.id))
            try? FileManager.default.removeItem(at: FileLocations.drawings.appendingPathComponent(b.id.uuidString))
            coverCache.removeObject(forKey: b.id as NSUUID)
        }
        let idSet = Set(ids)
        books.removeAll { idSet.contains($0.id) }
        scheduleSave()
    }

    func emptyTrash() {
        deletePermanently(trash.map(\.id))
    }

    // MARK: File access

    func resolveFolderURL(_ folder: ScanFolder) -> URL? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale, url.startAccessingSecurityScopedResource() {
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil),
               let i = scanFolders.firstIndex(where: { $0.id == folder.id }) {
                scanFolders[i].bookmark = fresh
                scheduleSave()
            }
            url.stopAccessingSecurityScopedResource()
        }
        return url
    }

    func fileAccess(for book: Book) -> ScopedFileAccess? {
        switch book.source {
        case .documents(let path):
            let url = FileLocations.documents.appendingPathComponent(path)
            return ScopedFileAccess(url: url, scopedURLs: [])
        case .folder(let folderID, let path):
            guard let folder = scanFolders.first(where: { $0.id == folderID }), let root = resolveFolderURL(folder) else { return nil }
            let started = root.startAccessingSecurityScopedResource()
            return ScopedFileAccess(url: root.appendingPathComponent(path), scopedURLs: started ? [root] : [])
        case .external(let bookmark, _):
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
            let started = url.startAccessingSecurityScopedResource()
            if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                update(book.id) { $0.source = .external(bookmark: fresh, displayPath: url.lastPathComponent) }
            }
            return ScopedFileAccess(url: url, scopedURLs: started ? [url] : [])
        }
    }

    // MARK: Covers

    func coverImage(for id: UUID) -> UIImage? {
        if let cached = coverCache.object(forKey: id as NSUUID) { return cached }
        guard let b = book(id: id), b.hasCover else { return nil }
        guard let image = UIImage(contentsOfFile: FileLocations.cover(for: id).path) else { return nil }
        coverCache.setObject(image, forKey: id as NSUUID, cost: Self.imageCost(image))
        return image
    }

    func loadCover(for id: UUID) async -> UIImage? {
        if let cached = coverCache.object(forKey: id as NSUUID) { return cached }
        guard let b = book(id: id), b.hasCover else { return nil }
        let url = FileLocations.cover(for: id)
        let image = await Self.decodeImage(at: url)
        if let image { coverCache.setObject(image, forKey: id as NSUUID, cost: Self.imageCost(image)) }
        return image
    }

    private static func imageCost(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        return cgImage.bytesPerRow * cgImage.height
    }

    @concurrent private static func decodeImage(at url: URL) async -> UIImage? {
        guard let image = UIImage(contentsOfFile: url.path) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    // MARK: Import

    @discardableResult
    func importFiles(_ urls: [URL], into directory: URL? = nil) async -> [UUID] {
        let target = directory ?? FileLocations.books
        var newIDs: [UUID] = []
        backgroundTaskCount += 1
        defer { backgroundTaskCount -= 1 }
        for source in urls {
            let started = source.startAccessingSecurityScopedResource()
            defer { if started { source.stopAccessingSecurityScopedResource() } }
            guard let format = BookFormat.detect(url: source) else { continue }
            if let existing = await findBook(matchingFileAt: source) {
                if existing.isTrashed { restoreFromTrash([existing.id]) }
                newIDs.append(existing.id)
                continue
            }
            let dest = FileLocations.uniqueURL(for: source.lastPathComponent, in: target)
            do {
                try await Self.copyFile(from: source, to: dest)
            } catch {
                lastError = error.localizedDescription
                continue
            }
            guard let rel = FileLocations.relativePath(of: dest, inside: FileLocations.documents) else { continue }
            let file = DiscoveredFile(url: dest, source: .documents(relativePath: rel), format: format, size: Self.fileSize(dest), modified: Self.modificationDate(dest), key: Self.key(for: .documents(relativePath: rel)))
            let b = makeBook(from: file, origin: .imported)
            books.append(b)
            newIDs.append(b.id)
        }
        scheduleSave()
        await extractMetadata(for: newIDs)
        return newIDs
    }

    @concurrent private static func copyFile(from source: URL, to dest: URL) async throws {
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var copyError: Error?
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordError) { readURL in
            do {
                try FileManager.default.copyItem(at: readURL, to: dest)
            } catch {
                copyError = error
            }
        }
        if let coordError { throw coordError }
        if let copyError { throw copyError }
    }

    func openExternalFile(_ url: URL) async -> UUID? {
        if let rel = FileLocations.relativePath(of: url, inside: FileLocations.documents) {
            let source = BookSource.documents(relativePath: rel)
            if let existing = books.first(where: { Self.key(for: $0.source) == Self.key(for: source) }) {
                if existing.isTrashed { restoreFromTrash([existing.id]) }
                return existing.id
            }
            guard let format = BookFormat.detect(url: url) else { return nil }
            if rel.hasPrefix("Inbox/") {
                let ids = await importFiles([url], into: FileLocations.downloads)
                try? FileManager.default.removeItem(at: url)
                return ids.first
            }
            let file = DiscoveredFile(url: url, source: source, format: format, size: Self.fileSize(url), modified: Self.modificationDate(url), key: Self.key(for: source))
            let b = makeBook(from: file, origin: .imported)
            books.append(b)
            scheduleSave()
            await extractMetadata(for: [b.id])
            return b.id
        }
        guard let format = BookFormat.detect(url: url) else { return nil }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        if let existing = await findBook(matchingFileAt: url) {
            if existing.isTrashed { restoreFromTrash([existing.id]) }
            return existing.id
        }
        if let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            let source = BookSource.external(bookmark: bookmark, displayPath: url.lastPathComponent)
            let file = DiscoveredFile(url: url, source: source, format: format, size: Self.fileSize(url), modified: Self.modificationDate(url), key: Self.key(for: source))
            var b = makeBook(from: file, origin: .openedInPlace)
            b.fingerprint = await Self.fingerprint(url)
            books.append(b)
            scheduleSave()
            await extractMetadata(for: [b.id])
            return b.id
        }
        return await importFiles([url], into: FileLocations.downloads).first
    }

    private func findBook(matchingFileAt url: URL) async -> Book? {
        let size = await Self.sizeOfFile(url)
        guard books.contains(where: { $0.fileSize == size }) else { return nil }
        let fp = await Self.fingerprint(url)
        guard !fp.isEmpty else { return nil }
        return books.first { $0.fileSize == size && $0.fingerprint == fp }
    }

    @concurrent private static func sizeOfFile(_ url: URL) async -> Int64 {
        fileSize(url)
    }

    @concurrent private static func fingerprint(_ url: URL) async -> String {
        FileLocations.fingerprint(of: url)
    }

    func addScanFolder(_ url: URL) {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            lastError = String(localized: "Could not get permanent access to the folder.")
            return
        }
        let folder = ScanFolder(displayName: url.lastPathComponent, bookmark: bookmark)
        scanFolders.append(folder)
        scheduleSave()
    }

    func removeScanFolder(_ id: UUID) {
        scanFolders.removeAll { $0.id == id }
        var copy = books
        for i in copy.indices {
            if case .folder(let fid, _) = copy[i].source, fid == id { copy[i].isMissing = true }
        }
        books = copy
        scheduleSave()
    }

    // MARK: Scanning

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        backgroundTaskCount += 1
        defer {
            isScanning = false
            backgroundTaskCount -= 1
        }
        var resolvedFolders: [(ScanFolder, URL)] = []
        for folder in scanFolders {
            if let url = resolveFolderURL(folder) { resolvedFolders.append((folder, url)) }
        }
        let scopes = resolvedFolders.compactMap { _, url in url.startAccessingSecurityScopedResource() ? url : nil }
        defer { for url in scopes { url.stopAccessingSecurityScopedResource() } }
        let plan = ScanPlan(scope: settings.scanScope, exclusions: settings.scanExclusions, txtDetection: settings.txtDetection, showHidden: settings.showHiddenFiles, folders: scanFolders)
        let discovered = await Self.discover(plan: plan, folderURLs: resolvedFolders.map { ($0.0.id, $0.1) })
        guard !Task.isCancelled else { return }
        let missingSizes = Set(books.filter(\.isMissing).map(\.fileSize))
        let knownKeys = Set(books.map { Self.key(for: $0.source) })
        let outcome = await Self.fingerprintMissingCandidates(discovered, missingSizes: missingSizes, knownKeys: knownKeys)
        guard !Task.isCancelled else { return }
        let newIDs = merge(outcome)
        lastScanAt = .now
        scheduleSave()
        await extractMetadata(for: newIDs)
        await checkExternalBooks()
    }

    @concurrent private static func fingerprintMissingCandidates(_ outcome: ScanOutcome, missingSizes: Set<Int64>, knownKeys: Set<String>) async -> ScanOutcome {
        guard !missingSizes.isEmpty else { return outcome }
        var result = outcome
        for i in result.files.indices {
            if Task.isCancelled { break }
            let file = result.files[i]
            guard missingSizes.contains(file.size), !knownKeys.contains(file.key) else { continue }
            result.files[i].fingerprint = FileLocations.fingerprint(of: file.url)
        }
        return result
    }

    private func checkExternalBooks() async {
        var jobs: [(UUID, BookSource, ScopedFileAccess?)] = []
        for book in books {
            guard case .external = book.source else { continue }
            let access = fileAccess(for: book)
            jobs.append((book.id, self.book(id: book.id)?.source ?? book.source, access))
        }
        let results = await Self.checkExternalFiles(jobs)
        var copy = books
        var changed = false
        for (id, source, exists) in results {
            guard let i = indexByID[id], copy.indices.contains(i), copy[i].source == source else { continue }
            if copy[i].isMissing == exists {
                copy[i].isMissing = !exists
                changed = true
            }
        }
        if changed {
            books = copy
            scheduleSave()
        }
    }

    @concurrent private static func checkExternalFiles(_ jobs: [(UUID, BookSource, ScopedFileAccess?)]) async -> [(UUID, BookSource, Bool)] {
        jobs.map { id, source, access in
            let exists = access.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
            return (id, source, exists)
        }
    }

    nonisolated static func key(for source: BookSource) -> String {
        switch source {
        case .documents(let p): return "doc:" + p.precomposedStringWithCanonicalMapping
        case .folder(let id, let p): return "folder:\(id.uuidString):" + p.precomposedStringWithCanonicalMapping
        case .external(_, let p): return "ext:" + p
        }
    }

    nonisolated static func fileSize(_ url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .totalFileAllocatedSizeKey])
        return Int64(values?.fileSize ?? 0)
    }

    nonisolated static func modificationDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    @concurrent private static func discover(plan: ScanPlan, folderURLs: [(UUID, URL)]) async -> ScanOutcome {
        var files: [DiscoveredFile] = []
        var roots: Set<String> = []
        let docs = FileLocations.documents
        switch plan.scope {
        case .everywhere:
            let local = enumerate(root: docs, plan: plan) { .documents(relativePath: $0) }
            files += local.files
            if local.completed { roots.insert("doc:") }
            for (id, url) in folderURLs {
                let result = enumerateScoped(root: url, plan: plan) { .folder(folderID: id, relativePath: $0) }
                files += result.files
                if result.completed { roots.insert("folder:\(id.uuidString):") }
            }
        case .downloads:
            for sub in ["Downloads", "Inbox"] {
                let root = docs.appendingPathComponent(sub)
                let result = enumerate(root: root, plan: plan) { .documents(relativePath: sub + "/" + $0) }
                files += result.files
                if result.completed { roots.insert("doc:\(sub)/") }
            }
        case .selectedFolders:
            for (id, url) in folderURLs {
                let result = enumerateScoped(root: url, plan: plan) { .folder(folderID: id, relativePath: $0) }
                files += result.files
                if result.completed { roots.insert("folder:\(id.uuidString):") }
            }
        }
        return ScanOutcome(files: files, scannedRoots: roots)
    }

    nonisolated private static func enumerateScoped(root: URL, plan: ScanPlan, makeSource: (String) -> BookSource) -> (files: [DiscoveredFile], completed: Bool) {
        let started = root.startAccessingSecurityScopedResource()
        defer { if started { root.stopAccessingSecurityScopedResource() } }
        return enumerate(root: root, plan: plan, makeSource: makeSource)
    }

    nonisolated private static func enumerate(root: URL, plan: ScanPlan, makeSource: (String) -> BookSource) -> (files: [DiscoveredFile], completed: Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .isHiddenKey, .isPackageKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !plan.showHidden { options.insert(.skipsHiddenFiles) }
        let state = ScanTraversalState()
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: options, errorHandler: { _, _ in
            state.fail()
            return true
        }) else { return ([], false) }
        var result: [DiscoveredFile] = []
        let exclusions = plan.exclusions.map { $0.lowercased() }
        let isDocumentsRoot = root.standardizedFileURL.path == FileLocations.documents.standardizedFileURL.path
        for case let url as URL in enumerator {
            if Task.isCancelled { return (result, false) }
            guard let rel = FileLocations.relativePath(of: url, inside: root) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                let name = url.lastPathComponent
                if isDocumentsRoot && enumerator.level == 1 && FileLocations.excludedDocumentFolders.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }
                if exclusions.contains(where: { rel.lowercased() == $0 || rel.lowercased().hasPrefix($0 + "/") || name.lowercased() == $0 }) {
                    enumerator.skipDescendants()
                }
                continue
            }
            if exclusions.contains(where: { rel.lowercased() == $0 || rel.lowercased().hasPrefix($0 + "/") }) { continue }
            guard let format = BookFormat.detect(fileName: url.lastPathComponent) else { continue }
            let size = Int64(values?.fileSize ?? 0)
            if format == .txt {
                if plan.txtDetection == .disable { continue }
                if plan.txtDetection == .ignoreSmall && size < 16 * 1024 { continue }
            }
            if size == 0 { continue }
            let source = makeSource(rel)
            result.append(DiscoveredFile(url: url, source: source, format: format, size: size, modified: values?.contentModificationDate, key: key(for: source)))
        }
        return (result, state.completed)
    }

    private func merge(_ outcome: ScanOutcome) -> [UUID] {
        var copy = books
        var byKey: [String: Int] = [:]
        for (i, b) in copy.enumerated() { byKey[Self.key(for: b.source)] = i }
        var seen = Set<String>()
        var newIDs: [UUID] = []
        for file in outcome.files {
            seen.insert(file.key)
            if let i = byKey[file.key] {
                if copy[i].isMissing { copy[i].isMissing = false }
                if copy[i].fileSize != file.size || copy[i].fileModifiedAt != file.modified {
                    copy[i].fileSize = file.size
                    copy[i].fileModifiedAt = file.modified
                    if !copy[i].metadataEdited { newIDs.append(copy[i].id) }
                }
                continue
            }
            if let fingerprint = file.fingerprint, !fingerprint.isEmpty,
               let i = copy.firstIndex(where: { $0.isMissing && $0.fileSize == file.size && $0.format == file.format && $0.fingerprint == fingerprint }) {
                copy[i].source = file.source
                copy[i].fileName = file.url.lastPathComponent
                copy[i].isMissing = false
                byKey[file.key] = i
                continue
            }
            let b = makeBook(from: file, origin: .scanned)
            copy.append(b)
            byKey[file.key] = copy.count - 1
            newIDs.append(b.id)
        }
        for i in copy.indices {
            let key = Self.key(for: copy[i].source)
            guard outcome.scannedRoots.contains(where: { key.hasPrefix($0) }) else { continue }
            if !seen.contains(key) && !copy[i].isMissing && copy[i].origin != .openedInPlace {
                copy[i].isMissing = true
            }
        }
        books = copy
        return newIDs
    }

    private func makeBook(from file: DiscoveredFile, origin: BookOrigin) -> Book {
        Book(source: file.source, origin: origin, fileName: file.url.lastPathComponent, format: file.format, fileSize: file.size, fileModifiedAt: file.modified, fingerprint: file.fingerprint ?? "")
    }

    func extractMetadata(for ids: [UUID]) async {
        guard !ids.isEmpty else { return }
        backgroundTaskCount += 1
        defer { backgroundTaskCount -= 1 }
        let chunkSize = 4
        var start = 0
        while start < ids.count {
            if Task.isCancelled { break }
            let chunkIDs = ids[start..<min(start + chunkSize, ids.count)]
            var chunk: [(UUID, ScopedFileAccess, BookFormat)] = []
            for id in chunkIDs {
                guard let b = book(id: id), let access = fileAccess(for: b) else { continue }
                chunk.append((id, access, b.format))
            }
            start += chunkSize
            let results = await withTaskGroup(of: ExtractedMetadata.self) { group in
                for job in chunk {
                    let (id, access, format) = job
                    group.addTask { await Self.extract(bookID: id, access: access, format: format) }
                }
                var out: [ExtractedMetadata] = []
                for await r in group { out.append(r) }
                return out
            }
            apply(results)
        }
        scheduleSave()
    }

    @concurrent private static func extract(bookID: UUID, access: ScopedFileAccess, format: BookFormat) async -> ExtractedMetadata {
        let url = access.url
        let fp = FileLocations.fingerprint(of: url)
        let meta = try? DocumentLoader.metadata(for: url, format: format)
        var coverSaved = false
        if let data = meta?.coverImageData, let jpeg = ImageDownscaler.jpegThumbnail(from: data, maxPixelSize: 900) {
            coverSaved = (try? jpeg.write(to: FileLocations.cover(for: bookID), options: .atomic)) != nil
        }
        return ExtractedMetadata(bookID: bookID, metadata: meta, fingerprint: fp, coverSaved: coverSaved)
    }

    private func apply(_ results: [ExtractedMetadata]) {
        var copy = books
        for r in results {
            guard let i = indexByID[r.bookID], copy.indices.contains(i) else { continue }
            copy[i].fingerprint = r.fingerprint
            if r.coverSaved {
                copy[i].hasCover = true
                coverCache.removeObject(forKey: r.bookID as NSUUID)
            }
            guard let m = r.metadata, !copy[i].metadataEdited else { continue }
            if let t = m.title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { copy[i].title = t }
            if !m.authors.isEmpty { copy[i].authors = m.authors }
            copy[i].series = m.series ?? copy[i].series
            copy[i].seriesIndex = m.seriesIndex ?? copy[i].seriesIndex
            copy[i].language = m.language ?? copy[i].language
            copy[i].publisher = m.publisher ?? copy[i].publisher
            copy[i].year = m.year ?? copy[i].year
            copy[i].summary = m.summary ?? copy[i].summary
            if !m.genres.isEmpty { copy[i].genres = m.genres }
            copy[i].identifier = m.identifier ?? copy[i].identifier
            if let pc = m.pageCount { copy[i].pageCount = pc }
        }
        books = copy
    }

    // MARK: Persistence

    private func load() {
        defer { didLoad = true }
        guard let data = try? Data(contentsOf: persistenceURL) else { return }
        do {
            let snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: data)
            books = snapshot.books
            collections = snapshot.collections
            scanFolders = snapshot.scanFolders
        } catch {
            let backupURL = FileLocations.applicationSupport.appendingPathComponent("library-corrupted-\(Int(Date().timeIntervalSince1970)).json")
            try? data.write(to: backupURL)
            lastError = error.localizedDescription
        }
    }

    var snapshot: LibrarySnapshot {
        LibrarySnapshot(books: books, collections: collections, scanFolders: scanFolders)
    }

    func scheduleSave() {
        revision += 1
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard savedRevision != revision else { return }
        let savingRevision = revision
        savedRevision = savingRevision
        let snap = snapshot
        let books = self.books
        let url = persistenceURL
        BackgroundPersistence.perform { [self] in
            do {
                let data = try JSONEncoder().encode(snap)
                try data.write(to: url, options: .atomic)
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in
                    if self.savedRevision == savingRevision { self.savedRevision = -1 }
                    self.lastError = message
                }
            }
        }
        for handler in changeHandlers { handler(books) }
    }

    // MARK: Backups

    @discardableResult
    func createBackup(isAuto: Bool) async throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let name = "RBook_\(formatter.string(from: .now))_\(isAuto ? "auto" : "manual").rbbackup"
        let url = FileLocations.uniqueURL(for: name, in: FileLocations.backups)
        let file = BackupFile(createdAt: .now, isAuto: isAuto, snapshot: snapshot, settings: settings.exportedSettings())
        try await BackgroundPersistence.value {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(file)
            try data.write(to: url, options: .atomic)
        }
        if isAuto {
            settings.lastAutoBackupAt = .now
            pruneAutoBackups(keep: 5)
        }
        return url
    }

    func performAutoBackupIfNeeded() {
        guard settings.autoBackup, !books.isEmpty, autoBackupTask == nil else { return }
        if let last = settings.lastAutoBackupAt, Date().timeIntervalSince(last) < 24 * 3600 { return }
        autoBackupTask = Task { [weak self] in
            guard let self else { return }
            defer { self.autoBackupTask = nil }
            do {
                _ = try await self.createBackup(isAuto: true)
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    private func pruneAutoBackups(keep: Int) {
        let autos = backups().filter(\.isAuto)
        guard autos.count > keep else { return }
        for info in autos.dropFirst(keep) {
            try? FileManager.default.removeItem(at: info.url)
        }
    }

    func backups() -> [BackupInfo] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: FileLocations.backups, includingPropertiesForKeys: [.creationDateKey]) else { return [] }
        return urls.filter { ["rbbackup", "json"].contains($0.pathExtension.lowercased()) }.compactMap { url in
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            let isAuto = url.lastPathComponent.contains("_auto")
            return BackupInfo(url: url, date: date, isAuto: isAuto, bookCount: 0)
        }.sorted { $0.date > $1.date }
    }

    func readBackup(at url: URL) throws -> BackupFile {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupFile.self, from: data)
    }

    @discardableResult
    func restoreBackup(at url: URL, restoreSettings: Bool = true) throws -> Int {
        let file = try readBackup(at: url)
        var restored = 0
        var copy = books
        for c in file.snapshot.collections where !collections.contains(where: { $0.id == c.id }) {
            collections.append(c)
        }
        for folder in file.snapshot.scanFolders where !scanFolders.contains(where: { $0.id == folder.id }) {
            scanFolders.append(folder)
        }
        for saved in file.snapshot.books {
            if let i = copy.firstIndex(where: { ($0.fingerprint == saved.fingerprint && !saved.fingerprint.isEmpty) || ($0.fileName == saved.fileName && $0.fileSize == saved.fileSize) || $0.id == saved.id }) {
                var b = copy[i]
                b.position = saved.position ?? b.position
                b.progress = max(b.progress, saved.progress)
                b.isFavorite = saved.isFavorite || b.isFavorite
                b.status = saved.status == .none ? b.status : saved.status
                b.finishedAt = saved.finishedAt ?? b.finishedAt
                b.collectionIDs.formUnion(saved.collectionIDs)
                b.lastOpenedAt = [b.lastOpenedAt, saved.lastOpenedAt].compactMap { $0 }.max()
                let existingBookmarks = Set(b.bookmarks.map(\.id))
                b.bookmarks += saved.bookmarks.filter { !existingBookmarks.contains($0.id) }
                let existingAnnotations = Set(b.annotations.map(\.id))
                b.annotations += saved.annotations.filter { !existingAnnotations.contains($0.id) }
                b.review = saved.review ?? b.review
                b.readingTime = max(b.readingTime, saved.readingTime)
                if saved.metadataEdited {
                    b.title = saved.title
                    b.authors = saved.authors
                    b.series = saved.series
                    b.seriesIndex = saved.seriesIndex
                    b.metadataEdited = true
                }
                copy[i] = b
            } else {
                var b = saved
                b.isMissing = true
                copy.append(b)
            }
            restored += 1
        }
        books = copy
        if restoreSettings, let s = file.settings { settings.importSettings(s) }
        scheduleSave()
        return restored
    }

    func importBackupFile(from url: URL) throws -> URL {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        _ = try readBackup(at: url)
        let base = (url.lastPathComponent as NSString).deletingPathExtension
        let dest = FileLocations.uniqueURL(for: base + ".rbbackup", in: FileLocations.backups)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    func deleteAllBackups() {
        for info in backups() { try? FileManager.default.removeItem(at: info.url) }
    }

    func deleteBackup(_ info: BackupInfo) {
        try? FileManager.default.removeItem(at: info.url)
    }

    // MARK: Testing

    func replaceAll(books: [Book], collections: [BookCollection] = []) {
        self.books = books
        self.collections = collections
    }
}
