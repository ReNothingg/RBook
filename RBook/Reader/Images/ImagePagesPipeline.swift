import UIKit

final class ImagePagesCacheEntry {
    let image: CGImage
    let longSide: Int
    let isNatural: Bool
    let treatmentKey: String

    init(image: CGImage, isNatural: Bool, treatmentKey: String) {
        self.image = image
        self.longSide = max(image.width, image.height)
        self.isNatural = isNatural
        self.treatmentKey = treatmentKey
    }

    var cost: Int { image.bytesPerRow * image.height }

    func satisfies(_ needed: Int) -> Bool {
        isNatural || CGFloat(longSide) >= CGFloat(needed) * 0.92
    }
}

nonisolated enum ImagePagesRequestPriority: Sendable {
    case visible
    case prefetch
    case background

    var queuePriority: Operation.QueuePriority {
        switch self {
        case .visible: .veryHigh
        case .prefetch: .normal
        case .background: .veryLow
        }
    }
}

private struct ImagePagesIndexKey: Hashable {
    let page: Int
    let treatmentKey: String
}

private final class ImagePagesPendingDecode {
    let page: Int
    let treatmentKey: String
    let operation: Operation
    var completions: [ObjectIdentifier: (ImagePagesCacheEntry?) -> Void] = [:]

    init(page: Int, treatmentKey: String, operation: Operation) {
        self.page = page
        self.treatmentKey = treatmentKey
        self.operation = operation
    }
}

final class ImagePagesPipeline {
    static let buckets: [Int] = [192, 288, 432, 648, 972, 1458, 2187, 3280, 4920, 7380, 11070, 16384]
    static let maxPixelBudget: CGFloat = 24_000_000

    private let loader: any ImagePageLoader
    private let cache = NSCache<NSString, ImagePagesCacheEntry>()
    private let queue: OperationQueue
    private var pending: [String: ImagePagesPendingDecode] = [:]
    private var index: [ImagePagesIndexKey: Set<Int>] = [:]
    private var pendingCrops: [Int: Operation] = [:]
    private var failedPages: Set<Int> = []
    private var sizeCaps: [Int: Int] = [:]
    private var memoryObserver: NSObjectProtocol?
    private var isInvalidated = false

    var onDecoded: ((Int, ImagePagesDecodeOutput) -> Void)?

