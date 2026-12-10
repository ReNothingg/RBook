import Foundation
import UIKit

enum BackgroundPersistence {
    nonisolated static let queue = DispatchQueue(label: "com.renothingg.rbook.persistence", qos: .utility)

    static func perform(on queue: DispatchQueue = queue, _ work: @escaping @Sendable () -> Void) {
        let lease = PersistenceLease()
        queue.async {
            work()
            Task { @MainActor in
                lease.end()
            }
        }
    }

    @discardableResult
    static func run(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let lease = PersistenceLease()
        return Task {
            await work()
            lease.end()
        }
    }

    static func value<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        let lease = PersistenceLease()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result(catching: work))
                Task { @MainActor in lease.end() }
            }
        }
    }
}

private final class PersistenceLease {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init() {
        identifier = UIApplication.shared.beginBackgroundTask(withName: "RBook.Save") { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        let current = identifier
        identifier = .invalid
        UIApplication.shared.endBackgroundTask(current)
    }
}
