import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

nonisolated struct LibraryBookTransfer: Transferable {
    let bookID: UUID
    let title: String
    let fileName: String
    let format: BookFormat

    init(bookID: UUID, title: String, fileName: String, format: BookFormat) {
        self.bookID = bookID
        self.title = title
        self.fileName = fileName
        self.format = format
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { item in
            try await item.exportedFile()
        }
        .suggestedFileName { $0.fileName }
        .exportingCondition { $0.format == .pdf }

        FileRepresentation(exportedContentType: .epub) { item in
            try await item.exportedFile()
        }
        .suggestedFileName { $0.fileName }
        .exportingCondition { $0.format == .epub }

        FileRepresentation(exportedContentType: .plainText) { item in
            try await item.exportedFile()
        }
        .suggestedFileName { $0.fileName }
        .exportingCondition { $0.format == .txt }

        FileRepresentation(exportedContentType: .data) { item in
            try await item.exportedFile()
        }
        .suggestedFileName { $0.fileName }
    }

    func exportedFile() async throws -> SentTransferredFile {
        let url = try await LibraryFileStaging.exportURL(bookID: bookID, fileName: fileName)
        return SentTransferredFile(url, allowAccessingOriginalFile: false)
    }
}

extension LibraryBookTransfer {
    init(book: Book) {
        self.init(bookID: book.id, title: book.title, fileName: book.fileName, format: book.format)
    }
}

nonisolated struct LibraryDroppedFile: Transferable {
    nonisolated enum Payload: Sendable {
        case existing(UUID)
        case staged(URL)
    }

    let payload: Payload

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .data) { received in
            try await LibraryFileStaging.receive(received.file)
        }
    }
}

nonisolated struct LibraryExportSource: Sendable {
    var access: ScopedFileAccess
    var needsCopy: Bool
}

nonisolated struct LibraryFileFingerprint: Sendable {
    var size: Int64
    var fingerprint: String
}

enum LibraryFileLookup {
    static func exportSource(for bookID: UUID) -> LibraryExportSource? {
        let store = LibraryStore.shared
        guard let book = store.book(id: bookID), let access = store.fileAccess(for: book) else { return nil }
        if case .documents = book.source {
            return LibraryExportSource(access: access, needsCopy: false)
        }
        return LibraryExportSource(access: access, needsCopy: true)
    }

    static func existingBookID(matching file: LibraryFileFingerprint, fileName: String) -> UUID? {
        guard file.size > 0 else { return nil }
        let store = LibraryStore.shared
        if !file.fingerprint.isEmpty,
           let match = store.books.first(where: { $0.fileSize == file.size && $0.fingerprint == file.fingerprint }) {
            return match.id
        }
        return store.books.first(where: { $0.fileSize == file.size && $0.fingerprint.isEmpty && $0.fileName == fileName })?.id
    }
}

