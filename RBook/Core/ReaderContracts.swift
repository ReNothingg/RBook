import SwiftUI
import UIKit

nonisolated struct ReaderStatus: Hashable, Sendable {
    var locator: ReaderLocator = .start
    var pageNumber: Int = 1
    var pageCount: Int = 1
    var chapterIndex: Int = 0
    var chapterTitle: String?
    var chapterPage: Int?
    var chapterPageCount: Int?
    var isReady: Bool = false

    var progression: Double { locator.progression }
    var isAtEnd: Bool { pageNumber >= pageCount }
    var isAtStart: Bool { pageNumber <= 1 }
}

nonisolated struct ReaderSearchResult: Identifiable, Hashable, Sendable {
    var id: Int
    var locator: ReaderLocator
    var matchIndex: Int
    var snippetBefore: String
    var match: String
    var snippetAfter: String
    var sectionTitle: String?
    var pageLabel: String?
}

nonisolated struct SpeechSegment: Identifiable, Hashable, Sendable {
    var id: Int
    var text: String
    var locator: ReaderLocator
    var anchor: TextAnchor?
    var language: String?
}

nonisolated struct TextSelection: Hashable, Sendable {
    var text: String
    var anchor: TextAnchor
    var progression: Double
    var rectInView: CGRect?
}

nonisolated enum TextAction: Hashable, Sendable {
    case copy
    case highlight(HighlightColor, AnnotationStyle)
    case addNote
    case translate
    case define
    case webSearch
    case speak
    case share
}

@MainActor
protocol ReaderHost: AnyObject {
    var bookID: UUID { get }
    var appearance: ReaderAppearance { get }
    var annotations: [Annotation] { get }
    var bookmarks: [Bookmark] { get }

    func readerDidTap(at location: CGPoint, in size: CGSize)
    func readerStatusDidChange(_ status: ReaderStatus)
    func readerDidCreateAnnotation(_ annotation: Annotation)
    func readerDidSelectAnnotation(_ id: UUID, sourceRect: CGRect?)
    func readerDidRequest(_ action: TextAction, for selection: TextSelection)
    func readerDidRequestOpenURL(_ url: URL)
    func readerMarkupStateDidChange(isActive: Bool)
}

@MainActor
protocol ReaderEngine: AnyObject {
    var renderer: RendererKind { get }
    var status: ReaderStatus { get }
    var toc: [TOCEntry] { get }
    var supportsMarkup: Bool { get }
    var isMarkupActive: Bool { get }
    var supportsSearch: Bool { get }
    var supportsTextSelection: Bool { get }
    var supportsThumbnails: Bool { get }
    var supportsSpeech: Bool { get }
    var isSettled: Bool { get }

    func makeView() -> AnyView

    func go(to locator: ReaderLocator, animated: Bool)
    func go(toProgression progression: Double)
    func go(toPage pageNumber: Int)
    func go(to entry: TOCEntry)
    func pageLabel(forPage pageNumber: Int) -> String?
    func pageNumber(forLabel label: String) -> Int?
    func nextPage(animated: Bool)
    func previousPage(animated: Bool)

    func apply(_ appearance: ReaderAppearance)

    func search(_ query: String) async -> [ReaderSearchResult]
    func show(_ result: ReaderSearchResult)
    func clearSearch()

    func annotationsDidChange(_ annotations: [Annotation])
    func reveal(_ annotation: Annotation)

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment]
    func highlightSpeech(_ segment: SpeechSegment?)

    func setMarkupActive(_ active: Bool)

    func thumbnail(forPage index: Int, maxSize: CGSize) async -> UIImage?
    func exportAnnotatedCopy() async -> URL?
    func setSceneActive(_ active: Bool)
    func trimMemory()
    func prepareForClose()
}

extension ReaderEngine {
    func pageLabel(forPage pageNumber: Int) -> String? { nil }
    func pageNumber(forLabel label: String) -> Int? { nil }
    var supportsMarkup: Bool { false }
    var isMarkupActive: Bool { false }
    var supportsSearch: Bool { true }
    var supportsTextSelection: Bool { true }
    var supportsThumbnails: Bool { false }
    var supportsSpeech: Bool { true }
    var isSettled: Bool { true }

    func setMarkupActive(_ active: Bool) {}
    func thumbnail(forPage index: Int, maxSize: CGSize) async -> UIImage? { nil }
    func exportAnnotatedCopy() async -> URL? { nil }
    func setSceneActive(_ active: Bool) {}
    func trimMemory() {}
    func prepareForClose() {}
    func reveal(_ annotation: Annotation) {
        go(to: ReaderLocator(index: annotation.anchor.index, offset: 0, textOffset: annotation.anchor.start, progression: annotation.progression), animated: false)
    }
}

@MainActor
enum ReaderEngineRegistry {
    static var factory: ((OpenedDocument, Book, ReaderHost, ReaderAppearance) -> (any ReaderEngine)?)?

    static func makeEngine(document: OpenedDocument, book: Book, host: ReaderHost, appearance: ReaderAppearance) -> (any ReaderEngine)? {
        factory?(document, book, host, appearance)
    }
}
