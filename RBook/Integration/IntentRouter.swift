import Foundation
import Observation

nonisolated enum IntentPendingAction: String, Hashable, Sendable, Codable {
    case importBooks
    case continueReading
    case scan
}

@Observable
final class IntentRouter {
    static let shared = IntentRouter()

    var pendingBookID: UUID?
    var pendingAction: IntentPendingAction?

    init() {}

    func requestOpen(_ bookID: UUID) {
        pendingBookID = bookID
    }

    func request(_ action: IntentPendingAction) {
        pendingAction = action
    }

    func consumeBookID() -> UUID? {
        defer { pendingBookID = nil }
        return pendingBookID
    }

    func consumeAction() -> IntentPendingAction? {
        defer { pendingAction = nil }
        return pendingAction
    }
}
