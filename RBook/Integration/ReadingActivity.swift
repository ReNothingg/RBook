import SwiftUI
import CoreSpotlight
import AppIntents
import UniformTypeIdentifiers

enum ReadingActivity {
    nonisolated static let type = "com.renothingg.RBook.reading"
    nonisolated static let bookIDKey = "bookID"
    static let thumbnailSize = 240

    static func configure(_ activity: NSUserActivity, bookID: UUID, thumbnail: Data?) {
        guard let book = LibraryStore.shared.book(id: bookID), book.isVisible else {
            activity.isEligibleForHandoff = false
            activity.isEligibleForSearch = false
            activity.isEligibleForPrediction = false
            return
        }
        let identifier = bookID.uuidString
        activity.title = book.title
        activity.userInfo = [bookIDKey: identifier]
        activity.requiredUserInfoKeys = [bookIDKey]
        activity.targetContentIdentifier = identifier
        activity.persistentIdentifier = identifier
        activity.isEligibleForHandoff = true
        activity.isEligibleForSearch = true
        activity.isEligibleForPrediction = true
        activity.keywords = Set(IntegrationBookText.keywords(book) + [book.title])
        activity.appEntityIdentifier = EntityIdentifier(for: BookEntity.self, identifier: bookID)

        let attributes = CSSearchableItemAttributeSet(contentType: IntegrationContentTypes.type(for: book.format))
        attributes.title = book.title
        attributes.displayName = book.title
        attributes.contentDescription = IntegrationBookText.description(book)
        if !book.authors.isEmpty {
            attributes.authorNames = book.authors
        }
        attributes.keywords = IntegrationBookText.keywords(book)
        attributes.thumbnailData = thumbnail
        attributes.lastUsedDate = .now
        attributes.relatedUniqueIdentifier = identifier
        attributes.domainIdentifier = SpotlightIndexer.domainIdentifier
        activity.contentAttributeSet = attributes
    }
}

private struct ReadingUserActivityModifier: ViewModifier {
    let bookID: UUID?

    @State private var thumbnail: Data?
    @State private var thumbnailBookID: UUID?

    func body(content: Content) -> some View {
        content
            .userActivity(ReadingActivity.type, isActive: bookID != nil) { activity in
                guard let bookID else { return }
                ReadingActivity.configure(activity, bookID: bookID, thumbnail: thumbnailBookID == bookID ? thumbnail : nil)
            }
            .task(id: bookID) {
                guard let bookID else {
                    thumbnail = nil
                    thumbnailBookID = nil
                    return
                }
                let hasCover = LibraryStore.shared.book(id: bookID)?.hasCover ?? false
                let data = hasCover ? await IntegrationCoverThumbnail.load(for: bookID, maxPixelSize: ReadingActivity.thumbnailSize) : nil
                guard !Task.isCancelled else { return }
                thumbnail = data
                thumbnailBookID = bookID
            }
    }
}

extension View {
    func readingUserActivity(bookID: UUID?) -> some View {
        modifier(ReadingUserActivityModifier(bookID: bookID))
    }
}
