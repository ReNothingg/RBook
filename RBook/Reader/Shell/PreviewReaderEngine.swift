import SwiftUI
import UIKit
import Observation

@Observable
final class PreviewReaderEngine: ReaderEngine {
    let renderer: RendererKind
    private(set) var status: ReaderStatus
    let toc: [TOCEntry]
    private(set) var isMarkupActive = false
    private(set) var appearance: ReaderAppearance
    private(set) var highlightedSegmentID: Int?

    @ObservationIgnored weak var host: ReaderHost?
    @ObservationIgnored private let pageCount: Int
    @ObservationIgnored private let pagesPerChapter = 20

    var supportsMarkup: Bool { true }
    var supportsThumbnails: Bool { true }

    private static let sentences = [
        "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.",
        "However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed in the minds of the surrounding families.",
        "He is considered as the rightful property of some one or other of their daughters.",
        "My dear Mr. Bennet, said his lady to him one day, have you heard that Netherfield Park is let at last?",
        "Mr. Bennet replied that he had not.",
        "But it is, returned she; for Mrs. Long has just been here, and she told me all about it."
    ]

    init(host: ReaderHost, appearance: ReaderAppearance, renderer: RendererKind = .reflowable, pageCount: Int = 240) {
        self.host = host
        self.appearance = appearance
        self.renderer = renderer
        self.pageCount = max(pageCount, 1)
        let chapters = max(pageCount / 20, 1)
        self.toc = (0..<chapters).map { index in
            TOCEntry(id: index, title: String(localized: "Chapter \(index + 1)"), level: index % 4 == 3 ? 1 : 0, index: renderer == .reflowable ? index : index * 20)
        }
        self.status = ReaderStatus(locator: .start, pageNumber: 1, pageCount: max(pageCount, 1), chapterIndex: 0, chapterTitle: String(localized: "Chapter 1"), chapterPage: 1, chapterPageCount: 20, isReady: true)
    }

    var colorScheme: ReaderColorScheme {
        renderer == .reflowable ? appearance.reflow.colorScheme : appearance.fixed.colorScheme
    }

    func makeView() -> AnyView {
        AnyView(PreviewReaderPage(engine: self))
    }

    func go(to locator: ReaderLocator, animated: Bool) {
        setPage(Int(locator.progression * Double(pageCount)) + 1)
    }

    func go(toProgression progression: Double) {
        setPage(Int(progression * Double(pageCount)) + 1)
    }

    func go(toPage pageNumber: Int) {
        setPage(pageNumber)
    }

    func go(to entry: TOCEntry) {
        setPage(renderer == .reflowable ? entry.index * pagesPerChapter + 1 : entry.index + 1)
    }

    func nextPage(animated: Bool) {
        setPage(status.pageNumber + 1)
    }

    func previousPage(animated: Bool) {
        setPage(status.pageNumber - 1)
    }

    func apply(_ appearance: ReaderAppearance) {
        self.appearance = appearance
    }

    func search(_ query: String) async -> [ReaderSearchResult] {
        try? await Task.sleep(for: .milliseconds(200))
        let needle = query.lowercased()
        var results: [ReaderSearchResult] = []
        for page in stride(from: 3, to: pageCount, by: 17) {
            let sentence = Self.sentences[page % Self.sentences.count]
            guard let range = sentence.lowercased().range(of: needle) else { continue }
            let lower = sentence.distance(from: sentence.startIndex, to: range.lowerBound)
            let upper = sentence.distance(from: sentence.startIndex, to: range.upperBound)
            let start = sentence.index(sentence.startIndex, offsetBy: lower)
            let end = sentence.index(sentence.startIndex, offsetBy: upper)
            let chapter = page / pagesPerChapter
            results.append(ReaderSearchResult(
                id: results.count,
                locator: locator(forPage: page),
                matchIndex: results.count,
                snippetBefore: String(sentence[..<start]),
                match: String(sentence[start..<end]),
                snippetAfter: String(sentence[end...]),
                sectionTitle: String(localized: "Chapter \(chapter + 1)"),
                pageLabel: String(localized: "Page \(page)")
            ))
        }
        return results
    }

    func show(_ result: ReaderSearchResult) {
        go(to: result.locator, animated: false)
    }

    func clearSearch() {}

