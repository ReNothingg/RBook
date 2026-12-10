import SwiftUI
import UIKit
import Observation
import PencilKit

@Observable
final class ImagePagesReaderEngine: ReaderEngine {
    let renderer: RendererKind = .imagePages
    private(set) var status: ReaderStatus
    let toc: [TOCEntry]
    let supportsMarkup = true
    private(set) var isMarkupActive = false
    private(set) var supportsSearch = false
    let supportsTextSelection = false
    let supportsThumbnails = true
    private(set) var supportsSpeech = false
    private(set) var schemeBackground: Color
    private(set) var isRightToLeft: Bool

    @ObservationIgnored private let session: ImagePagesSession
    @ObservationIgnored private weak var host: ReaderHost?
    @ObservationIgnored private let book: Book
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var statusFlushScheduled = false
    @ObservationIgnored private var pendingStatus: ReaderStatus?
    @ObservationIgnored private var textProbeTask: Task<Void, Never>?
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var sortedTOC: [TOCEntry]

    init(document: ImagePageDocument, book: Book, host: ReaderHost, appearance: ReaderAppearance) {
        let session = ImagePagesSession(document: document, book: book, appearance: appearance)
        self.session = session
        self.host = host
        self.book = book
        self.toc = document.toc
        self.sortedTOC = document.toc.sorted { $0.index == $1.index ? $0.id < $1.id : $0.index < $1.index }
        var initial = ReaderStatus()
        initial.pageCount = max(session.pageCount, 1)
        initial.pageNumber = min(session.displayPage + 1, max(session.pageCount, 1))
        initial.locator = ReaderLocator(index: session.page, offset: session.offset, textOffset: nil, progression: session.progression)
        self.status = initial
        self.schemeBackground = Color(uiColor: session.style.backgroundColor)
        self.isRightToLeft = session.isRightToLeft
        session.onPositionChange = { [weak self] in
            self?.positionDidChange()
        }
        session.onFirstImage = { [weak self] in
            self?.markReady()
        }
        session.markup.onActiveChange = { [weak self] active in
            guard let self, !self.isClosed else { return }
            if self.isMarkupActive != active {
                self.isMarkupActive = active
            }
            self.host?.readerMarkupStateDidChange(isActive: active)
        }
        session.markup.onCanvasSetChange = { [weak self] in
            self?.session.rootView?.markupDidChange()
        }
        session.markup.onStrokeBegan = { [weak self] in
            self?.session.rootView?.modeView?.haltMomentum()
        }
        session.start()
        status = makeStatus()
        probeText()
    }

    func makeView() -> AnyView {
        AnyView(ImagePagesReaderContainer(engine: self))
    }

    func makeRootView() -> ImagePagesRootView {
        let view = ImagePagesRootView(session: session)
        view.onTap = { [weak self] location, size in
            self?.host?.readerDidTap(at: location, in: size)
        }
        view.onDismantle = { [weak self] dismantled in
            self?.rootViewWillDismantle(dismantled)
        }
        session.rootView = view
        return view
    }

    func rootViewWillDismantle(_ view: ImagePagesRootView) {
        view.modeView?.teardown()
        if session.rootView === view {
            session.rootView = nil
        }
    }

    private func probeText() {
        let store = session.textStore
        textProbeTask = Task { [weak self] in
            let hasText = await Self.detectText(store: store)
            guard let self, !Task.isCancelled, hasText else { return }
            self.supportsSearch = true
            self.supportsSpeech = true
        }
    }

    @concurrent private static func detectText(store: ImagePagesTextStore) async -> Bool {
        store.hasAnyText()
    }

    private func markReady() {
        guard !isReady else { return }
        isReady = true
        publish(makeStatus(), immediately: true)
    }

    private func positionDidChange() {
        let next = makeStatus()
        let immediate = next.pageNumber != status.pageNumber || next.isReady != status.isReady || next.chapterIndex != status.chapterIndex || next.pageCount != status.pageCount
        publish(next, immediately: immediate)
    }

