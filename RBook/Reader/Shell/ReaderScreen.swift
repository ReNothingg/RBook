import SwiftUI
import Translation

struct ReaderScreen: View {
    @State private var session: ReaderSession
    @Environment(\.closeReader) private var closeReader
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isKidsMode) private var environmentKidsMode
    @Environment(AppRouter.self) private var router: AppRouter?
    @FocusState private var hasKeyboardFocus: Bool
    @State private var goToPageText = ""

    init(bookID: UUID) {
        _session = State(initialValue: ReaderSession(bookID: bookID))
    }

    init(session: ReaderSession) {
        _session = State(initialValue: session)
    }

    private var isCompact: Bool { horizontalSizeClass == .compact }
    private var isKidsMode: Bool { session.isKidsMode || environmentKidsMode }
    private var hidesSystemChrome: Bool {
        AppSettings.shared.fullscreenMode && !session.isChromeVisible && session.phase == .ready
    }

    private var routerPresentsSheet: Bool {
        guard let router else { return false }
        return router.aboutBookID != nil || router.reviewBookID != nil || router.collectionPickerBookIDs != nil
    }

    private var wantsKeyboardFocus: Bool {
        session.phase == .ready
            && !session.isMarkupActive
            && !routerPresentsSheet
            && session.sheet == nil
            && !session.isNotebookPresented
            && !session.isSearchVisible
            && !session.isSettingsPresented
            && !session.isGoToPagePresented
            && !session.isTrashConfirmationPresented
            && !session.isTranslationPresented
            && session.annotationTarget == nil
    }

    var body: some View {
        ZStack {
            session.readerBackground
                .ignoresSafeArea()
            content
        }
        .background {
            ShellWindowSceneReader { scene in
                session.sceneDidChange(scene)
            }
            .frame(width: 0, height: 0)
        }
        .background {
            ShellReadingPencilGestures(isEnabled: session.acceptsReadingPencilGestures && !routerPresentsSheet) { action in
                guard !routerPresentsSheet else { return }
                session.handleReadingPencilGesture(action)
            }
            .ignoresSafeArea()
        }
        .task { session.start() }
        .onAppear {
            session.viewDidAppear()
            if wantsKeyboardFocus { hasKeyboardFocus = true }
        }
        .onDisappear { session.viewDidDisappear() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("reader.screen")
        .onChange(of: scenePhase, initial: true) { _, phase in session.scenePhaseChanged(phase) }
        .onChange(of: AppSettings.shared.readerAppearance) { _, appearance in session.appearanceDidChange(appearance) }
        .onChange(of: isCompact, initial: true) { _, compact in session.isCompactLayout = compact }
        .onChange(of: wantsKeyboardFocus, initial: true) { _, wants in
            if wants { hasKeyboardFocus = true }
        }
        .statusBarHidden(hidesSystemChrome)
        .persistentSystemOverlays(hidesSystemChrome ? .hidden : .automatic)
        .focusable(session.phase == .ready)
        .focused($hasKeyboardFocus)
        .focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { press in
            handleKey(press)
        }
        .focusedSceneValue(\.readerActions, session.phase == .ready ? session.commandActions(close: requestClose) : nil)
        .sheet(item: $session.sheet) { sheet in
            sheetContent(sheet)
        }
        .sheet(isPresented: compactSidebarBinding) {
            ShellSidebarPanel(session: session, isSheet: true, isKidsMode: isKidsMode)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(session.chromeColorScheme)
        }
        .sheet(isPresented: compactSearchBinding) {
            ShellSearchPanel(search: session.search, isSheet: true) {
                session.closePanels()
            }
            .padding(16)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .preferredColorScheme(session.chromeColorScheme)
        }
        .fullScreenCover(isPresented: $session.isNotebookPresented) {
            ShellNotebookView(bookID: session.bookID, bookTitle: session.book?.title ?? "")
        }
        .alert("Go to Page", isPresented: $session.isGoToPagePresented) {
            TextField("Page Number", text: $goToPageText)
                .keyboardType(.numberPad)
            Button("Go") {
                session.go(toPageInput: goToPageText)
                goToPageText = ""
            }
            Button("Cancel", role: .cancel) {
                goToPageText = ""
            }
        } message: {
            Text("Enter a page number from 1 to \(max(session.status.pageCount, 1)).")
        }
        .confirmationDialog("Move to Trash?", isPresented: $session.isTrashConfirmationPresented, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                session.moveToTrash { closeReader() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("“\(session.book?.title ?? "")” will be moved to the Trash. You can restore it from the library.")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: session.bookmarkFeedback)
    }

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .loading, .downloading:
            ShellLoadingView(book: session.book, isDownloading: session.phase == .downloading, onClose: requestClose)
                .shellColorScheme(session.chromeColorScheme)
        case .failed(let message):
            ShellMessageView(
                title: String(localized: "Can't Open This Book"),
                message: message,
                systemImage: "exclamationmark.triangle",
                canRetry: true,
                shareURL: nil,
                onRetry: { session.retry() },
                onClose: requestClose
            )
            .shellColorScheme(session.chromeColorScheme)
        case .missingBook:
            ShellMessageView(
                title: String(localized: "Book Not Found"),
                message: String(localized: "This book is no longer in your library. It may have been deleted or removed during a rescan."),
                systemImage: "books.vertical",
                canRetry: false,
                shareURL: nil,
                onRetry: {},
                onClose: requestClose
            )
            .shellColorScheme(session.chromeColorScheme)
        case .unsupported:
            ShellMessageView(
                title: String(localized: "Can't Display This Document"),
                message: String(localized: "RBook doesn't have a viewer for this kind of document yet. You can open it in another app instead."),
                systemImage: "doc.questionmark",
                canRetry: false,
                shareURL: isKidsMode ? nil : session.fileURL,
                recoveryTitle: session.isPDFDocument && AppSettings.shared.fixed.singleColumnMode ? String(localized: "Show Original Pages") : nil,
                onRecovery: { AppSettings.shared.fixed.singleColumnMode = false },
                onRetry: {},
                onClose: requestClose
            )
            .shellColorScheme(session.chromeColorScheme)
        case .ready:
            readerLayer
        }
    }

    private var readerLayer: some View {
        ZStack {
            if let view = session.engineView {
                ShellEngineContainer(generation: session.engineGeneration, content: view)
                    .equatable()
                    .id(session.engineGeneration)
                    .ignoresSafeArea()
                    .accessibilityElement(children: .contain)
                    .accessibilityAction(named: Text("Next Page")) { session.nextPage() }
                    .accessibilityAction(named: Text("Previous Page")) { session.previousPage() }
                    .accessibilityAction(named: Text("Show Menu")) { session.setChromeVisible(true) }
                    .accessibilityScrollAction { edge in
                        switch edge {
                        case .leading, .top: session.previousPage()
                        case .trailing, .bottom: session.nextPage()
                        }
                    }
            }
            ShellPopoverAnchors(session: session, isKidsMode: isKidsMode)
                .ignoresSafeArea()
            if AppSettings.shared.brightnessGesture, !session.isMarkupActive {
                ShellBrightnessEdge(session: session)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
            }
            ShellChromeLayer(session: session, isCompact: isCompact, isKidsMode: isKidsMode, router: router, onClose: requestClose)
                .shellColorScheme(session.chromeColorScheme)
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ShellSheet) -> some View {
        switch sheet {
        case .safari(let url):
            ShellSafariView(url: url)
                .ignoresSafeArea()
                .presentationSizing(.page)
        case .dictionary(let term):
            ShellDictionaryView(term: term)
                .ignoresSafeArea()
                .presentationSizing(.form)
        case .noteEditor(let id):
            ShellNoteEditor(session: session, annotationID: id)
                .presentationDetents([.medium, .large])
                .preferredColorScheme(session.chromeColorScheme)
        }
    }

    private var compactSidebarBinding: Binding<Bool> {
        Binding(
            get: { isCompact && session.isSidebarVisible },
            set: { if !$0 { session.isSidebarVisible = false } }
        )
    }

    private var compactSearchBinding: Binding<Bool> {
        Binding(
            get: { isCompact && session.isSearchVisible },
            set: { if !$0 { session.isSearchVisible = false } }
        )
    }

    private func requestClose() {
        session.requestClose { closeReader() }
    }

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        guard session.phase == .ready else { return .ignored }
        if press.key == .escape {
            return session.handleEscape() ? .handled : .ignored
        }
        guard AppSettings.shared.keyboardPageTurning, !session.isTapHintVisible else { return .ignored }
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        let rtl = session.isRightToLeft
        switch press.key {
        case .rightArrow:
            rtl ? session.previousPage() : session.nextPage()
        case .leftArrow:
            rtl ? session.nextPage() : session.previousPage()
        case .downArrow, .pageDown:
            session.nextPage()
        case .upArrow, .pageUp:
            session.previousPage()
        case .space:
            if press.modifiers.contains(.shift) {
                session.previousPage()
            } else {
                session.nextPage()
            }
        default:
            return .ignored
        }
        return .handled
    }
}

