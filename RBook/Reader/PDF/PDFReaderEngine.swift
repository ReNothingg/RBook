import SwiftUI
import UIKit
import PDFKit
import Observation

nonisolated enum PDFReaderPhase: Equatable, Sendable {
    case loading
    case locked
    case ready
    case failed(String)
}

@Observable
final class PDFReaderEngine: ReaderEngine {
    let renderer: RendererKind = .pdf
    private(set) var status = ReaderStatus()
    private(set) var toc: [TOCEntry] = []
    private(set) var isMarkupActive = false
    private(set) var phase: PDFReaderPhase = .loading
    private(set) var currentPageLabel: String?
    private(set) var pageNumbering: PDFReaderPageNumbering = .none
    private(set) var colorScheme: ReaderColorScheme
    private(set) var passwordWasRejected = false
    var isPasswordPromptPresented = false

    @ObservationIgnored let book: Book
    @ObservationIgnored let url: URL
    @ObservationIgnored let controller: PDFReaderController

    var supportsMarkup: Bool { true }
    var supportsSearch: Bool { true }
    var supportsTextSelection: Bool { true }
    var supportsThumbnails: Bool { true }
    var supportsSpeech: Bool { true }

    var pageCount: Int { controller.pageCount }
    var isLocked: Bool { phase == .locked }

    init(url: URL, book: Book, host: ReaderHost, appearance: ReaderAppearance) {
        self.url = url
        self.book = book
        self.colorScheme = appearance.fixed.colorScheme
        self.controller = PDFReaderController(url: url, book: book, appearance: appearance)
        controller.host = host
        controller.engine = self
        controller.load()
    }

    func makeView() -> AnyView {
        AnyView(PDFReaderRootView(engine: self))
    }

    func go(to locator: ReaderLocator, animated: Bool) {
        controller.navigate(to: locator, animated: animated)
    }

    func go(toProgression progression: Double) {
        controller.go(toProgression: progression)
    }

    func go(toPage pageNumber: Int) {
        controller.go(toPage: pageNumber)
    }

    func go(to entry: TOCEntry) {
        controller.go(to: entry)
    }

    func nextPage(animated: Bool) {
        controller.nextPage(animated: animated)
    }

    func previousPage(animated: Bool) {
        controller.previousPage(animated: animated)
    }

    func apply(_ appearance: ReaderAppearance) {
        controller.apply(appearance)
    }

    func search(_ query: String) async -> [ReaderSearchResult] {
        await controller.search(query)
    }

    func show(_ result: ReaderSearchResult) {
        controller.show(result)
    }

    func clearSearch() {
        controller.clearSearch()
    }

    func annotationsDidChange(_ annotations: [Annotation]) {
        controller.annotationsDidChange(annotations)
    }

    func reveal(_ annotation: Annotation) {
        controller.reveal(annotation)
    }

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment] {
        await controller.speechSegments(from: locator, maxCount: maxCount)
    }

    func highlightSpeech(_ segment: SpeechSegment?) {
        controller.highlightSpeech(segment)
    }

    func setMarkupActive(_ active: Bool) {
        controller.setMarkupActive(active)
    }

    func thumbnail(forPage index: Int, maxSize: CGSize) async -> UIImage? {
        await controller.thumbnail(forPage: index, maxSize: maxSize)
    }

    func exportAnnotatedCopy() async -> URL? {
        await controller.exportAnnotatedCopy()
    }

    func prepareForClose() {
        controller.prepareForClose()
        if isMarkupActive { isMarkupActive = false }
        isPasswordPromptPresented = false
    }

    func setSceneActive(_ active: Bool) {
        controller.setSceneActive(active)
    }

    func trimMemory() {
        controller.trimMemory()
    }

    func unlock(with password: String) {
        controller.unlock(with: password)
    }

    func cancelPasswordPrompt() {
        isPasswordPromptPresented = false
        passwordWasRejected = false
    }

    func update(status newStatus: ReaderStatus, pageLabel: String?) {
        if status != newStatus { status = newStatus }
        if currentPageLabel != pageLabel { currentPageLabel = pageLabel }
    }

    func setPageNumbering(_ numbering: PDFReaderPageNumbering) {
        if pageNumbering != numbering { pageNumbering = numbering }
    }

    func pageLabel(forPage pageNumber: Int) -> String? {
        guard let label = pageNumbering.label(forIndex: pageNumber - 1), label != String(pageNumber) else { return nil }
        return label
    }

    func pageNumber(forLabel label: String) -> Int? {
        pageNumbering.index(forLabel: label, pageCount: pageCount).map { $0 + 1 }
    }

    func setPhase(_ newPhase: PDFReaderPhase) {
        guard phase != newPhase else { return }
        phase = newPhase
        if newPhase != .locked { isPasswordPromptPresented = false }
    }

    func setTOC(_ entries: [TOCEntry]) {
        toc = entries
    }

    func setColorScheme(_ scheme: ReaderColorScheme) {
        if colorScheme != scheme { colorScheme = scheme }
    }

    func setMarkupState(_ active: Bool) {
        if isMarkupActive != active { isMarkupActive = active }
    }

    func presentPasswordPrompt(rejected: Bool) {
        passwordWasRejected = rejected
        isPasswordPromptPresented = true
    }
}
