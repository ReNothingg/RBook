import SwiftUI
import UIKit
import Observation

enum ShellLoadPhase: Equatable {
    case loading
    case downloading
    case failed(String)
    case missingBook
    case unsupported
    case ready
}

enum ShellSidebarTab: String, CaseIterable, Identifiable, Hashable {
    case contents
    case thumbnails
    case bookmarks
    case annotations

    var id: String { rawValue }

    var title: String {
        switch self {
        case .contents: String(localized: "Contents")
        case .thumbnails: String(localized: "Pages")
        case .bookmarks: String(localized: "Bookmarks")
        case .annotations: String(localized: "Highlights & Notes")
        }
    }

    var systemImage: String {
        switch self {
        case .contents: "list.bullet"
        case .thumbnails: "square.grid.2x2"
        case .bookmarks: "bookmark"
        case .annotations: "highlighter"
        }
    }
}

enum ShellSheet: Identifiable {
    case safari(URL)
    case dictionary(String)
    case noteEditor(UUID)

    var id: String {
        switch self {
        case .safari(let url): "safari-\(url.absoluteString)"
        case .dictionary(let term): "dictionary-\(term)"
        case .noteEditor(let id): "note-\(id.uuidString)"
        }
    }
}

struct ShellToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let systemImage: String
}

struct ShellAnnotationTarget: Identifiable, Equatable {
    let id: UUID
    let sourceRect: CGRect?
}

struct ShellHistoryEntry: Equatable {
    let locator: ReaderLocator
    let pageNumber: Int
}

@Observable
final class ReaderSession: ReaderHost {
    let bookID: UUID

    private(set) var phase: ShellLoadPhase = .loading
    private(set) var engine: (any ReaderEngine)?
    private(set) var engineView: AnyView?
    private(set) var engineGeneration = 0
    private(set) var status = ReaderStatus()
    private(set) var toc: [TOCEntry] = []
    private(set) var isMarkupActive = false
    private(set) var history: [ShellHistoryEntry] = []
    private(set) var brightnessLevel: Double = 0.5
    private(set) var isExportingAnnotatedCopy = false
    private(set) var transientBrightness: Double?

    var isChromeVisible = true
    var isSidebarVisible = false
    var sidebarTab: ShellSidebarTab = .contents
    var isSearchVisible = false
    var isSettingsPresented = false
    var isNotebookPresented = false
    var isTrashConfirmationPresented = false
    var isGoToPagePresented = false
    var sheet: ShellSheet?
    var annotationTarget: ShellAnnotationTarget?
    var translationText = ""
    var translationAnchor: CGRect?
    var isTranslationPresented = false
    var toast: ShellToast?
    var isTapHintVisible = false
    var brightnessHUDLevel: Double?
    var bookmarkFeedback = 0
    var isCompactLayout = false

    let search = ShellSearchModel()
    let speech = ShellSpeechController()

    @ObservationIgnored weak var windowScene: UIWindowScene?
    @ObservationIgnored private(set) var document: OpenedDocument?
    @ObservationIgnored private var fileAccess: ScopedFileAccess?
    @ObservationIgnored private var previewBook: Book?
    @ObservationIgnored private var previewEngineFactory: ((ReaderSession) -> any ReaderEngine)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var memoryObserver: NSObjectProtocol?
    @ObservationIgnored private var engineBuildTask: Task<Void, Never>?
    @ObservationIgnored private var engineBuildGeneration = 0
    @ObservationIgnored private var engineBuildLocator: ReaderLocator?
    @ObservationIgnored private var pdfReflowDocument: ReflowableDocument?
    @ObservationIgnored private var hasRestored = false
    @ObservationIgnored private var pendingRestore: ReaderLocator?
    @ObservationIgnored private var restoreGuard: (target: ReaderLocator, until: Date)?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatCount = 0
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var hudTask: Task<Void, Never>?
    @ObservationIgnored private var presentationTask: Task<Void, Never>?
    @ObservationIgnored private var lastAppearance: ReaderAppearance?
    @ObservationIgnored private var suppressAutoHideUntil = Date.distantPast
    @ObservationIgnored private var historyCheck: ShellHistoryEntry?
    @ObservationIgnored private var speechRestartDeadline: Date?
    @ObservationIgnored private(set) var isScrubbing = false
    @ObservationIgnored private var scrubOrigin: ShellHistoryEntry?
    @ObservationIgnored private var scrubPending: Double?
    @ObservationIgnored private var scrubLastPage: Int?
    @ObservationIgnored private var scrubGate: Task<Void, Never>?
    @ObservationIgnored private var activeSince: Date?
    @ObservationIgnored private var lastInteraction = Date()
    @ObservationIgnored private var isSceneActive = true
    @ObservationIgnored private var isSuspended = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var originalIdleTimerDisabled: Bool?
    @ObservationIgnored private var systemBrightness: CGFloat?
    @ObservationIgnored private var lockedRotation = false
    @ObservationIgnored private var originalSceneTitle: String?
    @ObservationIgnored private var lastLightScheme: ReaderColorScheme = .day
    @ObservationIgnored private var lastDarkScheme: ReaderColorScheme = .night
    @ObservationIgnored private var hasOfferedTapHint = false
    @ObservationIgnored private var isEngineClosed = false
    @ObservationIgnored private var chapterSpans: [Int: ClosedRange<Double>] = [:]
    @ObservationIgnored private var chapterStatusTitles: [Int: String] = [:]
    @ObservationIgnored private var isRequestingMarkupChange = false
    @ObservationIgnored private var markupStateReportedDuringRequest: Bool?
    @ObservationIgnored let thumbnailCache = NSCache<NSNumber, UIImage>()

    static let idleLimit: TimeInterval = 300
    static let idleTimerGrace: TimeInterval = 600

