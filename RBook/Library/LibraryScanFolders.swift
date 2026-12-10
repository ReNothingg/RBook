import SwiftUI

nonisolated struct LibraryFolderStatus: Hashable, Sendable {
    var isAvailable: Bool
    var path: String?
}

nonisolated struct LibraryFolderProbeKey: Hashable, Sendable {
    var ids: [UUID]
    var lastScan: Date?
}

nonisolated enum LibraryFolderProbe {
    @concurrent static func probe(_ folders: [ScanFolder]) async -> [UUID: LibraryFolderStatus] {
        var result: [UUID: LibraryFolderStatus] = [:]
        for folder in folders {
            if Task.isCancelled { break }
            result[folder.id] = status(of: folder)
        }
        return result
    }

    @concurrent static func canonicalPath(ofPicked url: URL) async -> String {
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return canonicalPath(url)
    }

    private static func status(of folder: ScanFolder) -> LibraryFolderStatus {
        var stale = false
        guard let url = try? URL(
            resolvingBookmarkData: folder.bookmark,
            options: [.withoutUI, .withoutMounting],
            relativeTo: nil,
            bookmarkDataIsStale: &stale
        ) else {
            return LibraryFolderStatus(isAvailable: false, path: nil)
        }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        let reachable = (try? url.checkResourceIsReachable()) ?? false
        return LibraryFolderStatus(isAvailable: reachable, path: canonicalPath(url))
    }

    static func canonicalPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

nonisolated enum LibraryScanExclusions {
    static let reservedDeviceFolders: Set<String> = FileLocations.excludedDocumentFolders.union(["Books", "Downloads", "Inbox"])

    static func normalize(_ value: String) -> String? {
        let parts = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "." }
        guard !parts.isEmpty, !parts.contains("..") else { return nil }
        return parts.joined(separator: "/")
    }

    static func matching(path: String, in exclusions: [String]) -> [String] {
        guard let normalized = normalize(path) else { return [] }
        let lower = normalized.lowercased()
        let components = Set(lower.split(separator: "/").map(String.init))
        return exclusions.filter { exclusion in
            guard let candidate = normalize(exclusion)?.lowercased() else { return false }
            if lower == candidate || lower.hasPrefix(candidate + "/") { return true }
            return !candidate.contains("/") && components.contains(candidate)
        }
    }

    static func canExclude(_ group: FolderGroup, in section: LibraryFolderSection) -> Bool {
        guard let path = normalize(group.path) else { return false }
        switch section.location {
        case .onDevice:
            return !reservedDeviceFolders.contains(where: { $0.caseInsensitiveCompare(path) == .orderedSame })
        case .scanFolder:
            return true
        case .external:
            return false
        }
    }
}

enum LibraryScanFolderAdder {
    static func add(_ url: URL, store: LibraryStore, router: AppRouter) async {
        let folders = store.scanFolders
        async let pickedPath = LibraryFolderProbe.canonicalPath(ofPicked: url)
        async let documentsPath = LibraryFolderProbe.canonicalPath(ofPicked: FileLocations.documents)
        async let existing = LibraryFolderProbe.probe(folders)
        let path = await pickedPath
        let documents = await documentsPath
        let existingStatus = await existing
        if path == documents || path.hasPrefix(documents + "/") {
            router.showToast(String(localized: "This folder is inside On My iPad › RBook, which RBook already scans."))
            return
        }
        if let duplicate = folders.first(where: { existingStatus[$0.id]?.path == path }) {
            router.showToast(String(localized: "“\(duplicate.displayName)” is already added."))
            if router.section != .folders {
                router.select(.folders)
            }
            return
        }
        if let parent = folders.first(where: { folder in
            guard let existingPath = existingStatus[folder.id]?.path else { return false }
            return existingPath == "/" || path.hasPrefix(existingPath + "/")
        }) {
            router.showToast(String(localized: "This folder is inside “\(parent.displayName)”, which RBook already scans."))
            if router.section != .folders {
                router.select(.folders)
            }
            return
        }
        if let child = folders.first(where: { folder in
            guard let existingPath = existingStatus[folder.id]?.path else { return false }
            return path == "/" || existingPath.hasPrefix(path + "/")
        }) {
            router.showToast(String(localized: "This folder contains “\(child.displayName)”, which is already added. Remove “\(child.displayName)” first to scan the whole folder."))
            if router.section != .folders {
                router.select(.folders)
            }
            return
        }
        store.lastError = nil
        let before = store.scanFolders.count
        store.addScanFolder(url)
        guard store.scanFolders.count > before else { return }
        router.showToast(String(localized: "Added “\(url.lastPathComponent)”"))
        if router.section != .folders {
            router.select(.folders)
        }
        LibraryScanScheduler.scanWhenIdle(store)
    }
}

struct LibraryDeviceFolderRow: View {
    let scope: ScanScope

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "ipad")
                .font(.title3)
                .foregroundStyle(RBTheme.accent)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("On My iPad › RBook")
                    .font(.body.weight(.medium))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: scope == .selectedFolders ? "minus.circle" : "checkmark.circle.fill")
                .foregroundStyle(scope == .selectedFolders ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.green))
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch scope {
        case .everywhere: String(localized: "Always scanned")
        case .downloads: String(localized: "Only Downloads and Inbox are scanned")
        case .selectedFolders: String(localized: "Not scanned while Scan Area is set to Selected Folders")
        }
    }
}

struct LibraryScanFolderRow: View {
    let folder: ScanFolder
    let count: Int
    let isAvailable: Bool
    let isScanned: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: isAvailable ? "folder.badge.gearshape" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(isAvailable ? RBTheme.accent : Color.orange)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.displayName)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Group {
                    if !isAvailable {
                        Text("Not available. Connect the drive or add the folder again.")
                            .foregroundStyle(.orange)
                    } else if !isScanned {
                        Text("Not scanned while Scan Area is set to Downloads")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(count) books · Added \(folder.addedAt.formatted(date: .abbreviated, time: .omitted))")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .lineLimit(2)
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct LibraryExclusionRow: View {
    let exclusion: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "folder.badge.minus")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 32)
                .accessibilityHidden(true)
            Text(verbatim: exclusion)
                .font(.body)
                .lineLimit(2)
                .truncationMode(.head)
            Spacer(minLength: 8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Skipped when RBook scans for books"))
    }
}
