import Foundation
import CoreSpotlight
import AppIntents
import UniformTypeIdentifiers

enum SpotlightIndexer {
    nonisolated static let domainIdentifier = "books"

    static func start(store: LibraryStore) {
        SpotlightIndexCoordinator.shared.start(store: store)
    }

    static func refresh() {
        SpotlightIndexCoordinator.shared.scheduleSync(delay: .milliseconds(100))
    }

    static func rebuild() {
        SpotlightIndexCoordinator.shared.requestFullReindex()
    }

    static func bookID(from activity: NSUserActivity) -> UUID? {
        if activity.activityType == CSSearchableItemActionType,
           let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
           let id = UUID(uuidString: identifier) {
            return id
        }
        if activity.activityType == CSQueryContinuationActionType {
            return nil
        }
        if let value = activity.userInfo?[ReadingActivity.bookIDKey] {
            if let string = value as? String, let id = UUID(uuidString: string) { return id }
            if let id = value as? UUID { return id }
        }
        if let identifier = activity.targetContentIdentifier, let id = UUID(uuidString: identifier) {
            return id
        }
        if let identifier = activity.persistentIdentifier, let id = UUID(uuidString: identifier) {
            return id
        }
        if let entity = activity.appEntityIdentifier, let id = UUID(uuidString: entity.identifier) {
            return id
        }
        return nil
    }
}

@MainActor
final class SpotlightIndexCoordinator {
    static let shared = SpotlightIndexCoordinator()

    private let indexDelegate = SpotlightIndexDelegate()
    private weak var store: LibraryStore?
    private var state: SpotlightIndexState?
    private var isStarted = false
    private var isRunning = false
    private var needsRun = false
    private var forceFull = false
    private var pendingAcknowledgements: [SpotlightAcknowledgement] = []
    private var pendingReindexIdentifiers: Set<String> = []
    private var syncedBooks: [UUID: Book]?
    private var debounceTask: Task<Void, Never>?
    private var consecutiveFailures = 0

    func start(store: LibraryStore) {
        guard !isStarted else { return }
        isStarted = true
        self.store = store
        CSSearchableIndex.default().indexDelegate = indexDelegate
        store.addChangeHandler { [weak self] _ in
            self?.scheduleSync()
        }
        scheduleSync(delay: .seconds(2))
    }

    func scheduleSync(delay: Duration = .milliseconds(900)) {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    func requestFullReindex(acknowledgement: SpotlightAcknowledgement? = nil) {
        forceFull = true
        if let acknowledgement { pendingAcknowledgements.append(acknowledgement) }
        scheduleSync(delay: .milliseconds(100))
    }

    func requestReindex(identifiers: [String], acknowledgement: SpotlightAcknowledgement? = nil) {
        pendingReindexIdentifiers.formUnion(identifiers)
        if let acknowledgement { pendingAcknowledgements.append(acknowledgement) }
        scheduleSync(delay: .milliseconds(100))
    }

    private func run() async {
        if isRunning {
            needsRun = true
            return
        }
        guard store != nil else {
            flushAcknowledgements()
            return
        }
        guard CSSearchableIndex.isIndexingAvailable() else {
            flushAcknowledgements()
            return
        }
        isRunning = true
        var lastRunCompleted = true
        repeat {
            needsRun = false
            guard let store else { break }
            let books = store.books.filter(\.isVisible)
            let currentIdentifiers = Set(books.map(\.id.uuidString))
            var current: SpotlightIndexState
            if let state {
                current = state
            } else {
                current = await SpotlightIndexWorker.loadState()
            }
            for identifier in pendingReindexIdentifiers {
                current.hashes.removeValue(forKey: identifier)
            }
            pendingReindexIdentifiers = []
            let full = forceFull || current.needsFullRefresh
            forceFull = false
            let candidates: [Book]
            if full || syncedBooks == nil {
                candidates = books
            } else {
                let previous = syncedBooks ?? [:]
                candidates = books.filter { book in
                    guard let old = previous[book.id] else { return true }
                    return old != book || current.hashes[book.id.uuidString] == nil
                }
            }
            let acknowledgements = pendingAcknowledgements
            pendingAcknowledgements = []
            let snapshot = current
            let result = await Task.detached(priority: .utility) {
                await SpotlightIndexWorker.sync(candidates: candidates, currentIdentifiers: currentIdentifiers, state: snapshot, full: full)
            }.value
            state = result.state
            lastRunCompleted = result.completed
            if result.completed {
                var map: [UUID: Book] = [:]
                map.reserveCapacity(books.count)
                for book in books { map[book.id] = book }
                syncedBooks = map
            } else {
                syncedBooks = nil
            }
            for ack in acknowledgements { ack.handler() }
            if !result.removedIdentifiers.isEmpty {
                NSUserActivity.deleteSavedUserActivities(withPersistentIdentifiers: result.removedIdentifiers) {}
            }
        } while needsRun
        isRunning = false
        if lastRunCompleted {
            consecutiveFailures = 0
        } else {
            consecutiveFailures += 1
            let seconds = min(60 << min(consecutiveFailures - 1, 6), 3600)
            scheduleSync(delay: .seconds(seconds))
        }
    }

    private func flushAcknowledgements() {
        let acknowledgements = pendingAcknowledgements
        pendingAcknowledgements = []
        for ack in acknowledgements { ack.handler() }
    }
}

nonisolated struct SpotlightAcknowledgement: @unchecked Sendable {
    let handler: () -> Void
}

nonisolated final class SpotlightIndexDelegate: NSObject, CSSearchableIndexDelegate, @unchecked Sendable {
    func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
        let ack = SpotlightAcknowledgement(handler: acknowledgementHandler)
        Task { @MainActor in
            SpotlightIndexCoordinator.shared.requestFullReindex(acknowledgement: ack)
        }
    }