    init(bookID: UUID) {
        self.bookID = bookID
        thumbnailCache.countLimit = 300
        thumbnailCache.totalCostLimit = 32 * 1024 * 1024
        search.session = self
        speech.session = self
        memoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.thumbnailCache.removeAllObjects()
                self?.engine?.trimMemory()
            }
        }
    }

    isolated deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
        close()
    }

    var appearance: ReaderAppearance { AppSettings.shared.readerAppearance }
    var annotations: [Annotation] { book?.annotations ?? [] }
    var bookmarks: [Bookmark] { book?.bookmarks ?? [] }

    var book: Book? { LibraryStore.shared.book(id: bookID) ?? previewBook }

    var fileURL: URL? { fileAccess?.url }

    var isPreview: Bool { previewBook != nil }

    var renderer: RendererKind {
        engine?.renderer ?? document?.renderer ?? book?.format.renderer ?? .reflowable
    }

    var usesReflowSettings: Bool { renderer == .reflowable }

    var isPDFDocument: Bool {
        if case .pdf = document { return true }
        return document == nil && book?.format == .pdf
    }

    var usesFixedPages: Bool { renderer == .pdf || renderer == .imagePages || isPDFDocument }

    var colorScheme: ReaderColorScheme {
        switch renderer {
        case .reflowable: AppSettings.shared.reflow.colorScheme
        case .pdf, .imagePages: AppSettings.shared.fixed.colorScheme
        case .quickLook: .day
        }
    }

    var followsSystemAppearance: Bool { renderer == .quickLook }

    var chromeColorScheme: ColorScheme? {
        followsSystemAppearance ? nil : colorScheme.colorScheme
    }

    var readerBackground: Color {
        followsSystemAppearance ? Color(uiColor: .systemBackground) : colorScheme.background
    }

    var indicatorColor: Color {
        followsSystemAppearance ? Color.secondary : colorScheme.secondaryText
    }

    var paging: PagingMode {
        usesReflowSettings ? AppSettings.shared.reflow.paging : AppSettings.shared.fixed.paging
    }

    var supportsAppearanceSettings: Bool { renderer != .quickLook }

    var isRightToLeft: Bool {
        if usesReflowSettings {
            switch AppSettings.shared.reflow.textDirection {
            case .rightToLeft: return true
            case .leftToRight: return false
            case .auto: return documentIsRightToLeft
            }
        }
        if AppSettings.shared.fixed.textDirection == .rightToLeft { return true }
        if case .imagePages(let doc) = document { return doc.isRightToLeft }
        return false
    }

    private var documentIsRightToLeft: Bool {
        switch document {
        case .reflowable(let doc): doc.isRightToLeft
        case .imagePages(let doc): doc.isRightToLeft
        default: false
        }
    }

    var isKidsMode: Bool { AppSettings.shared.kidsModeBookID != nil }

    var isAnyPanelOpen: Bool {
        isSidebarVisible || isSearchVisible || isSettingsPresented || annotationTarget != nil
    }

    var backTargetPage: Int? { history.last?.pageNumber }

    func pageLabel(forPage pageNumber: Int) -> String? {
        engine?.pageLabel(forPage: pageNumber)
    }

    func displayPage(_ pageNumber: Int) -> String {
        pageLabel(forPage: pageNumber) ?? String(pageNumber)
    }

    func pageStatusText(forPage pageNumber: Int) -> String {
        let count = max(status.pageCount, 1)
        if let label = pageLabel(forPage: pageNumber) {
            return String(localized: "Page \(label) (\(pageNumber) of \(count))")
        }
        return String(localized: "Page \(pageNumber) of \(count)")
    }

    var supportsSpeech: Bool { engine?.supportsSpeech ?? false }
    var supportsSearch: Bool { engine?.supportsSearch ?? false }
    var supportsMarkup: Bool { engine?.supportsMarkup ?? false }
    var supportsThumbnails: Bool { engine?.supportsThumbnails ?? false }

    var canExportAnnotatedCopy: Bool {
        guard let engine else { return false }
        switch engine.renderer {
        case .pdf: return true
        case .imagePages: return engine.supportsMarkup
        case .reflowable, .quickLook: return false
        }
    }

    var currentTOCEntryID: Int? {
        guard let best = tocEntry(forIndex: status.locator.index) else { return nil }
        let siblings = toc.filter { $0.index == best.index }
        guard siblings.count > 1 else { return best.id }
        let chapter = status.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !chapter.isEmpty, let match = siblings.last(where: { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == chapter }) {
            return match.id
        }
        return best.index == status.locator.index ? siblings.first?.id : best.id
    }

    func tocEntry(forIndex index: Int) -> TOCEntry? {
        var best: TOCEntry?
        for entry in toc where entry.index <= index {
            if let current = best {
                if entry.index >= current.index { best = entry }
            } else {
                best = entry
            }
        }
        return best
    }

    func tocTitle(forIndex index: Int) -> String? {
        guard let title = tocEntry(forIndex: index)?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }

    func approximatePage(for progression: Double) -> Int? {
        guard status.isReady, status.pageCount > 1 else { return nil }
        let clamped = ShellMath.unit(progression)
        return min(status.pageCount, Int(clamped * Double(status.pageCount)) + 1)
    }

    func locationLabel(for locator: ReaderLocator) -> String {
        let percent = ShellMath.percent(locator.progression)
        if usesFixedPages {
            return String(localized: "Page \(displayPage(locator.index + 1)) · \(percent)%")
        }
        let title = tocTitle(forIndex: locator.index) ?? chapterStatusTitles[locator.index]
        switch (title, approximatePage(for: locator.progression)) {
        case let (title?, page?):
            return String(localized: "\(title) · Page \(page) · \(percent)%")
        case let (title?, nil):
            return String(localized: "\(title) · \(percent)%")
        case let (nil, page?):
            return String(localized: "Page \(page) · \(percent)%")
        case (nil, nil):
            return String(localized: "\(percent)%")
        }
    }

    var pagesLeftInChapter: Int? {
        guard let page = status.chapterPage, let count = status.chapterPageCount, count > 0 else { return nil }
        return max(count - page, 0)
    }

    func start() {
        guard loadTask == nil, phase != .ready, !isClosed else { return }
        loadGeneration += 1
        let generation = loadGeneration
        loadTask = Task { [weak self] in
            await self?.load()
            guard let self, self.loadGeneration == generation else { return }
            self.loadTask = nil
        }
        startHeartbeat()
    }

    func retry() {
        loadTask?.cancel()
        loadTask = nil
        phase = .loading
        start()
    }

    private func load() async {
        phase = .loading
        if previewBook != nil {
            document = .quickLook(URL(fileURLWithPath: NSTemporaryDirectory()))
            buildEngine(restoring: nil)
            return
        }
        guard let book = LibraryStore.shared.book(id: bookID) else {
            phase = .missingBook
            return
        }
        let access: ScopedFileAccess
        if let existing = fileAccess {
            access = existing
        } else {
            guard let created = LibraryStore.shared.fileAccess(for: book) else {
                phase = .failed(DocumentError.accessDenied.errorDescription ?? "")
                return
            }
            fileAccess = created
            access = created
        }
        let url = access.url
        do {
            switch ShellFileGate.availability(of: url) {
            case .available:
                break
            case .needsDownload:
                phase = .downloading
                try await ShellFileGate.download(url)
            case .missing:
                throw DocumentError.notFound
            }
            guard !Task.isCancelled else { return }
            let opened = try await DocumentLoader.openAsync(url: url, format: book.format)
            guard !Task.isCancelled, !isClosed else { return }
            document = opened
            LibraryStore.shared.markOpened(bookID)
            buildEngine(restoring: LibraryStore.shared.book(id: bookID)?.position)
        } catch {
            guard !Task.isCancelled else { return }
            phase = .failed(Self.message(for: error))
        }
    }

    static func message(for error: Error) -> String {
        if let documentError = error as? DocumentError, let description = documentError.errorDescription {
            return description
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoSuchFileError, NSFileNoSuchFileError:
                return DocumentError.notFound.errorDescription ?? nsError.localizedDescription
            case NSFileReadNoPermissionError:
                return DocumentError.accessDenied.errorDescription ?? nsError.localizedDescription
            default:
                break
            }
        }
        return error.localizedDescription
    }

    private func buildEngine(restoring locator: ReaderLocator?) {
        guard let document, let book else {
            phase = .missingBook
            return
        }
        engineBuildTask?.cancel()
        engineBuildTask = nil
        engineBuildGeneration += 1
        engineBuildLocator = locator
        let appearance = AppSettings.shared.readerAppearance
        if case .pdf(let url) = document, appearance.fixed.singleColumnMode {
            if let pdfReflowDocument {
                installEngine(document: .reflowable(pdfReflowDocument), book: book, appearance: appearance, restoring: locator)
            } else {
                phase = .loading
                let generation = engineBuildGeneration
                engineBuildTask = Task { [weak self] in
                    let reflow = try? await PDFReflowBuilder.makeDocumentAsync(from: url)
                    guard let self, !Task.isCancelled, !self.isClosed, self.engineBuildGeneration == generation else { return }
                    self.engineBuildTask = nil
                    self.pdfReflowDocument = reflow
                    self.installEngine(document: reflow.map(OpenedDocument.reflowable) ?? document, book: book, appearance: appearance, restoring: locator)
                }
            }
        } else {
            installEngine(document: document, book: book, appearance: appearance, restoring: locator)
        }
    }

    private func installEngine(document: OpenedDocument, book: Book, appearance: ReaderAppearance, restoring locator: ReaderLocator?) {
        if let old = engine {
            if !isEngineClosed {
                if isMarkupActive || old.isMarkupActive { old.setMarkupActive(false) }
                old.prepareForClose()
            }
            engine = nil
            engineView = nil
        }
        isEngineClosed = false
        lastAppearance = appearance
        hasRestored = false
        pendingRestore = locator
        restoreGuard = nil
        historyCheck = nil
        speechRestartDeadline = nil
        chapterSpans = [:]
        chapterStatusTitles = [:]
        thumbnailCache.removeAllObjects()
        let made: (any ReaderEngine)?
        if let previewEngineFactory {
            made = previewEngineFactory(self)
        } else {
            made = ReaderEngineRegistry.makeEngine(document: document, book: book, host: self, appearance: appearance)
        }
        guard let newEngine = made else {
            engine = nil
            engineView = nil
            resetMarkupState(false)
            phase = .unsupported
            return
        }
        engine = newEngine
        newEngine.setSceneActive(isSceneActive && !isSuspended)
        engineView = newEngine.makeView()
        engineGeneration += 1
        status = newEngine.status
        toc = newEngine.toc
        resetMarkupState(newEngine.isMarkupActive)
        phase = .ready
        if !hasOfferedTapHint {
            hasOfferedTapHint = true
            if !AppSettings.shared.hasSeenTapHint {
                isTapHintVisible = true
                isChromeVisible = false
            }
        }
        noteInteraction()
        if newEngine.status.isReady {
            completeRestoreIfNeeded()
        }
    }

    private func completeRestoreIfNeeded() {
        guard !hasRestored, let engine, engine.status.isReady else { return }
        hasRestored = true
        toc = engine.toc
        if let target = pendingRestore, !Self.isStart(target) {
            restoreGuard = (target, Date().addingTimeInterval(2))
            suppressAutoHide(2.5)
            engine.go(to: target, animated: false)
        }
        pendingRestore = nil
        status = engine.status
    }

    private static func isStart(_ locator: ReaderLocator) -> Bool {
        locator.index == 0 && locator.offset <= 0 && (locator.textOffset ?? 0) == 0 && locator.progression <= 0
    }

    private static func locator(_ a: ReaderLocator, matches b: ReaderLocator) -> Bool {
        guard a.index == b.index else { return false }
        if let x = a.textOffset, let y = b.textOffset, x == y { return true }
        return abs(a.progression - b.progression) < 0.01
    }

    func configurePreview(book: Book, engineFactory: @escaping (ReaderSession) -> any ReaderEngine) {
        previewBook = book
        previewEngineFactory = engineFactory
    }

    func readerStatusDidChange(_ newStatus: ReaderStatus) {
        let previous = status
        status = newStatus
        if let engine, engine.toc.count != toc.count {
            toc = engine.toc
        }
        guard newStatus.isReady else { return }
        recordChapterSpan(newStatus)
        if !hasRestored {
            completeRestoreIfNeeded()
            return
        }
        if let guardInfo = restoreGuard, Self.locator(newStatus.locator, matches: guardInfo.target) || Date() > guardInfo.until {
            restoreGuard = nil
        }
        let turned = previous.pageNumber != newStatus.pageNumber || previous.locator.index != newStatus.locator.index
        if isScrubbing, scrubGate != nil, engine?.isSettled ?? true {
            scrubGate?.cancel()
            scrubGate = nil
            pumpScrub()
        }
        if turned {
            resolveHistoryCheck(newStatus)
            if previous.isReady {
                pageDidTurn()
            }
            if let deadline = speechRestartDeadline {
                speechRestartDeadline = nil
                if Date() <= deadline, speech.mode == .book {
                    speech.startReading()
                }
            }
        }
        schedulePositionSave()
    }

    private func recordChapterSpan(_ value: ReaderStatus) {
        guard !usesFixedPages else { return }
        let index = value.locator.index
        guard value.progression.isFinite else { return }
        let progression = ShellMath.unit(value.progression)
        if let span = chapterSpans[index] {
            if !span.contains(progression) {
                chapterSpans[index] = min(span.lowerBound, progression)...max(span.upperBound, progression)
            }
        } else {
            chapterSpans[index] = progression...progression
        }
        if let title = value.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, chapterStatusTitles[index] == nil {
            chapterStatusTitles[index] = title
        }
    }

    private func chapterIndex(atProgression progression: Double) -> Int? {
        guard !chapterSpans.isEmpty else { return nil }
        if let hit = chapterSpans.first(where: { $0.value.contains(progression) }) {
            return hit.key
        }
        let before = chapterSpans.filter { $0.value.lowerBound <= progression }.max { $0.key < $1.key }
        guard let before else { return nil }
        if let next = chapterSpans[before.key + 1], progression < next.lowerBound {
            return before.key
        }
        return nil
    }

    private func pageDidTurn() {
        noteInteraction()
        guard !isScrubbing, isChromeVisible, Date() > suppressAutoHideUntil, !isAnyPanelOpen, !isMarkupActive else { return }
        withAnimation(.smooth(duration: 0.25)) {
            isChromeVisible = false
        }
    }

    private func schedulePositionSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.saveTask = nil
            self.savePositionNow()
        }
    }

    func savePositionNow() {
        saveTask?.cancel()
        saveTask = nil
        guard !isPreview, hasRestored, status.isReady, engine != nil else { return }
        if let guardInfo = restoreGuard, Date() <= guardInfo.until { return }
        LibraryStore.shared.savePosition(bookID, locator: status.locator, pageCount: status.pageCount)
    }

    func viewDidAppear() {
        if isClosed {
            reopen()
            return
        }
        isSuspended = false
        engine?.setSceneActive(isSceneActive)
        applyReaderBrightness()
        noteInteraction()
        if heartbeatTask == nil { startHeartbeat() }
    }

    func viewDidDisappear() {
        if isNotebookPresented {
            suspend()
        } else {
            close()
        }
    }

    private func suspend() {
        savePositionNow()
        flushReadingTime()
        isSuspended = true
        engine?.setSceneActive(false)
        activeSince = nil
        restoreSystemBrightness()
        releaseIdleTimer()
    }

    private func reopen() {
        isClosed = false
        isSuspended = false
        startHeartbeat()
        if document != nil, phase == .ready {
            buildEngine(restoring: status.locator)
        } else {
            phase = .loading
            start()
        }
        applyReaderBrightness()
        applySceneTitle()
    }

    func close() {
        guard !isClosed else { return }
        commitBrightness()
        savePositionNow()
        flushReadingTime()
        isClosed = true
        heartbeatTask?.cancel()
        heartbeatTask = nil
        toastTask?.cancel()
        hudTask?.cancel()
        presentationTask?.cancel()
        loadTask?.cancel()
        loadTask = nil
        loadGeneration += 1
        engineBuildTask?.cancel()
        engineBuildTask = nil
        engineBuildGeneration += 1
        speech.stop()
        search.reset()
        if isMarkupActive {
            engine?.setMarkupActive(false)
            resetMarkupState(false)
        }
        if !isEngineClosed {
            engine?.prepareForClose()
            isEngineClosed = true
        }
        savePositionNow()
        if !isPreview { LibraryStore.shared.saveNow() }
        restoreSystemBrightness()
        releaseIdleTimer()
        if lockedRotation {
            OrientationLock.shared.unlock(windowScene)
            lockedRotation = false
        }
        if let scene = windowScene, let originalSceneTitle {
            scene.title = originalSceneTitle.isEmpty ? nil : originalSceneTitle
            self.originalSceneTitle = nil
        }
    }

    func scenePhaseChanged(_ newPhase: ScenePhase) {
        switch newPhase {
        case .active:
            isSceneActive = true
            if !isClosed, !isSuspended { engine?.setSceneActive(true) }
            applyReaderBrightness()
            noteInteraction()
        case .inactive, .background:
            commitBrightness()
            isSceneActive = false
            flushReadingTime()
            activeSince = nil
            savePositionNow()
            engine?.setSceneActive(false)
            if !isPreview { LibraryStore.shared.saveNow() }
            restoreSystemBrightness()
            if newPhase == .background { releaseIdleTimer() }
        @unknown default:
            break
        }
    }

    func sceneDidChange(_ scene: UIWindowScene?) {
        guard let scene, scene !== windowScene else { return }
        windowScene = scene
        brightnessLevel = AppSettings.shared.readerBrightness ?? Double(scene.screen.brightness)
        applySceneTitle()
        applyReaderBrightness()
    }

    private func applySceneTitle() {
        guard let scene = windowScene, let title = book?.title, !isClosed else { return }
        if originalSceneTitle == nil { originalSceneTitle = scene.title ?? "" }
        scene.title = title
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                self.heartbeat()
            }
        }
    }

    private func heartbeat() {
        heartbeatCount += 1
        let now = Date()
        if heartbeatCount % 2 == 0 || now.timeIntervalSince(lastInteraction) > Self.idleLimit {
            flushReadingTime(now: now)
        }
        if !AppSettings.shared.keepScreenOn || (now.timeIntervalSince(lastInteraction) > Self.idleTimerGrace && !speech.isPlaying) {
            releaseIdleTimer()
        }
    }

    func noteInteraction() {
        let now = Date()
        if activeSince != nil, now.timeIntervalSince(lastInteraction) > Self.idleLimit {
            flushReadingTime(now: now)
        }
        lastInteraction = now
        if activeSince == nil, isSceneActive, !isSuspended, !isClosed, phase == .ready {
            activeSince = now
        }
        refreshIdleTimer()
    }

    private func flushReadingTime(now: Date = Date()) {
        guard let start = activeSince else { return }
        let end = min(now, lastInteraction.addingTimeInterval(Self.idleLimit))
        let seconds = end.timeIntervalSince(start)
        if seconds >= 1, !isPreview {
            LibraryStore.shared.addReadingTime(seconds, to: bookID)
        }
        let stillActive = isSceneActive && !isSuspended && !isClosed && now.timeIntervalSince(lastInteraction) < Self.idleLimit
        activeSince = stillActive ? now : nil
    }

    private func refreshIdleTimer() {
        guard AppSettings.shared.keepScreenOn, isSceneActive, !isClosed, !isSuspended else { return }
        if originalIdleTimerDisabled == nil {
            originalIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        }
        if !UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    private func releaseIdleTimer() {
        guard let original = originalIdleTimerDisabled else { return }
        UIApplication.shared.isIdleTimerDisabled = original
        originalIdleTimerDisabled = nil
    }

    var usesSystemBrightness: Bool {
        transientBrightness == nil && AppSettings.shared.readerBrightness == nil
    }

    func applyReaderBrightness() {
        guard let screen = windowScene?.screen, !isClosed, isSceneActive else { return }
        if let level = transientBrightness ?? AppSettings.shared.readerBrightness {
            if systemBrightness == nil { systemBrightness = screen.brightness }
            screen.brightness = CGFloat(level)
            brightnessLevel = level
        } else {
            restoreSystemBrightness()
            brightnessLevel = Double(screen.brightness)
        }
    }

    func setBrightness(_ value: Double, persist: Bool = true) {
        let level = value.isFinite ? min(max(value, 0.02), 1) : brightnessLevel
        brightnessLevel = level
        if persist {
            transientBrightness = nil
            if AppSettings.shared.readerBrightness != level {
                AppSettings.shared.readerBrightness = level
            }
        } else {
            transientBrightness = level
        }
        applyReaderBrightness()
    }

    func commitBrightness() {
        guard let level = transientBrightness else { return }
        setBrightness(level)
    }

    func useSystemBrightness() {
        transientBrightness = nil
        AppSettings.shared.readerBrightness = nil
        restoreSystemBrightness()
        if let screen = windowScene?.screen {
            brightnessLevel = Double(screen.brightness)
        }
    }

    private func restoreSystemBrightness() {
        guard let original = systemBrightness else { return }
        windowScene?.screen.brightness = original
        systemBrightness = nil
    }

    func adjustBrightnessFromGesture(_ value: Double) {
        hudTask?.cancel()
        setBrightness(value, persist: false)
        brightnessHUDLevel = brightnessLevel
        noteInteraction()
    }

    func endBrightnessGesture() {
        commitBrightness()
        hudTask?.cancel()
        hudTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.brightnessHUDLevel = nil
            }
        }
    }

    var isRotationLocked: Bool { OrientationLock.shared.lockedMask != nil }

    func toggleRotationLock() {
        if isRotationLocked {
            OrientationLock.shared.unlock(windowScene)
            lockedRotation = false
            showToast(String(localized: "Rotation Unlocked"), systemImage: "lock.rotation.open")
        } else {
            OrientationLock.shared.lock(to: windowScene)
            lockedRotation = true
            showToast(String(localized: "Rotation Locked"), systemImage: "lock.rotation")
        }
    }

    func toggleChrome() {
        setChromeVisible(!isChromeVisible)
    }

    func setChromeVisible(_ visible: Bool) {
        guard visible != isChromeVisible else { return }
        if visible { suppressAutoHide(0.6) }
        withAnimation(.smooth(duration: 0.25)) {
            isChromeVisible = visible
        }
    }

    func suppressAutoHide(_ seconds: Double = 1.2) {
        suppressAutoHideUntil = Date().addingTimeInterval(seconds)
    }

    func toggleSidebar() {
        noteInteraction()
        withAnimation(.smooth(duration: 0.28)) {
            isSidebarVisible.toggle()
        }
    }

    func showSidebar(_ tab: ShellSidebarTab) {
        sidebarTab = tab
        withAnimation(.smooth(duration: 0.28)) {
            isSidebarVisible = true
        }
    }

    func showSearch() {
        guard supportsSearch else { return }
        if isMarkupActive { setMarkupActive(false) }
        noteInteraction()
        withAnimation(.smooth(duration: 0.28)) {
            isSearchVisible = true
        }
    }

    func toggleSearch() {
        if isSearchVisible {
            withAnimation(.smooth(duration: 0.28)) { isSearchVisible = false }
        } else {
            showSearch()
        }
    }

    func showSettings() {
        guard supportsAppearanceSettings, phase == .ready else { return }
        let wasMarkupActive = isMarkupActive
        if wasMarkupActive { setMarkupActive(false) }
        if isChromeVisible, !wasMarkupActive {
            isSettingsPresented = true
            return
        }
        setChromeVisible(true)
        presentAfterTransition { $0.isSettingsPresented = true }
    }

    func closePanels() {
        withAnimation(.smooth(duration: 0.28)) {
            isSidebarVisible = false
            isSearchVisible = false
        }
    }

    func handleEscape() -> Bool {
        if isTapHintVisible {
            dismissTapHint()
            return true
        }
        if annotationTarget != nil {
            annotationTarget = nil
            return true
        }
        if isSettingsPresented {
            isSettingsPresented = false
            return true
        }
        if isSearchVisible || isSidebarVisible {
            closePanels()
            return true
        }
        if isMarkupActive {
            setMarkupActive(false)
            return true
        }
        if isChromeVisible {
            setChromeVisible(false)
            return true
        }
        return false
    }

    func dismissTapHint() {
        withAnimation(.easeOut(duration: 0.25)) {
            isTapHintVisible = false
        }
        AppSettings.shared.hasSeenTapHint = true
    }

    func presentAfterTransition(delay: Duration = .milliseconds(380), _ action: @escaping (ReaderSession) -> Void) {
        presentationTask?.cancel()
        presentationTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            action(self)
        }
    }

    func showToast(_ message: String, systemImage: String) {
        toastTask?.cancel()
        withAnimation(.snappy(duration: 0.25)) {
            toast = ShellToast(message: message, systemImage: systemImage)
        }
        UIAccessibility.post(notification: .announcement, argument: message)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.toast = nil
            }
        }
    }

    func readerDidTap(at location: CGPoint, in size: CGSize) {
        noteInteraction()
        guard size.width > 0, size.height > 0, phase == .ready else { return }
        if isTapHintVisible {
            dismissTapHint()
            return
        }
        if annotationTarget != nil {
            annotationTarget = nil
            return
        }
        if isSettingsPresented {
            isSettingsPresented = false
            return
        }
        if !isCompactLayout, isSidebarVisible || isSearchVisible {
            closePanels()
            return
        }
        let settings = AppSettings.shared
        if isMarkupActive {
            guard settings.pencil.pencilOnlyDrawing else { return }
            turnPage(for: tapZoneAction(at: location, in: size))
            return
        }
        let corner = min(max(size.width, size.height) * 0.08, 88)
        if location.y < corner {
            if location.x < corner, settings.dayNightTap, supportsAppearanceSettings {
                toggleDayNight()
                return
            }
            if location.x > size.width - corner, settings.bookmarkTap {
                toggleBookmark()
                return
            }
        }
        let action = tapZoneAction(at: location, in: size)
        switch action {
        case .toggleMenu:
            toggleChrome()
        case .none:
            break
        case .previousPage, .nextPage:
            turnPage(for: action)
        }
    }

    private func tapZoneAction(at location: CGPoint, in size: CGSize) -> TapZoneAction {
        let scheme = AppSettings.shared.tapScheme(for: paging)
        let action = AppSettings.tapAction(scheme: scheme, x: Double(location.x / size.width), y: Double(location.y / size.height))
        guard isRightToLeft, scheme == .scheme1 || scheme == .scheme3 else { return action }
        switch action {
        case .nextPage: return .previousPage
        case .previousPage: return .nextPage
        case .toggleMenu, .none: return action
        }
    }

    private func turnPage(for action: TapZoneAction) {
        switch action {
        case .nextPage: nextPage()
        case .previousPage: previousPage()
        case .toggleMenu, .none: break
        }
    }

    func nextPage() {
        noteInteraction()
        engine?.nextPage(animated: AppSettings.shared.pageAnimation)
    }

    func previousPage() {
        noteInteraction()
        engine?.previousPage(animated: AppSettings.shared.pageAnimation)
    }

    func jumpWithHistory(_ action: (any ReaderEngine) -> Void) {
        guard let engine else { return }
        if status.isReady {
            let entry = ShellHistoryEntry(locator: status.locator, pageNumber: status.pageNumber)
            if history.last != entry {
                history.append(entry)
                if history.count > 50 { history.removeFirst(history.count - 50) }
            }
            historyCheck = entry
        }
        suppressAutoHide()
        noteInteraction()
        speechRestartDeadline = speech.mode == .book ? Date().addingTimeInterval(4) : nil
        action(engine)
    }

    private func resolveHistoryCheck(_ newStatus: ReaderStatus) {
        guard let check = historyCheck else { return }
        historyCheck = nil
        if newStatus.locator.index == check.locator.index, abs(newStatus.pageNumber - check.pageNumber) <= 1, history.last == check {
            history.removeLast()
        }
    }

    func goBack() {
        guard let entry = history.popLast(), let engine else { return }
        historyCheck = nil
        suppressAutoHide()
        noteInteraction()
        speechRestartDeadline = speech.mode == .book ? Date().addingTimeInterval(4) : nil
        engine.go(to: entry.locator, animated: false)
    }

    func go(to entry: TOCEntry) {
        jumpWithHistory { $0.go(to: entry) }
    }

    func go(toPage page: Int) {
        let clamped = min(max(page, 1), max(status.pageCount, 1))
        jumpWithHistory { $0.go(toPage: clamped) }
    }

    func go(toPageInput text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let page = engine?.pageNumber(forLabel: trimmed) {
            go(toPage: page)
        } else if let page = Int(trimmed) {
            go(toPage: page)
        }
    }

    func go(to locator: ReaderLocator) {
        jumpWithHistory { $0.go(to: locator, animated: false) }
    }

    func beginScrub() {
        guard !isScrubbing else { return }
        isScrubbing = true
        scrubOrigin = status.isReady ? ShellHistoryEntry(locator: status.locator, pageNumber: status.pageNumber) : nil
        scrubLastPage = status.isReady ? status.pageNumber : nil
        scrubPending = nil
        historyCheck = nil
        suppressAutoHide(3)
        noteInteraction()
    }

    func scrub(to progression: Double) {
        guard isScrubbing else { return }
        scrubPending = ShellMath.unit(progression)
        noteInteraction()
        pumpScrub()
    }

    private func pumpScrub() {
        guard isScrubbing, scrubGate == nil, let value = scrubPending, let engine else { return }
        scrubPending = nil
        let page = scrubPreview(value).page
        guard page != scrubLastPage else { return }
        scrubLastPage = page
        engine.go(toProgression: value)
        let deadline = Date().addingTimeInterval(1.5)
        scrubGate = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self else { return }
                if self.engine?.isSettled ?? true || Date() > deadline { break }
            }
            guard let self else { return }
            self.scrubGate = nil
            self.pumpScrub()
        }
    }

    func commitScrub(_ progression: Double) {
        guard isScrubbing else {
            jumpWithHistory { $0.go(toProgression: ShellMath.unit(progression)) }
            return
        }
        let value = ShellMath.unit(progression)
        scrubGate?.cancel()
        scrubGate = nil
        scrubPending = nil
        isScrubbing = false
        let origin = scrubOrigin
        scrubOrigin = nil
        let finalPage = scrubPreview(value).page
        if finalPage != scrubLastPage {
            engine?.go(toProgression: value)
        }
        scrubLastPage = nil
        if let origin, abs(finalPage - origin.pageNumber) > 1, history.last != origin {
            history.append(origin)
            if history.count > 50 { history.removeFirst(history.count - 50) }
        }
        suppressAutoHide()
        noteInteraction()
        speechRestartDeadline = speech.mode == .book ? Date().addingTimeInterval(4) : nil
    }

    func reveal(_ annotation: Annotation) {
        jumpWithHistory { $0.reveal(annotation) }
    }

    func scrubPreview(_ progression: Double) -> (page: Int, title: String?) {
        let count = max(status.pageCount, 1)
        let clamped = ShellMath.unit(progression)
        let page = min(count, max(1, Int(clamped * Double(count)) + 1))
        if usesFixedPages {
            return (page, tocTitle(forIndex: page - 1))
        }
        guard let chapter = chapterIndex(atProgression: clamped) else { return (page, nil) }
        return (page, tocTitle(forIndex: chapter) ?? chapterStatusTitles[chapter])
    }

    func isOnCurrentPage(_ locator: ReaderLocator) -> Bool {
        guard status.isReady, locator.index == status.locator.index else { return false }
        if usesFixedPages { return true }
        let span = 1.0 / Double(max(status.pageCount, 1))
        let start = status.progression
        return locator.progression >= start - span * 0.05 && locator.progression < start + span * 0.98
    }

    var currentPageBookmarks: [Bookmark] {
        bookmarks.filter { isOnCurrentPage($0.locator) }
    }

    var isCurrentPageBookmarked: Bool { !currentPageBookmarks.isEmpty }

    func toggleBookmark() {
        guard status.isReady else { return }
        noteInteraction()
        let existing = currentPageBookmarks
        if existing.isEmpty {
            let chapter = status.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = chapter.isEmpty ? String(localized: "Page \(displayPage(status.pageNumber))") : chapter
            LibraryStore.shared.addBookmark(Bookmark(locator: status.locator, title: title), to: bookID)
            showToast(String(localized: "Bookmark Added"), systemImage: "bookmark.fill")
        } else {
            for bookmark in existing {
                LibraryStore.shared.removeBookmark(bookmark.id, from: bookID)
            }
            showToast(String(localized: "Bookmark Removed"), systemImage: "bookmark.slash")
        }
        bookmarkFeedback += 1
    }

    func removeBookmark(_ id: UUID) {
        LibraryStore.shared.removeBookmark(id, from: bookID)
    }

    func renameBookmark(_ id: UUID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        LibraryStore.shared.renameBookmark(id, in: bookID, title: trimmed)
    }

    func appearanceDidChange(_ newAppearance: ReaderAppearance) {
        if engineBuildTask != nil, !isClosed {
            buildEngine(restoring: engineBuildLocator)
            return
        }
        guard phase == .ready || phase == .unsupported, !isClosed else { return }
        let old = lastAppearance
        lastAppearance = newAppearance
        if case .pdf = document, let old, old.fixed.singleColumnMode != newAppearance.fixed.singleColumnMode {
            rebuildEngineKeepingPosition()
            return
        }
        guard phase == .ready, let engine else { return }
        engine.apply(newAppearance)
    }

    private func rebuildEngineKeepingPosition() {
        let current = status.locator
        savePositionNow()
        speech.stop()
        search.reset()
        resetMarkupState(false)
        annotationTarget = nil
        history = []
        buildEngine(restoring: ReaderLocator(index: current.index, progression: current.progression))
    }

    func setColorScheme(_ scheme: ReaderColorScheme) {
        switch renderer {
        case .reflowable: AppSettings.shared.reflow.colorScheme = scheme
        case .pdf, .imagePages: AppSettings.shared.fixed.colorScheme = scheme
        case .quickLook: break
        }
    }

    func toggleDayNight() {
        guard supportsAppearanceSettings else { return }
        let current = colorScheme
        let next: ReaderColorScheme
        if current.isDark {
            lastDarkScheme = current
            next = lastLightScheme
        } else {
            lastLightScheme = current
            next = lastDarkScheme
        }
        setColorScheme(next)
        showToast(next.isDark ? String(localized: "Night Mode") : String(localized: "Day Mode"), systemImage: next.isDark ? "moon.fill" : "sun.max.fill")
    }

    func adjustFontSize(_ delta: Double) {
        guard usesReflowSettings else { return }
        let settings = AppSettings.shared
        let value = min(max(settings.reflow.fontSize + delta, 10), 48)
        if value != settings.reflow.fontSize {
            settings.reflow.fontSize = value
        }
        showToast(String(localized: "Font Size \(Int(value)) pt"), systemImage: "textformat.size")
    }

    func setMarkupActive(_ active: Bool) {
        guard let engine, engine.supportsMarkup else { return }
        noteInteraction()
        isRequestingMarkupChange = true
        markupStateReportedDuringRequest = nil
        engine.setMarkupActive(active)
        isRequestingMarkupChange = false
        let reported = markupStateReportedDuringRequest
        markupStateReportedDuringRequest = nil
        applyMarkupState(reported ?? active)
    }

    func toggleMarkup() {
        setMarkupActive(!isMarkupActive)
    }

    func readerMarkupStateDidChange(isActive: Bool) {
        if isRequestingMarkupChange {
            markupStateReportedDuringRequest = isActive
        }
        applyMarkupState(isActive)
    }

    private func applyMarkupState(_ active: Bool) {
        guard active != isMarkupActive else { return }
        if active {
            annotationTarget = nil
            isSettingsPresented = false
            isTranslationPresented = false
            if isSidebarVisible || isSearchVisible {
                closePanels()
            }
        }
        withAnimation(.smooth(duration: 0.25)) {
            isMarkupActive = active
        }
        noteInteraction()
    }

    private func resetMarkupState(_ active: Bool) {
        isRequestingMarkupChange = false
        markupStateReportedDuringRequest = nil
        isMarkupActive = active
    }

    var acceptsReadingPencilGestures: Bool {
        supportsMarkup && !isMarkupActive && phase == .ready && engine != nil && !isClosed && !isSuspended && !isNotebookPresented
            && sheet == nil && !isTapHintVisible && !isGoToPagePresented && !isTrashConfirmationPresented
    }

    func handleReadingPencilGesture(_ preferredAction: UIPencilPreferredAction) {
        guard acceptsReadingPencilGestures else { return }
        switch preferredAction {
        case .showColorPalette, .showInkAttributes, .showContextualPalette:
            setMarkupActive(true)
        default:
            break
        }
    }

    func toggleSpeech() {
        if speech.isActive {
            speech.stop()
        } else {
            speech.startReading()
        }
    }

    func enterKidsMode() {
        AppSettings.shared.kidsModeBookID = bookID
        LibraryStore.shared.setKidsAllowed(true, for: [bookID])
        showToast(String(localized: "Kids Mode On"), systemImage: "figure.child")
    }

    func exitKidsMode() async -> Bool {
        if AppSettings.shared.parentalControlEnabled {
            let ok = await ShellAuthenticator.authenticate(reason: String(localized: "Authenticate to exit Kids Mode."))
            guard ok else { return false }
        }
        AppSettings.shared.kidsModeBookID = nil
        return true
    }

    func exitKidsModeInteractively() {
        Task { [weak self] in
            guard let self else { return }
            if await self.exitKidsMode() {
                self.showToast(String(localized: "Kids Mode Off"), systemImage: "figure.child")
            }
        }
    }

    func requestClose(_ dismiss: @escaping () -> Void) {
        if isKidsMode {
            Task { [weak self] in
                guard let self else { return }
                guard await self.exitKidsMode() else { return }
                self.close()
                dismiss()
            }
        } else {
            close()
            dismiss()
        }
    }

    func moveToTrash(_ dismiss: @escaping () -> Void) {
        close()
        if !isPreview {
            LibraryStore.shared.moveToTrash([bookID])
        }
        dismiss()
    }

    func thumbnail(forPage index: Int) async -> UIImage? {
        let key = NSNumber(value: index)
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let engine else { return nil }
        let generation = engineGeneration
        let image = await engine.thumbnail(forPage: index, maxSize: CGSize(width: 220, height: 300))
        if let image, generation == engineGeneration {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            thumbnailCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    func exportAnnotatedCopy() {
        guard let engine, !isExportingAnnotatedCopy else { return }
        isExportingAnnotatedCopy = true
        showToast(String(localized: "Preparing Annotated Copy…"), systemImage: "doc.badge.gearshape")
        Task { [weak self] in
            let url = await engine.exportAnnotatedCopy()
            guard let self else { return }
            self.isExportingAnnotatedCopy = false
            if let url {
                ShellSharePresenter.present(items: [url], scene: self.windowScene, sourceRect: nil)
            } else {
                self.showToast(String(localized: "Couldn't Export an Annotated Copy"), systemImage: "exclamationmark.triangle")
            }
        }
    }

    var notesExport: ShellNotesExport {
        ShellNotesExport(bookID: bookID, fileName: ShellExportFiles.notesFileName(for: book?.title ?? ""), toc: toc, usesPages: usesFixedPages)
    }

    func commandActions(close: @escaping () -> Void) -> ReaderCommandActions {
        ReaderCommandActions(
            nextPage: { [weak self] in self?.nextPage() },
            previousPage: { [weak self] in self?.previousPage() },
            toggleContents: { [weak self] in self?.toggleSidebar() },
            search: { [weak self] in self?.toggleSearch() },
            toggleBookmark: { [weak self] in self?.toggleBookmark() },
            increaseFont: { [weak self] in self?.adjustFontSize(1) },
            decreaseFont: { [weak self] in self?.adjustFontSize(-1) },
            toggleSpeech: { [weak self] in self?.toggleSpeech() },
            toggleMarkup: { [weak self] in self?.toggleMarkup() },
            toggleChrome: { [weak self] in self?.toggleChrome() },
            toggleDayNight: { [weak self] in self?.toggleDayNight() },
            showSettings: { [weak self] in self?.showSettings() },
            close: close
        )
    }
}

nonisolated enum ShellFileGate {
    enum Availability: Sendable {
        case available
        case needsDownload
        case missing
    }

    static func availability(of url: URL) -> Availability {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
            if let values = try? url.resourceValues(forKeys: keys), values.isUbiquitousItem == true,
               let downloading = values.ubiquitousItemDownloadingStatus, downloading != .current {
                return .needsDownload
            }
            return .available
        }
        if fm.isUbiquitousItem(at: url) { return .needsDownload }
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        if fm.fileExists(atPath: placeholder.path) { return .needsDownload }
        return .missing
    }

    @concurrent static func download(_ url: URL) async throws {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        var coordinationError: NSError?
        var found = false
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            found = FileManager.default.fileExists(atPath: readURL.path)
        }
        if let coordinationError { throw coordinationError }
        if !found { throw DocumentError.notFound }
    }
}