    private func makeStatus() -> ReaderStatus {
        var s = ReaderStatus()
        let count = max(session.pageCount, 1)
        s.pageCount = count
        s.pageNumber = min(max(session.displayPage + 1, 1), count)
        s.locator = ReaderLocator(index: session.page, offset: session.offset, textOffset: nil, progression: min(max(session.progression, 0), 1))
        s.isReady = isReady
        if let (index, entry) = tocEntry(for: session.displayPage) {
            s.chapterIndex = toc.firstIndex(where: { $0.id == entry.id }) ?? index
            s.chapterTitle = entry.title
            let nextStart = min(sortedTOC.dropFirst(index + 1).first { $0.index > entry.index }?.index ?? session.pageCount, session.pageCount)
            let length = max(1, nextStart - entry.index)
            s.chapterPage = min(max(session.displayPage - entry.index + 1, 1), length)
            s.chapterPageCount = length
        } else {
            s.chapterIndex = 0
            s.chapterTitle = nil
            s.chapterPage = nil
            s.chapterPageCount = nil
        }
        return s
    }

    private func tocEntry(for page: Int) -> (Int, TOCEntry)? {
        var result: (Int, TOCEntry)?
        for (i, entry) in sortedTOC.enumerated() {
            if entry.index <= page {
                result = (i, entry)
            } else {
                break
            }
        }
        return result
    }