struct ShellPopoverAnchors: View {
    @Bindable var session: ReaderSession
    let isKidsMode: Bool

    var body: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            ZStack {
                Color.clear
                    .popover(item: $session.annotationTarget, attachmentAnchor: .rect(.rect(Self.anchorRect(session.annotationTarget?.sourceRect, in: bounds)))) { target in
                        ShellAnnotationPopover(session: session, annotationID: target.id, isKidsMode: isKidsMode)
                            .presentationCompactAdaptation(.popover)
                    }
                Color.clear
                    .translationPresentation(
                        isPresented: $session.isTranslationPresented,
                        text: session.translationText,
                        attachmentAnchor: .rect(.rect(Self.anchorRect(session.translationAnchor, in: bounds)))
                    )
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    static func anchorRect(_ rect: CGRect?, in bounds: CGRect) -> CGRect {
        let fallback = CGRect(x: bounds.midX - 1, y: bounds.height * 0.4, width: 2, height: 2)
        guard let rect, !rect.isNull, !rect.isInfinite, rect.minX.isFinite, rect.minY.isFinite, bounds.intersects(rect) else {
            return fallback
        }
        let clipped = rect.intersection(bounds)
        return clipped.isNull ? fallback : clipped
    }
}

struct ShellChromeLayer: View {
    @Bindable var session: ReaderSession
    let isCompact: Bool
    let isKidsMode: Bool
    let router: AppRouter?
    let onClose: () -> Void

