import Foundation

nonisolated struct ReflowPageCacheFile: Codable, Sendable {
    var fingerprint: String
    var layouts: [String: [Int: Int]]
    var order: [String]
}

final class ReflowPageCache {
    private let bookID: UUID
    private let fingerprint: String
    private var layouts: [String: [Int: Int]] = [:]
    private var order: [String] = []
    private var saveTask: Task<Void, Never>?
    private var dirty = false
    private let maxLayouts = 6

    init(bookID: UUID, fingerprint: String) {
        self.bookID = bookID
        self.fingerprint = fingerprint
        if let data = try? Data(contentsOf: Self.fileURL(for: bookID)),
           let file = try? JSONDecoder().decode(ReflowPageCacheFile.self, from: data),
           file.fingerprint == fingerprint {
            var seen: Set<String> = []
            order = file.order.reversed().filter { file.layouts[$0] != nil && seen.insert($0).inserted }.prefix(maxLayouts).reversed()
            for key in order {
                layouts[key] = file.layouts[key]?.filter { $0.key >= 0 && $0.value > 0 && $0.value <= 1_000_000 }
            }
        }
    }

    static func fileURL(for bookID: UUID) -> URL {
        let dir = FileLocations.cache.appendingPathComponent("ReflowPages", isDirectory: true)
        FileLocations.ensureDirectory(dir)
        return dir.appendingPathComponent(bookID.uuidString + ".json")
    }

    func pages(key: String, chapter: Int) -> Int? {
        layouts[key]?[chapter]
    }

    func all(key: String) -> [Int: Int] {
        layouts[key] ?? [:]
    }

    func set(key: String, chapter: Int, pages: Int) {
        guard pages > 0 else { return }
        if layouts[key]?[chapter] == pages { touch(key); return }
        layouts[key, default: [:]][chapter] = pages
        touch(key)
        dirty = true
        scheduleSave()
    }

    private func touch(_ key: String) {
        if let i = order.firstIndex(of: key) {
            if i != order.count - 1 {
                order.remove(at: i)
                order.append(key)
            }
        } else {
            order.append(key)
        }
        while order.count > maxLayouts {
            let removed = order.removeFirst()
            layouts[removed] = nil
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard dirty else { return }
        dirty = false
        let file = ReflowPageCacheFile(fingerprint: fingerprint, layouts: layouts, order: order)
        let url = Self.fileURL(for: bookID)
        BackgroundPersistence.perform {
            if let data = try? JSONEncoder().encode(file) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