    func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String], acknowledgementHandler: @escaping () -> Void) {
        let ack = SpotlightAcknowledgement(handler: acknowledgementHandler)
        Task { @MainActor in
            SpotlightIndexCoordinator.shared.requestReindex(identifiers: identifiers, acknowledgement: ack)
        }
    }
}

nonisolated struct SpotlightIndexState: Codable, Sendable {
    static let currentVersion = 3
    static let fullRefreshInterval: TimeInterval = 14 * 24 * 3600

    var version: Int = SpotlightIndexState.currentVersion
    var lastFullIndexAt: Date?
    var hashes: [String: String] = [:]

    var needsFullRefresh: Bool {
        guard version == Self.currentVersion, let last = lastFullIndexAt else { return true }
        let age = Date().timeIntervalSince(last)
        return age < 0 || age > Self.fullRefreshInterval
    }
}

nonisolated struct SpotlightSyncResult: Sendable {
    var state: SpotlightIndexState
    var removedIdentifiers: [String]
    var completed: Bool
}

nonisolated enum SpotlightIndexWorker {
    static let batchSize = 80
    static let thumbnailSize = 180

    static var stateURL: URL {
        FileLocations.applicationSupport.appendingPathComponent("SpotlightIndex.json")
    }

    @concurrent static func loadState() async -> SpotlightIndexState {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(SpotlightIndexState.self, from: data) else {
            return SpotlightIndexState(version: SpotlightIndexState.currentVersion, lastFullIndexAt: nil, hashes: [:])
        }
        return state
    }

    static func saveState(_ state: SpotlightIndexState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    @concurrent static func sync(candidates books: [Book], currentIdentifiers: Set<String>, state: SpotlightIndexState, full: Bool) async -> SpotlightSyncResult {
        let index = CSSearchableIndex.default()
        var newState = state
        var currentHashes: [String: String] = [:]
        currentHashes.reserveCapacity(books.count)
        for book in books {
            currentHashes[book.id.uuidString] = fingerprint(of: book)
        }

        if full {
            let versionChanged = state.version != SpotlightIndexState.currentVersion || state.lastFullIndexAt == nil
            if versionChanged {
                do {
                    try await index.deleteSearchableItems(withDomainIdentifiers: [SpotlightIndexer.domainIdentifier])
                } catch {
                    return SpotlightSyncResult(state: state, removedIdentifiers: [], completed: false)
                }
                newState.hashes = [:]
            }
            newState.version = SpotlightIndexState.currentVersion
        }

        let removed = newState.hashes.keys.filter { !currentIdentifiers.contains($0) }
        var removedConfirmed: [String] = []
        var failed = false
        if !removed.isEmpty {
            for chunk in stride(from: 0, to: removed.count, by: 500).map({ Array(removed[$0..<min($0 + 500, removed.count)]) }) {
                do {
                    try await index.deleteSearchableItems(withIdentifiers: chunk)
                    for identifier in chunk { newState.hashes.removeValue(forKey: identifier) }
                    removedConfirmed.append(contentsOf: chunk)
                } catch {
                    failed = true
                    break
                }
            }
        }

        let changed = books.filter { book in
            let key = book.id.uuidString
            return full || newState.hashes[key] != currentHashes[key]
        }
        let ordered = changed.sorted { ($0.lastOpenedAt ?? $0.addedAt) > ($1.lastOpenedAt ?? $1.addedAt) }
        var start = 0
        while start < ordered.count {
            let end = min(start + batchSize, ordered.count)
            let slice = ordered[start..<end]
            let items = slice.map(makeItem(for:))
            do {
                try await index.indexSearchableItems(items)
                for book in slice {
                    let key = book.id.uuidString
                    newState.hashes[key] = currentHashes[key]
                }
            } catch {
                failed = true
                break
            }
            start = end
            if start % (batchSize * 5) == 0 {
                saveState(newState)
            }
        }

        if full && !failed {
            newState.lastFullIndexAt = .now
        }
        saveState(newState)
        return SpotlightSyncResult(state: newState, removedIdentifiers: removedConfirmed, completed: !failed)
    }

    static func makeItem(for book: Book) -> CSSearchableItem {
        let thumbnail = book.hasCover ? IntegrationCoverThumbnail.data(for: book.id, maxPixelSize: thumbnailSize, useCache: false) : nil
        let attributes = CSSearchableItemAttributeSet(contentType: IntegrationContentTypes.type(for: book.format))
        attributes.title = book.title
        attributes.displayName = book.title
        attributes.contentDescription = IntegrationBookText.description(book)
        if !book.authors.isEmpty {
            attributes.authorNames = book.authors
            attributes.creator = book.displayAuthors
        }
        attributes.keywords = IntegrationBookText.keywords(book)
        attributes.thumbnailData = thumbnail
        attributes.lastUsedDate = book.lastOpenedAt
        attributes.addedDate = book.addedAt
        attributes.contentCreationDate = book.addedAt
        attributes.contentModificationDate = book.fileModifiedAt
        if let language = book.language?.trimmingCharacters(in: .whitespacesAndNewlines), !language.isEmpty {
            attributes.languages = [language]
        }
        if let publisher = book.publisher?.trimmingCharacters(in: .whitespacesAndNewlines), !publisher.isEmpty {
            attributes.publishers = [publisher]
        }
        if let identifier = book.identifier?.trimmingCharacters(in: .whitespacesAndNewlines), !identifier.isEmpty {
            attributes.identifier = identifier
        }
        if let pages = book.pageCount, pages > 0 {
            attributes.pageCount = NSNumber(value: pages)
        }
        if let review = book.review, review.rating > 0 {
            attributes.rating = NSNumber(value: min(review.rating, 5))
            attributes.ratingDescription = review.text.isEmpty ? nil : review.text
        }
        if let summary = book.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            attributes.textContent = String(summary.prefix(4000))
        }
        attributes.userCurated = book.isFavorite ? NSNumber(value: true) : nil
        attributes.rankingHint = NSNumber(value: rankingHint(for: book))
        attributes.fileSize = NSNumber(value: book.fileSize)
        attributes.associateAppEntity(BookEntity(book: book, coverData: thumbnail), priority: rankingHint(for: book))

        let item = CSSearchableItem(uniqueIdentifier: book.id.uuidString, domainIdentifier: SpotlightIndexer.domainIdentifier, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    static func rankingHint(for book: Book) -> Int {
        var hint = 1
        if book.isReadingNow { hint += 2 }
        if book.isFavorite { hint += 1 }
        if let opened = book.lastOpenedAt, Date().timeIntervalSince(opened) < 14 * 24 * 3600 { hint += 1 }
        return min(hint, 5)
    }

    static func fingerprint(of book: Book) -> String {
        var hasher = SpotlightFNVHasher()
        hasher.combine("v\(SpotlightIndexState.currentVersion)")
        hasher.combine(book.title)
        hasher.combine(book.authors.joined(separator: "\u{1F}"))
        hasher.combine(book.series ?? "")
        hasher.combine(book.seriesIndex.map { String($0) } ?? "")
        hasher.combine(book.genres.joined(separator: "\u{1F}"))
        hasher.combine(book.format.rawValue)
        hasher.combine(String(IntegrationBookText.percent(book)))
        hasher.combine(book.status.rawValue)
        hasher.combine(book.isFavorite ? "1" : "0")
        hasher.combine(book.hasCover ? String(IntegrationCoverThumbnail.modificationStamp(for: book.id)) : "-")
        hasher.combine(book.lastOpenedAt.map { String(Int($0.timeIntervalSince1970 / 3600)) } ?? "")
        hasher.combine(book.language ?? "")
        hasher.combine(book.publisher ?? "")
        hasher.combine(book.year ?? "")
        hasher.combine(book.identifier ?? "")
        hasher.combine(book.pageCount.map(String.init) ?? "")
        hasher.combine(book.review.map { "\($0.rating)|\($0.text.count)" } ?? "")
        hasher.combine(String((book.summary ?? "").prefix(4000)))
        hasher.combine(String(book.fileSize))
        hasher.combine(book.fileModifiedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "")
        hasher.combine(String(Int(book.addedAt.timeIntervalSince1970)))
        hasher.combine(String(rankingHint(for: book)))
        return hasher.hexDigest
    }
}

nonisolated struct SpotlightFNVHasher {
    private var value: UInt64 = 0xcbf29ce484222325

    mutating func combine(_ string: String) {
        for byte in string.utf8 {
            value ^= UInt64(byte)
            value &*= 0x100000001b3
        }
        value ^= 0xFF
        value &*= 0x100000001b3
    }

    var hexDigest: String {
        String(value, radix: 16)
    }
}