    init(loader: any ImagePageLoader) {
        self.loader = loader
        let physical = Double(ProcessInfo.processInfo.physicalMemory)
        let limit = min(max(physical / 12, 96 * 1_048_576), 420 * 1_048_576)
        cache.totalCostLimit = Int(limit)
        cache.countLimit = 160
        queue = OperationQueue()
        queue.name = "RBook.ImagePages.decode"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = ProcessInfo.processInfo.activeProcessorCount >= 6 ? 3 : 2
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.trim()
            }
        }
    }

    func invalidate() {
        isInvalidated = true
        queue.cancelAllOperations()
        queue.isSuspended = false
        pending.removeAll()
        pendingCrops.removeAll()
        cache.removeAllObjects()
        index.removeAll()
        if let memoryObserver {
            NotificationCenter.default.removeObserver(memoryObserver)
        }
        memoryObserver = nil
        onDecoded = nil
    }

    func trim() {
        for (key, entry) in pending where entry.completions.isEmpty && !entry.operation.isExecuting {
            entry.operation.cancel()
            pending[key] = nil
        }
        for (page, operation) in pendingCrops where !operation.isExecuting {
            operation.cancel()
            pendingCrops[page] = nil
        }
        cache.removeAllObjects()
        index.removeAll()
    }

    func setSceneActive(_ active: Bool) {
        guard !isInvalidated else { return }
        queue.isSuspended = !active
    }

    func limit(page: Int, naturalLongSide: Int?) -> Int? {
        switch (naturalLongSide, sizeCaps[page]) {
        case let (natural?, cap?): min(natural, cap)
        case let (natural?, nil): natural
        case let (nil, cap?): cap
        case (nil, nil): nil
        }
    }

    func neededLongSide(fullPixelSize: CGSize, naturalLongSide: Int?) -> Int {
        guard fullPixelSize.width.isFinite, fullPixelSize.height.isFinite,
              fullPixelSize.width > 0, fullPixelSize.height > 0 else { return Self.buckets[0] }
        let rawLong = min(max(fullPixelSize.width, fullPixelSize.height), CGFloat(Self.buckets.last!))
        let shortSide = max(1, min(fullPixelSize.width, fullPixelSize.height))
        let ratio = max(1, rawLong / shortSide)
        let budgetLong = (Self.maxPixelBudget * ratio).squareRoot()
        var needed = Int(min(rawLong, budgetLong).rounded(.up))
        needed = max(needed, Self.buckets[0])
        if let naturalLongSide { needed = min(needed, naturalLongSide) }
        return max(needed, 1)
    }

    func bucket(for needed: Int, naturalLongSide: Int?) -> Int {
        var value = Self.buckets.first { $0 >= needed } ?? Self.buckets[Self.buckets.count - 1]
        if let naturalLongSide { value = min(value, naturalLongSide) }
        return max(value, 1)
    }

    private func key(page: Int, longSide: Int, treatmentKey: String) -> String {
        "\(page)|\(longSide)|\(treatmentKey)"
    }

    func bestCached(page: Int, treatmentKey: String, needed: Int) -> ImagePagesCacheEntry? {
        let indexKey = ImagePagesIndexKey(page: page, treatmentKey: treatmentKey)
        guard var sides = index[indexKey], !sides.isEmpty else { return nil }
        var best: ImagePagesCacheEntry?
        var bestSharp: ImagePagesCacheEntry?
        for side in sides.sorted(by: >) {
            guard let entry = cache.object(forKey: key(page: page, longSide: side, treatmentKey: treatmentKey) as NSString) else {
                sides.remove(side)
                continue
            }
            if entry.satisfies(needed) {
                bestSharp = entry
            } else if best == nil {
                best = entry
            }
        }
        index[indexKey] = sides.isEmpty ? nil : sides
        return bestSharp ?? best
    }

    func request(page: Int, longSide: Int, treatment: ImagePagesTreatment, priority: ImagePagesRequestPriority, wantsCrop: Bool, owner: AnyObject?, completion: ((ImagePagesCacheEntry?) -> Void)?) {
        guard !isInvalidated, page >= 0, page < loader.pageCount else { return }
        let treatmentKey = treatment.cacheKey
        let cacheKey = key(page: page, longSide: longSide, treatmentKey: treatmentKey)
        if let existing = pending[cacheKey] {
            if let owner, let completion {
                existing.completions[ObjectIdentifier(owner)] = completion
            }
            if !existing.operation.isExecuting, existing.operation.queuePriority.rawValue < priority.queuePriority.rawValue {
                existing.operation.queuePriority = priority.queuePriority
            }
            return
        }
        let loader = self.loader
        let operation = BlockOperation { @Sendable in
            let output = ImagePagesRaster.decode(loader: loader, index: page, longSide: longSide, treatment: treatment, computeCrop: wantsCrop)
            Task { @MainActor in
                self.finish(cacheKey: cacheKey, page: page, longSide: longSide, treatmentKey: treatmentKey, output: output)
            }
        }
        operation.queuePriority = priority.queuePriority
        let entry = ImagePagesPendingDecode(page: page, treatmentKey: treatmentKey, operation: operation)
        if let owner, let completion {
            entry.completions[ObjectIdentifier(owner)] = completion
        }
        pending[cacheKey] = entry
        queue.addOperation(operation)
    }

    func requestCrop(page: Int) {
        guard !isInvalidated, page >= 0, page < loader.pageCount, pendingCrops[page] == nil else { return }
        let loader = self.loader
        let operation = BlockOperation { @Sendable in
            let output = ImagePagesRaster.decode(loader: loader, index: page, longSide: 320, treatment: .original, computeCrop: true)
            let slim = ImagePagesDecodeOutput(image: nil, sourceSize: output.sourceSize, isNatural: output.isNatural, crop: output.crop)
            Task { @MainActor in
                self.finishCrop(page: page, output: slim)
            }
        }
        operation.queuePriority = .low
        pendingCrops[page] = operation
        queue.addOperation(operation)
    }

    func hasFailed(page: Int) -> Bool {
        failedPages.contains(page)
    }

    func cancelRequests(otherThan treatmentKey: String) {
        for (cacheKey, entry) in pending where entry.treatmentKey != treatmentKey && !entry.operation.isExecuting {
            entry.operation.cancel()
            pending[cacheKey] = nil
        }
    }

    func cancelRequests(keeping pages: Set<Int>) {
        for (cacheKey, entry) in pending where !pages.contains(entry.page) && !entry.operation.isExecuting {
            entry.operation.cancel()
            pending[cacheKey] = nil
        }
        for (page, operation) in pendingCrops where !pages.contains(page) && !operation.isExecuting {
            operation.cancel()
            pendingCrops[page] = nil
        }
    }

    private func finish(cacheKey: String, page: Int, longSide: Int, treatmentKey: String, output: ImagePagesDecodeOutput) {
        guard !isInvalidated else { return }
        let entry = pending.removeValue(forKey: cacheKey)
        var cached: ImagePagesCacheEntry?
        if let image = output.image {
            let created = ImagePagesCacheEntry(image: image, isNatural: output.isNatural, treatmentKey: treatmentKey)
            cache.setObject(created, forKey: key(page: page, longSide: created.longSide, treatmentKey: treatmentKey) as NSString, cost: created.cost)
            index[ImagePagesIndexKey(page: page, treatmentKey: treatmentKey), default: []].insert(created.longSide)
            cached = created
        } else if output.sourceSize == .zero || longSide <= Self.buckets[0] {
            failedPages.insert(page)
        } else {
            let reduced = max(Self.buckets[0], longSide / 2)
            sizeCaps[page] = min(sizeCaps[page] ?? reduced, reduced)
        }
        onDecoded?(page, output)
        if let entry {
            for completion in entry.completions.values {
                completion(cached)
            }
        }
    }

    private func finishCrop(page: Int, output: ImagePagesDecodeOutput) {
        guard !isInvalidated else { return }
        pendingCrops[page] = nil
        onDecoded?(page, output)
    }
}