    var body: some View {
        let settings = AppSettings.shared
        ZStack {
            if !session.isChromeVisible, !session.isMarkupActive, session.status.isReady {
                ShellPageIndicator(style: settings.pageIndicator(for: session.paging), status: session.status, pageText: session.pageStatusText(forPage: session.status.pageNumber), color: session.indicatorColor, isRightToLeft: session.isRightToLeft)
                    .padding(.horizontal, 28)
                    .padding(.bottom, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity)
            }
            if session.isCurrentPageBookmarked, !session.isChromeVisible, !session.isMarkupActive {
                ShellBookmarkRibbon()
                    .padding(.trailing, 34)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea(edges: settings.fullscreenMode ? .top : [])
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            VStack(spacing: 10) {
                if session.isChromeVisible || session.isMarkupActive {
                    ShellTopBar(session: session, isCompact: isCompact, isKidsMode: isKidsMode, router: router, onClose: onClose)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if session.speech.isActive, session.isMarkupActive {
                    ShellSpeechBar(speech: session.speech)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                middle
                if session.speech.isActive, !session.isMarkupActive {
                    ShellSpeechBar(speech: session.speech)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if session.isChromeVisible, !session.isMarkupActive {
                    ShellBottomBar(session: session, isCompact: isCompact)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.horizontal, isCompact ? 10 : 16)
            .padding(.top, session.isMarkupActive && !session.isChromeVisible && settings.fullscreenMode ? 14 : 6)
            .padding(.bottom, session.isChromeVisible ? 8 : 20)
            if let level = session.brightnessHUDLevel {
                ShellBrightnessHUD(level: level)
                    .padding(.leading, 72)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
            if session.isTapHintVisible {
                ShellTapHintOverlay(
                    scheme: settings.tapScheme(for: session.paging),
                    isRightToLeft: session.isRightToLeft,
                    showsDayNightCorner: settings.dayNightTap && session.supportsAppearanceSettings,
                    showsBookmarkCorner: settings.bookmarkTap,
                    showsPencilHint: session.supportsMarkup && settings.pencil.drawsImmediately,
                    onDismiss: { session.dismissTapHint() }
                )
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.28), value: session.isChromeVisible)
        .animation(.smooth(duration: 0.28), value: session.isSidebarVisible)
        .animation(.smooth(duration: 0.28), value: session.isSearchVisible)
        .animation(.smooth(duration: 0.28), value: session.speech.isActive)
        .animation(.smooth(duration: 0.25), value: session.isMarkupActive)
        .animation(.spring(duration: 0.4, bounce: 0.35), value: session.isCurrentPageBookmarked)
        .animation(.smooth(duration: 0.25), value: session.search.isActive)
    }

    private var middle: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 12) {
                if !isCompact, session.isSidebarVisible {
                    ShellSidebarPanel(session: session, isSheet: false, isKidsMode: isKidsMode)
                        .frame(width: 360)
                        .clipShape(.rect(cornerRadius: RBTheme.panelCornerRadius))
                        .glassEffect(.regular, in: .rect(cornerRadius: RBTheme.panelCornerRadius))
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                if !isCompact, session.isSearchVisible {
                    ShellSearchPanel(search: session.search, isSheet: false) {
                        session.closePanels()
                    }
                    .frame(width: 380)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            VStack(spacing: 8) {
                if let toast = session.toast {
                    ShellToastView(toast: toast)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                if session.search.isActive, !session.isSearchVisible, !session.isMarkupActive {
                    ShellSearchNavigator(search: session.search) {
                        session.showSearch()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    @ViewBuilder
    func shellColorScheme(_ scheme: ColorScheme?) -> some View {
        if let scheme {
            environment(\.colorScheme, scheme)
        } else {
            self
        }
    }
}