nonisolated enum LibraryFileStaging {
    static var root: URL {
        let url = FileLocations.cache.appendingPathComponent("LibraryTransfer", isDirectory: true)
        FileLocations.ensureDirectory(url)
        return url
    }

    static func exportURL(bookID: UUID, fileName: String) async throws -> URL {
        guard let source = await LibraryFileLookup.exportSource(for: bookID) else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard FileManager.default.fileExists(atPath: source.access.url.path) else {
            throw CocoaError(.fileNoSuchFile)
        }
        guard source.needsCopy else { return source.access.url }
        return try await copyForExport(source.access, fileName: fileName)
    }

    @concurrent static func copyForExport(_ access: ScopedFileAccess, fileName: String) async throws -> URL {
        pruneStale()
        let directory = root.appendingPathComponent("Export", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = fileName.isEmpty ? access.url.lastPathComponent : fileName
        let destination = directory.appendingPathComponent(name)
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: access.url, options: .withoutChanges, error: &coordinationError) { readURL in
            do {
                try FileManager.default.copyItem(at: readURL, to: destination)
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        return destination
    }

    static func receive(_ file: URL) async throws -> LibraryDroppedFile {
        let info = await fingerprint(of: file)
        if let id = await LibraryFileLookup.existingBookID(matching: info, fileName: file.lastPathComponent) {
            return LibraryDroppedFile(payload: .existing(id))
        }
        let staged = try await stageIncoming(file)
        return LibraryDroppedFile(payload: .staged(staged))
    }

    @concurrent static func fingerprint(of file: URL) async -> LibraryFileFingerprint {
        LibraryFileFingerprint(size: LibraryStore.fileSize(file), fingerprint: FileLocations.fingerprint(of: file))
    }

    @concurrent static func stageIncoming(_ file: URL) async throws -> URL {
        pruneStale()
        let directory = root.appendingPathComponent("Incoming", isDirectory: true).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: destination)
        return destination
    }

    static func removeStaged(_ urls: [URL]) {
        let rootPath = root.standardizedFileURL.path
        for url in urls {
            let directory = url.deletingLastPathComponent().standardizedFileURL
            guard directory.path.hasPrefix(rootPath) else { continue }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func pruneStale(olderThan age: TimeInterval = 3600) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-age)
        for sub in ["Export", "Incoming"] {
            let folder = root.appendingPathComponent(sub, isDirectory: true)
            guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { continue }
            for entry in entries {
                let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if created < cutoff { try? fm.removeItem(at: entry) }
            }
        }
    }
}

nonisolated enum LibraryDropTarget: Hashable, Sendable {
    case library
    case collection(UUID)
    case favorites
    case toRead
    case finished

    init(kind: LibraryBookListKind) {
        switch kind {
        case .collection(let id): self = .collection(id)
        case .section(.favorites): self = .favorites
        case .section(.toRead): self = .toRead
        case .section(.finished): self = .finished
        default: self = .library
        }
    }
}

enum LibraryDropHandler {
    static func handle(_ files: [LibraryDroppedFile], target: LibraryDropTarget, store: LibraryStore, router: AppRouter) async {
        guard !files.isEmpty else { return }
        let known = Set(store.books.map(\.id))
        var ids: [UUID] = []
        var staged: [URL] = []
        for file in files {
            switch file.payload {
            case .existing(let id): ids.append(id)
            case .staged(let url): staged.append(url)
            }
        }
        if !staged.isEmpty {
            ids += await store.importFiles(staged)
            LibraryFileStaging.removeStaged(staged)
        }
        var seen = Set<UUID>()
        ids = ids.filter { seen.insert($0).inserted }
        let trashed = ids.filter { store.book(id: $0)?.isTrashed == true }
        if !trashed.isEmpty { store.restoreFromTrash(trashed) }
        guard !ids.isEmpty else {
            router.showToast(String(localized: "No supported books were dropped"))
            return
        }
        let added = ids.filter { !known.contains($0) }.count
        switch target {
        case .library:
            if added > 0 {
                router.showToast(String(localized: "Imported \(added) books"))
            } else {
                router.showToast(String(localized: "Already in your library"))
            }
        case .collection(let id):
            let name = store.collection(id: id)?.name ?? String(localized: "Collection")
            let pending = ids.filter { store.book(id: $0)?.collectionIDs.contains(id) == false }
            guard !pending.isEmpty else {
                router.showToast(String(localized: "Already in “\(name)”"))
                return
            }
            store.setCollection(id, member: true, for: pending)
            router.showToast(String(localized: "Added \(pending.count) books to “\(name)”"))
        case .favorites:
            let pending = ids.filter { store.book(id: $0)?.isFavorite == false }
            guard !pending.isEmpty else {
                router.showToast(String(localized: "Already in Favorites"))
                return
            }
            store.setFavorite(true, for: pending)
            router.showToast(String(localized: "Added \(pending.count) books to Favorites"))
        case .toRead:
            let pending = ids.filter { store.book(id: $0).map { $0.status != .toRead } ?? false }
            guard !pending.isEmpty else {
                router.showToast(String(localized: "Already in To Read"))
                return
            }
            store.setStatus(.toRead, for: pending)
            router.showToast(String(localized: "Added \(pending.count) books to To Read"))
        case .finished:
            let pending = ids.filter { store.book(id: $0).map { $0.status != .finished } ?? false }
            guard !pending.isEmpty else {
                router.showToast(String(localized: "Already marked as read"))
                return
            }
            store.setStatus(.finished, for: pending)
            router.showToast(String(localized: "Marked \(pending.count) books as read"))
        }
    }

    static func importPicked(_ urls: [URL], store: LibraryStore, router: AppRouter) async {
        guard !urls.isEmpty else { return }
        let known = Set(store.books.map(\.id))
        let ids = await store.importFiles(urls)
        let added = ids.filter { !known.contains($0) }.count
        if added > 0 {
            router.showToast(String(localized: "Imported \(added) books"))
        } else if !ids.isEmpty {
            router.showToast(String(localized: "Already in your library"))
        } else if store.lastError == nil {
            router.showToast(String(localized: "No supported books were found"))
        }
    }
}