    func annotationsDidChange(_ annotations: [Annotation]) {}

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment] {
        let startPage = locator.map { Int($0.progression * Double(pageCount)) + 1 } ?? status.pageNumber
        guard startPage <= pageCount else { return [] }
        var segments: [SpeechSegment] = []
        var page = startPage
        var id = startPage * 10
        while segments.count < maxCount, page <= pageCount {
            for (offset, sentence) in Self.sentences.enumerated() where segments.count < maxCount {
                let loc = ReaderLocator(index: (page - 1) / pagesPerChapter, offset: 0, textOffset: page * 1000 + offset * 100, progression: Double(page - 1) / Double(pageCount))
                segments.append(SpeechSegment(id: id, text: sentence, locator: loc, anchor: nil, language: "en"))
                id += 1
            }
            page += 1
        }
        return segments
    }

    func highlightSpeech(_ segment: SpeechSegment?) {
        highlightedSegmentID = segment?.id
        if let segment {
            let page = Int(segment.locator.progression * Double(pageCount)) + 1
            if page != status.pageNumber { setPage(page) }
        }
    }

    func setMarkupActive(_ active: Bool) {
        isMarkupActive = active
        host?.readerMarkupStateDidChange(isActive: active)
    }

    func thumbnail(forPage index: Int, maxSize: CGSize) async -> UIImage? {
        let size = CGSize(width: maxSize.width, height: maxSize.width * 1.38)
        let background = UIColor(Color(hex: colorScheme.backgroundHex))
        let foreground = UIColor(Color(hex: colorScheme.textHex))
        return UIGraphicsImageRenderer(size: size).image { context in
            background.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            foreground.withAlphaComponent(0.35).setFill()
            var y: CGFloat = size.height * 0.12
            while y < size.height * 0.88 {
                context.fill(CGRect(x: size.width * 0.12, y: y, width: size.width * 0.76, height: 3))
                y += 11
            }
            let label = "\(index + 1)" as NSString
            label.draw(at: CGPoint(x: size.width / 2 - 8, y: size.height - 22), withAttributes: [.font: UIFont.systemFont(ofSize: 12), .foregroundColor: foreground])
        }
    }

    func exportAnnotatedCopy() async -> URL? { nil }

    private func locator(forPage page: Int) -> ReaderLocator {
        let clamped = min(max(page, 1), pageCount)
        let index = renderer == .reflowable ? (clamped - 1) / pagesPerChapter : clamped - 1
        return ReaderLocator(index: index, offset: 0, textOffset: nil, progression: Double(clamped - 1) / Double(pageCount))
    }

    private func setPage(_ page: Int) {
        let clamped = min(max(page, 1), pageCount)
        let chapter = (clamped - 1) / pagesPerChapter
        status = ReaderStatus(
            locator: locator(forPage: clamped),
            pageNumber: clamped,
            pageCount: pageCount,
            chapterIndex: chapter,
            chapterTitle: String(localized: "Chapter \(chapter + 1)"),
            chapterPage: (clamped - 1) % pagesPerChapter + 1,
            chapterPageCount: pagesPerChapter,
            isReady: true
        )
        host?.readerStatusDidChange(status)
    }
}

private struct PreviewReaderPage: View {
    let engine: PreviewReaderEngine

    var body: some View {
        let scheme = engine.colorScheme
        GeometryReader { geo in
            ZStack {
                scheme.background
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(engine.status.chapterTitle ?? "")
                            .font(.system(size: 30, weight: .bold, design: .serif))
                        ForEach(0..<5, id: \.self) { paragraph in
                            Text(paragraphText(paragraph))
                                .font(.system(size: engine.appearance.reflow.fontSize, design: .serif))
                                .lineSpacing(engine.appearance.reflow.fontSize * (engine.appearance.reflow.lineHeight - 1))
                        }
                    }
                    .foregroundStyle(scheme.text)
                    .padding(.horizontal, max(engine.appearance.reflow.horizontalMargin, 24) + 40)
                    .padding(.vertical, 90)
                }
                .scrollDisabled(true)
                if engine.isMarkupActive {
                    RoundedRectangle(cornerRadius: 0)
                        .strokeBorder(RBTheme.accent.opacity(0.4), lineWidth: 3)
                }
            }
            .contentShape(.rect)
            .onTapGesture { location in
                engine.host?.readerDidTap(at: location, in: geo.size)
            }
        }
    }

    private func paragraphText(_ index: Int) -> String {
        let base = engine.status.pageNumber + index
        return (0..<3).map { offset in
            PreviewReaderPage.sentences[(base + offset) % PreviewReaderPage.sentences.count]
        }.joined(separator: " ")
    }

    private static let sentences = [
        "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.",
        "However little known the feelings or views of such a man may be on his first entering a neighbourhood.",
        "This truth is so well fixed in the minds of the surrounding families, that he is considered the rightful property of one of their daughters.",
        "My dear Mr. Bennet, said his lady to him one day, have you heard that Netherfield Park is let at last?",
        "Mr. Bennet replied that he had not."
    ]
}

extension ReaderSession {
    static func preview(renderer: RendererKind = .reflowable) -> ReaderSession {
        var book = Book(
            source: .documents(relativePath: "Books/Pride and Prejudice.epub"),
            origin: .imported,
            fileName: "Pride and Prejudice.epub",
            format: renderer == .pdf ? .pdf : .epub,
            fileSize: 1_250_000,
            fileModifiedAt: nil,
            fingerprint: "preview"
        )
        book.authors = ["Jane Austen"]
        book.bookmarks = [Bookmark(locator: ReaderLocator(index: 0, progression: 0.05), title: "Chapter 1")]
        book.annotations = [
            Annotation(anchor: TextAnchor(index: 0, start: 0, end: 40), text: "It is a truth universally acknowledged", note: "The famous opening line.", color: .yellow, progression: 0.01),
            Annotation(anchor: TextAnchor(index: 1, start: 10, end: 60), text: "My dear Mr. Bennet, said his lady to him one day", color: .green, style: .underline, progression: 0.09)
        ]
        let session = ReaderSession(bookID: book.id)
        session.configurePreview(book: book) { host in
            PreviewReaderEngine(host: host, appearance: AppSettings.shared.readerAppearance, renderer: renderer)
        }
        return session
    }
}

#Preview("Reader – Reflowable", traits: .landscapeLeft) {
    ReaderScreen(session: .preview())
        .environment(AppRouter())
}

#Preview("Reader – PDF", traits: .portrait) {
    ReaderScreen(session: .preview(renderer: .pdf))
        .environment(AppRouter())
}
