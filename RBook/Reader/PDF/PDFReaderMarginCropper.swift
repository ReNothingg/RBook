import UIKit
import PDFKit

nonisolated enum PDFReaderCropCache {
    static let queue = DispatchQueue(label: "com.renothingg.rbook.pdf.margins", qos: .utility)

    static func url(bookID: UUID, fingerprint: String) -> URL {
        let directory = FileLocations.cache.appendingPathComponent("PDFMargins", isDirectory: true)
        FileLocations.ensureDirectory(directory)
        let safe = String(fingerprint.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(64))
        return directory.appendingPathComponent("\(bookID.uuidString)-\(safe).json")
    }

    @concurrent static func load(bookID: UUID, fingerprint: String) async -> [Int: CGRect] {
        let target = url(bookID: bookID, fingerprint: fingerprint)
        guard let data = queue.sync(execute: { try? Data(contentsOf: target) }),
              let raw = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return [:] }
        var result: [Int: CGRect] = [:]
        for (key, values) in raw {
            guard let index = Int(key), index >= 0 else { continue }
            if values.count == 4, values.allSatisfy({ $0.isFinite }) {
                result[index] = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
            } else {
                result[index] = .null
            }
        }
        return result
    }

    static func save(_ map: [Int: CGRect], bookID: UUID, fingerprint: String) {
        var raw: [String: [Double]] = [:]
        for (index, rect) in map {
            raw[String(index)] = rect.isNull ? [] : [rect.minX, rect.minY, rect.width, rect.height].map { Double($0) }
        }
        guard let data = try? JSONEncoder().encode(raw) else { return }
        queue.async {
            try? data.write(to: url(bookID: bookID, fingerprint: fingerprint), options: .atomic)
        }
    }
}

final class PDFReaderMarginCropper {
    unowned let controller: PDFReaderController
    private let bookID: UUID
    private let fingerprint: String
    private(set) var isActive = false
    private var computed: [Int: CGRect] = [:]
    private var pending: Set<Int> = []
    private var targets: [Int: CGRect] = [:]

    func croppedBox(for index: Int) -> CGRect? {
        targets[index]
    }
    private var cacheLoaded = false
    private var cacheDirty = false
    private var analysisTask: Task<Void, Never>?
    private var applyTask: Task<Void, Never>?

    init(controller: PDFReaderController) {
        self.controller = controller
        self.bookID = controller.book.id
        self.fingerprint = controller.book.fingerprint.isEmpty ? controller.url.lastPathComponent : controller.book.fingerprint
    }

    func activate() {
        guard !isActive, controller.document != nil, controller.pageCount > 0 else { return }
        isActive = true
        pending.formUnion(computed.keys)
        let bookID = self.bookID
        let fingerprint = self.fingerprint
        let pageCount = controller.pageCount
        let needsCache = !cacheLoaded
        analysisTask?.cancel()
        analysisTask = Task { [weak self] in
            if needsCache {
                let cached = await PDFReaderCropCache.load(bookID: bookID, fingerprint: fingerprint)
                guard let self, !Task.isCancelled else { return }
                self.cacheLoaded = true
                for (index, rect) in cached where index < pageCount && self.computed[index] == nil {
                    self.computed[index] = rect
                    self.pending.insert(index)
                }
            }
            guard let self, self.isActive, !Task.isCancelled else { return }
            self.scheduleApply(delay: 0)
            await self.analyzeRemaining()
        }
    }

    func deactivate() {
        let wasActive = isActive
        isActive = false
        analysisTask?.cancel()
        analysisTask = nil
        applyTask?.cancel()
        applyTask = nil
        if wasActive { persist() }
        guard controller.document != nil, !targets.isEmpty else { return }
        let restoreZoom = controller.isAtAutoScale
        let indices = Set(targets.keys)
        targets.removeAll()
        controller.withPreservedLocation {
            controller.applyPageBoxes(indices)
            if restoreZoom { controller.applyZoom() }
        }
        controller.markup.invalidateOverlayLayout()
    }

    func prepareForClose() {
        isActive = false
        analysisTask?.cancel()
        applyTask?.cancel()
        persist()
    }

    func persistIfNeeded() {
        persist()
    }

    func suspend() {
        analysisTask?.cancel()
        analysisTask = nil
        applyTask?.cancel()
        applyTask = nil
        persist()
    }

    func resume() {
        guard isActive else { return }
        isActive = false
        activate()
    }

    private func persist() {
        guard cacheDirty else { return }
        cacheDirty = false
        PDFReaderCropCache.save(computed, bookID: bookID, fingerprint: fingerprint)
    }

    private func analyzeRemaining() async {
        let count = controller.pageCount
        let worker = controller.renderWorker
        var batchesSinceSave = 0
        while isActive && !Task.isCancelled {
            let batch = nextBatch(around: controller.status.locator.index, count: count, size: 6)
            if batch.isEmpty { break }
            let results = await worker.contentBounds(for: batch)
            guard isActive, !Task.isCancelled else { return }
            for index in batch {
                computed[index] = results[index] ?? .null
                pending.insert(index)
            }
            cacheDirty = true
            batchesSinceSave += 1
            if batchesSinceSave >= 40 {
                batchesSinceSave = 0
                persist()
            }
            scheduleApply(delay: 0.6)
        }
        persist()
    }

    private func nextBatch(around center: Int, count: Int, size: Int) -> [Int] {
        guard count > 0 else { return [] }
        var batch: [Int] = []
        let start = max(0, min(count - 1, center))
        var distance = 0
        while batch.count < size && distance < count {
            let forward = start + distance
            if forward < count, computed[forward] == nil, !batch.contains(forward) { batch.append(forward) }
            if batch.count < size, distance > 0 {
                let backward = start - distance
                if backward >= 0, computed[backward] == nil, !batch.contains(backward) { batch.append(backward) }
            }
            distance += 1
        }
        return batch
    }

    private func scheduleApply(delay: Double) {
        guard applyTask == nil else { return }
        applyTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            while let self, !Task.isCancelled, self.isActive, self.isUserInteracting {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard let self, !Task.isCancelled else { return }
            self.applyTask = nil
            self.applyPending()
        }
    }

    private var isUserInteracting: Bool {
        guard let scrollView = controller.observedScrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating || scrollView.isZooming || controller.pencilStroke != nil || controller.markup.isDrawing
    }

    private func applyPending() {
        guard isActive, controller.isSceneActive, !controller.isClosed, let document = controller.document, !pending.isEmpty else { return }
        let indices = pending
        pending.removeAll()
        var changed: Set<Int> = []
        for index in indices {
            guard let page = document.page(at: index), let rect = computed[index], !rect.isNull else { continue }
            let original = controller.originalBox(for: page, index: index)
            let target = rect.intersection(original)
            guard !target.isNull, target.width > 10, target.height > 10 else { continue }
            if controller.originalBoxes[index] == nil { controller.originalBoxes[index] = original }
            if targets[index] != target {
                targets[index] = target
                changed.insert(index)
            }
        }
        guard !changed.isEmpty else { return }
        let restoreZoom = controller.isAtAutoScale
        controller.withPreservedLocation {
            controller.applyPageBoxes(changed)
            if restoreZoom { controller.applyZoom() }
        }
        controller.markup.invalidateOverlayLayout()
        controller.updateImageRegionOverlay()
    }
}