    private func publish(_ next: ReaderStatus, immediately: Bool) {
        guard !isClosed else { return }
        if immediately {
            pendingStatus = nil
            if next != status { status = next }
            host?.readerStatusDidChange(next)
            return
        }
        pendingStatus = next
        guard !statusFlushScheduled else { return }
        statusFlushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.statusFlushScheduled = false
            guard let pending = self.pendingStatus, !self.isClosed else { return }
            self.pendingStatus = nil
            if pending != self.status { self.status = pending }
            self.host?.readerStatusDidChange(pending)
        }
    }

    func go(to locator: ReaderLocator, animated: Bool) {
        guard session.pageCount > 0 else { return }
        let page = min(max(locator.index, 0), session.pageCount - 1)
        let offset = session.appearance.fixed.paging == .vertical ? locator.offset : 0
        if let mode = session.rootView?.modeView {
            mode.show(page: page, offset: offset, animated: animated)
        } else {
            session.setPendingPosition(page: page, offset: offset)
            positionDidChange()
        }
    }

    func go(toProgression progression: Double) {
        guard session.pageCount > 0 else { return }
        let p = progression.isFinite ? min(max(progression, 0), 1) : 0
        if let mode = session.rootView?.modeView {
            mode.show(progression: p)
        } else {
            let page = Int((p * Double(session.pageCount - 1)).rounded())
            session.setPendingPosition(page: page, offset: 0)
            positionDidChange()
        }
    }

    func go(toPage pageNumber: Int) {
        go(to: ReaderLocator(index: pageNumber - 1, offset: 0, textOffset: nil, progression: 0), animated: false)
    }

    func go(to entry: TOCEntry) {
        go(to: ReaderLocator(index: entry.index, offset: 0, textOffset: nil, progression: 0), animated: false)
    }

    func nextPage(animated: Bool) {
        session.rootView?.modeView?.step(forward: true, animated: animated)
    }

    func previousPage(animated: Bool) {
        session.rootView?.modeView?.step(forward: false, animated: animated)
    }

    func apply(_ appearance: ReaderAppearance) {
        guard appearance != session.appearance else { return }
        let change = session.apply(appearance)
        if change.style {
            schemeBackground = Color(uiColor: session.style.backgroundColor)
        }
        if isRightToLeft != session.isRightToLeft {
            isRightToLeft = session.isRightToLeft
        }
        session.rootView?.appearanceDidChange(change)
    }

    func search(_ query: String) async -> [ReaderSearchResult] {
        guard supportsSearch else { return [] }
        return await ImagePagesTextSearch.search(store: session.textStore, query: query, toc: toc)
    }

    func show(_ result: ReaderSearchResult) {
        let page = result.locator.index
        guard page >= 0, page < session.pageCount else { return }
        go(to: ReaderLocator(index: page, offset: 0, textOffset: nil, progression: result.locator.progression), animated: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.session.rootView?.modeView?.flash(page: page)
        }
    }

    func clearSearch() {}

    func annotationsDidChange(_ annotations: [Annotation]) {}

    func reveal(_ annotation: Annotation) {
        go(to: ReaderLocator(index: annotation.anchor.index, offset: 0, textOffset: nil, progression: annotation.progression), animated: false)
    }

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment] {
        guard supportsSpeech else { return [] }
        let startPage = locator?.index ?? session.displayPage
        let startOffset = locator?.textOffset
        let language = book.language ?? session.document.metadata.language
        return await ImagePagesTextSearch.speechSegments(store: session.textStore, startPage: startPage, startOffset: startOffset, maxCount: maxCount, fallbackLanguage: language)
    }

    func highlightSpeech(_ segment: SpeechSegment?) {
        guard let segment, let mode = session.rootView?.modeView else { return }
        let page = segment.locator.index
        guard page >= 0, page < session.pageCount, !mode.isPageVisible(page) else { return }
        mode.show(page: page, offset: 0, animated: true)
    }

    func setMarkupActive(_ active: Bool) {
        session.markup.setActive(active)
    }

    func thumbnail(forPage index: Int, maxSize: CGSize) async -> UIImage? {
        guard index >= 0, index < session.pageCount, maxSize.width > 0, maxSize.height > 0 else { return nil }
        let scale = session.screenScale
        let maxPixel = Int((max(maxSize.width, maxSize.height) * scale).rounded())
        guard let image = await Self.makeThumbnail(loader: session.loader, index: index, maxPixel: maxPixel) else { return nil }
        return UIImage(cgImage: image, scale: scale, orientation: .up)
    }

    @concurrent private static func makeThumbnail(loader: any ImagePageLoader, index: Int, maxPixel: Int) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        return ImagePagesRaster.thumbnail(loader: loader, index: index, maxPixel: maxPixel)
    }

    func exportAnnotatedCopy() async -> URL? {
        let drawings = session.markup.drawingsForExport()
        let pages = session.markup.pagesWithDrawings
        let title = book.title.isEmpty ? Book.titleFromFileName(book.fileName) : book.title
        return await ImagePagesExporter.export(loader: session.loader, title: title, author: book.displayAuthors, bookID: book.id, liveDrawings: drawings, drawingPages: pages)
    }

    func setSceneActive(_ active: Bool) {
        guard !isClosed else { return }
        session.setSceneActive(active)
    }

    func trimMemory() {
        session.trimMemory()
    }

    func prepareForClose() {
        guard !isClosed else { return }
        if session.markup.isActive {
            session.markup.setActive(false)
        }
        if let pending = pendingStatus {
            pendingStatus = nil
            status = pending
            host?.readerStatusDidChange(pending)
        }
        isClosed = true
        textProbeTask?.cancel()
        session.rootView?.modeView?.teardown()
        session.invalidate()
        host = nil
    }
}

private struct ImagePagesReaderContainer: View {
    let engine: ImagePagesReaderEngine

    var body: some View {
        ImagePagesRepresentable(engine: engine)
            .background(engine.schemeBackground)
            .ignoresSafeArea()
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Document pages"))
    }
}

private struct ImagePagesRepresentable: UIViewRepresentable {
    let engine: ImagePagesReaderEngine

    func makeUIView(context: Context) -> ImagePagesRootView {
        engine.makeRootView()
    }

    func updateUIView(_ uiView: ImagePagesRootView, context: Context) {}

    static func dismantleUIView(_ uiView: ImagePagesRootView, coordinator: ()) {
        uiView.dismantle()
    }
}
