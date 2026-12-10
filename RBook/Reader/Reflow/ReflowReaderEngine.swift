import SwiftUI
import UIKit
import WebKit
import Observation

enum ReflowTarget {
    case start
    case end
    case text(Int)
    case fraction(Double)
    case page(Int)
    case fragment(String)
    case search(query: String, matchIndex: Int, approx: Int)
    case speech(start: Int, end: Int, text: String)
    case flash(start: Int, end: Int)

    var payload: [String: Any] {
        switch self {
        case .start: return ["kind": "page", "value": 0]
        case .end: return ["kind": "end"]
        case .text(let o): return ["kind": "text", "value": max(0, o)]
        case .fraction(let f): return ["kind": "fraction", "value": min(max(f.isFinite ? f : 0, 0), 1)]
        case .page(let p): return ["kind": "page", "value": max(0, p)]
        case .fragment(let id): return ["kind": "fragment", "value": id]
        case .search(let q, let m, let a): return ["kind": "search", "query": q, "match": m, "value": a]
        case .speech(let s, let e, let t): return ["kind": "speech", "start": s, "end": e, "text": t]
        case .flash(let s, let e): return ["kind": "flash", "start": s, "end": e]
        }
    }

    var script: (body: String, args: [String: Any]) {
        switch self {
        case .start: return ("return RB.goToPage(0)", [:])
        case .end: return ("return RB.goToEnd()", [:])
        case .text(let o): return ("return RB.goToText(o)", ["o": max(0, o)])
        case .fraction(let f): return ("return RB.goToFraction(f)", ["f": min(max(f.isFinite ? f : 0, 0), 1)])
        case .page(let p): return ("return RB.goToPage(p)", ["p": max(0, p)])
        case .fragment(let id): return ("return RB.goToFragment(id)", ["id": id])
        case .search(let q, let m, let a): return ("return RB.search(q, m, a)", ["q": q, "m": m, "a": a])
        case .speech(let s, let e, let t): return ("return RB.speak(s, e, t)", ["s": s, "e": e, "t": t])
        case .flash(let s, let e): return ("return RB.revealText(s, e)", ["s": s, "e": e])
        }
    }
}

enum ReflowTransition: Equatable {
    case none
    case cover
    case slide(forward: Bool)
    case slideVertical(forward: Bool)
}

@Observable
final class ReflowReaderEngine: ReaderEngine {
    let renderer: RendererKind = .reflowable
    private(set) var status = ReaderStatus()
    private(set) var pageScheme: ReaderColorScheme
    let toc: [TOCEntry]

    var supportsMarkup: Bool { true }
    var isMarkupActive = false
    var supportsSearch: Bool { true }
    var supportsTextSelection: Bool { true }
    var supportsThumbnails: Bool { false }
    var supportsSpeech: Bool { true }

    @ObservationIgnored let document: ReflowableDocument
    @ObservationIgnored let book: Book
    @ObservationIgnored weak var host: (any ReaderHost)?
    @ObservationIgnored var appearance: ReaderAppearance
    @ObservationIgnored let container: ReflowContainerView
    @ObservationIgnored let webView: ReflowWebView
    @ObservationIgnored let schemeHandler: ReflowSchemeHandler
    @ObservationIgnored let contentWorld: WKContentWorld
    @ObservationIgnored let textStore: ReflowTextStore
    @ObservationIgnored let pageCache: ReflowPageCache
    @ObservationIgnored let gestures: ReflowGestureCoordinator
    @ObservationIgnored let messageProxy: ReflowMessageProxy
    @ObservationIgnored let navigationDelegate: ReflowNavigationDelegate
    @ObservationIgnored var paginator: ReflowPaginator?
    @ObservationIgnored let pullIndicator: ReflowPullIndicator
    @ObservationIgnored let ink: ReflowInkController
    @ObservationIgnored var lastInkScroll: ReflowInkPlacement?
    @ObservationIgnored var inkSuspended = false
    @ObservationIgnored var contentSizeObservation: NSKeyValueObservation?

    @ObservationIgnored var chapterLookup: [String: Int] = [:]
    @ObservationIgnored var tocByChapter: [Int: [TOCEntry]] = [:]
    @ObservationIgnored var currentChapter = 0
    @ObservationIgnored var loadGeneration = 0
    @ObservationIgnored var isLoaded = false
    @ObservationIgnored var hasStarted = false
    @ObservationIgnored var hasBecomeReady = false
    @ObservationIgnored var initialTarget: ReflowTarget = .start
    @ObservationIgnored var overrideTarget: ReflowTarget?
    @ObservationIgnored var forceHTMLChapters: Set<Int> = []
    @ObservationIgnored var expectedURL: URL?
    @ObservationIgnored var chapterPage = 0
    @ObservationIgnored var chapterPageCount = 1
    @ObservationIgnored var chapterTextOffset = 0
    @ObservationIgnored var chapterTextTotal = 0
    @ObservationIgnored var isRightToLeftLayout = false
    @ObservationIgnored var currentTOCOffsets: [String: Int] = [:]
    @ObservationIgnored var textLengths: [Int]?
    @ObservationIgnored var prefixLengths: [Int] = []
    @ObservationIgnored var totalTextLength = 0
    @ObservationIgnored var swiftAnchors: [Int: [String: Int]] = [:]
    @ObservationIgnored var layoutKey = ""
    @ObservationIgnored var viewportSize: CGSize = .zero
    @ObservationIgnored var lastPaddings: UIEdgeInsets = .zero
    @ObservationIgnored var transitionSnapshot: UIView?
    @ObservationIgnored var transitionKind: ReflowTransition = .none
    @ObservationIgnored var transitionShift: CGFloat = 0
    @ObservationIgnored var isTransitioning = false
    @ObservationIgnored var hasSelection = false
    @ObservationIgnored var searchQuery: String?
    @ObservationIgnored var domText: (generation: Int, text: String)?
    @ObservationIgnored var speechSegment: SpeechSegment?
    @ObservationIgnored var lastLinkEvent: (href: String, time: Date)?
    @ObservationIgnored var lastAnnotationColor: HighlightColor?
    @ObservationIgnored var latestAnnotations: [Annotation] = []
    @ObservationIgnored var offsetObservation: NSKeyValueObservation?
    @ObservationIgnored var isPanning = false
    @ObservationIgnored var isAnimatingPage = false
    @ObservationIgnored var animationTargetPage: Int?
    @ObservationIgnored var panStartOffset: CGFloat = 0
    @ObservationIgnored var panStartPage = 0
    @ObservationIgnored var rtlAnchor: (page: Int, x: CGFloat)?
    @ObservationIgnored var relayoutCoverActive = false
    @ObservationIgnored var relayoutTask: Task<Void, Never>?
    @ObservationIgnored var relayoutFallbackTask: Task<Void, Never>?
    @ObservationIgnored var relayoutGeneration = 0
    @ObservationIgnored var relayoutNeedsConfig = false
    @ObservationIgnored var loadTimeoutTask: Task<Void, Never>?
    @ObservationIgnored var scrollStateTask: Task<Void, Never>?
    @ObservationIgnored var snapTask: Task<Void, Never>?
    @ObservationIgnored var paginatorStartTask: Task<Void, Never>?
    @ObservationIgnored var statusThrottleTask: Task<Void, Never>?
    @ObservationIgnored var lengthsTask: Task<Void, Never>?
    @ObservationIgnored var pullArmed: Int = 0
    @ObservationIgnored var initialTargetForCurrentLoad: ReflowTarget?
    @ObservationIgnored var isClosed = false
    @ObservationIgnored var wheelTurnHandled = false
    @ObservationIgnored var detectedLanguage: String?
    @ObservationIgnored var rulesReady = false
    @ObservationIgnored var rulesTimeoutTask: Task<Void, Never>?
    @ObservationIgnored var isSceneActive = true
    @ObservationIgnored var recoveryTask: Task<Void, Never>?
    @ObservationIgnored var javaScriptRequests: [UUID: CheckedContinuation<[String: Any]?, Never>] = [:]
    @ObservationIgnored var javaScriptTimeouts: [UUID: Task<Void, Never>] = [:]

    init(document: ReflowableDocument, book: Book, host: ReaderHost, appearance: ReaderAppearance) {
        self.document = document
        self.book = book
        self.host = host
        self.appearance = appearance
        self.pageScheme = appearance.reflow.colorScheme
        self.toc = document.toc
        self.container = ReflowContainerView(frame: .zero)
        self.contentWorld = WKContentWorld.world(name: "RBookReflow")
        self.textStore = ReflowTextStore(document: document)
        self.pageCache = ReflowPageCache(bookID: book.id, fingerprint: book.fingerprint)
        self.schemeHandler = ReflowSchemeHandler(resources: document.resources)
        self.gestures = ReflowGestureCoordinator()
        self.messageProxy = ReflowMessageProxy(role: .main)
        self.navigationDelegate = ReflowNavigationDelegate(role: .main)
        self.pullIndicator = ReflowPullIndicator()
        self.ink = ReflowInkController(bookID: book.id, pencil: appearance.pencil, inkStyle: appearance.reflow.colorScheme.isDark ? .dark : .light)
        self.webView = ReflowWebView(frame: .zero, configuration: Self.makeConfiguration(handler: schemeHandler))
        buildLookups()
        configureViews()
        if let position = book.position, document.chapters.indices.contains(position.index) {
            currentChapter = position.index
            if let t = position.textOffset {
                initialTarget = .text(t)
            } else if position.offset > 0 {
                initialTarget = .fraction(position.offset)
            }
        } else if let first = document.chapters.firstIndex(where: { $0.isLinear }) {
            currentChapter = first
        }
        status.chapterIndex = currentChapter
        status.locator = ReaderLocator(index: currentChapter, offset: 0, textOffset: nil, progression: book.position?.progression ?? 0)
        startTextIndexing()
    }

    static func make(document: OpenedDocument, book: Book, host: ReaderHost, appearance: ReaderAppearance) -> ReflowReaderEngine? {
        guard case .reflowable(let reflowable) = document else { return nil }
        return ReflowReaderEngine(document: reflowable, book: book, host: host, appearance: appearance)
    }

    static func makeConfiguration(handler: ReflowSchemeHandler) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.setURLSchemeHandler(handler, forURLScheme: ReflowResourceLoader.scheme)
        c.defaultWebpagePreferences.allowsContentJavaScript = false
        c.defaultWebpagePreferences.preferredContentMode = .mobile
        c.dataDetectorTypes = []
        c.allowsInlineMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.suppressesIncrementalRendering = false
        c.preferences.isTextInteractionEnabled = true
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        c.websiteDataStore = .nonPersistent()
        return c
    }

    private func buildLookups() {
        for chapter in document.chapters {
            let normalized = ZipPath.normalize(chapter.href)
            if chapterLookup[normalized] == nil { chapterLookup[normalized] = chapter.index }
            let lower = normalized.lowercased()
            if chapterLookup[lower] == nil { chapterLookup[lower] = chapter.index }
        }
        for entry in toc {
            tocByChapter[entry.index, default: []].append(entry)
        }
    }

    private func configureViews() {
        let scheme = appearance.reflow.colorScheme
        container.engine = self
        container.backgroundColor = scheme.uiBackground
        webView.engine = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.underPageBackgroundColor = scheme.uiBackground
        webView.tintColor = UIColor(Color(hex: scheme.linkHex))
        webView.allowsLinkPreview = false
        webView.allowsBackForwardNavigationGestures = false
        webView.navigationDelegate = navigationDelegate
        webView.uiDelegate = navigationDelegate
        webView.alpha = 0
        webView.isFindInteractionEnabled = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        let sv = webView.scrollView
        sv.backgroundColor = .clear
        sv.contentInsetAdjustmentBehavior = .never
        sv.automaticallyAdjustsScrollIndicatorInsets = false
        sv.showsHorizontalScrollIndicator = false
        sv.minimumZoomScale = 1
        sv.maximumZoomScale = 1
        sv.bouncesZoom = false
        sv.scrollsToTop = false
        sv.decelerationRate = .normal
        gestures.observeScrollPan(sv.panGestureRecognizer)
        container.addSubview(webView)
        pullIndicator.alpha = 0
        pullIndicator.isUserInteractionEnabled = false
        pullIndicator.overrideUserInterfaceStyle = scheme.isDark ? .dark : .light
        container.addSubview(pullIndicator)
        navigationDelegate.engine = self
        messageProxy.engine = self
        gestures.engine = self
        gestures.install(on: webView)
        let controller = webView.configuration.userContentController
        controller.add(messageProxy, contentWorld: contentWorld, name: "rbook")
        Self.installBlockingRules(on: controller) { [weak self] in
            self?.rulesReady = true
            self?.startIfPossible()
        }
        applyScrollMode()
        installInk()
        offsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.contentOffsetDidChange()
            }
        }
        contentSizeObservation = sv.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.inkScrollDidChange()
            }
        }
    }

    static func installBlockingRules(on controller: WKUserContentController, completion: (() -> Void)? = nil) {
        ReflowBlockingRules.fetch { list in
            if let list { controller.add(list) }
            completion?()
        }
    }

    var isContentReady: Bool { isLoaded && !isClosed }
    var isPagedMode: Bool { appearance.reflow.paging == .horizontal }

    func makeView() -> AnyView {
        AnyView(ReflowEngineRoot(engine: self))
    }

    func containerDidMoveToWindow() {
        if container.window != nil {
            container.setNeedsLayout()
        }
    }

    func containerSafeAreaDidChange() {
        guard hasStarted else { return }
        let p = paddings()
        if p != lastPaddings {
            lastPaddings = p
            let key = computeLayoutKey()
            if key != layoutKey {
                layoutKey = key
                if isLoaded {
                    cancelPageAnimation()
                    paginator?.stop()
                    inkSuspended = true
                    syncInk()
                }
            }
            scheduleRelayout(updateConfig: true)
        }
    }

    func containerDidLayout(boundsChanged: Bool) {
        let bounds = container.bounds
        let size = CGSize(width: max(0, bounds.width.rounded(.down)), height: max(0, bounds.height.rounded(.down)))
        let frame = CGRect(x: bounds.minX + ((bounds.width - size.width) / 2).rounded(.down), y: bounds.minY, width: size.width, height: size.height)
        webView.bounds = CGRect(origin: .zero, size: size)
        webView.center = CGPoint(x: frame.midX, y: frame.midY)
        if let paginator {
            paginator.webView.frame = frame
        }
        layoutPullIndicator()
        ink.layoutHint()
        guard size.width > 1, size.height > 1, container.window != nil, !isClosed else { return }
        let sizeChanged = size != viewportSize
        viewportSize = size
        if !hasStarted {
            startIfPossible()
            return
        }
        if sizeChanged {
            cancelPageAnimation()
            layoutKey = computeLayoutKey()
            paginator?.stop()
            if isLoaded {
                beginRelayoutCover()
                inkSuspended = true
                syncInk()
            }
            scheduleRelayout(updateConfig: false)
        }
    }

    var webViewRestFrame: CGRect {
        let size = webView.bounds.size
        return CGRect(x: webView.center.x - size.width / 2, y: webView.center.y - size.height / 2, width: size.width, height: size.height)
    }

    func startIfPossible() {
        guard !hasStarted, !isClosed, isSceneActive, viewportSize.width > 1, viewportSize.height > 1, container.window != nil else { return }
        guard rulesReady else {
            if rulesTimeoutTask == nil {
                rulesTimeoutTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(700))
                    guard !Task.isCancelled, let self, !self.hasStarted else { return }
                    self.rulesReady = true
                    self.startIfPossible()
                }
            }
            return
        }
        hasStarted = true
        lastPaddings = paddings()
        layoutKey = computeLayoutKey()
        guard !document.chapters.isEmpty else {
            hasBecomeReady = true
            publishStatus()
            return
        }
        loadChapter(currentChapter, target: initialTarget, transition: .none)
    }

    func paddings() -> UIEdgeInsets {
        let r = appearance.reflow
        let safe = container.safeAreaInsets
        let h = CGFloat(max(0, min(r.horizontalMargin, 400)))
        let v = CGFloat(max(0, min(r.verticalMargin, 400)))
        return UIEdgeInsets(
            top: max(v, 20).rounded(),
            left: (h + safe.left).rounded(),
            bottom: max(v, safe.bottom + 6).rounded(),
            right: (h + safe.right).rounded())
    }

    func columnsForCurrentSize() -> Int {
        let r = appearance.reflow
        let w = viewportSize.width.rounded(), h = viewportSize.height.rounded()
        return (r.paging == .horizontal && r.twoColumnsInLandscape && w >= 900 && w > h) ? 2 : 1
    }

    func computeLayoutKey() -> String {
        let r = appearance.reflow
        let p = paddings()
        let w = Int(viewportSize.width.rounded()), h = Int(viewportSize.height.rounded())
        let parts: [String] = [
            "v2", "\(w)x\(h)", "\(columnsForCurrentSize())",
            "\(Int(p.top)),\(Int(p.left)),\(Int(p.bottom)),\(Int(p.right))",
            r.font.rawValue, "\(r.fontSize)", "\(r.lineHeight)", "\(r.paragraphSpacing)", "\(r.paragraphIndent)",
            r.textAlignment.rawValue, "\(r.hyphenation)", "\(r.boldText)", r.paging.rawValue, r.textDirection.rawValue,
            "\(r.usePublisherStyles)"
        ]
        return parts.joined(separator: "|")
    }

    var directionValue: String {
        switch appearance.reflow.textDirection {
        case .auto: return document.isRightToLeft ? "rtl" : "auto"
        case .leftToRight: return "ltr"
        case .rightToLeft: return "rtl"
        }
    }

    var declaredLanguage: String? {
        for candidate in [document.language, book.language] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
        }
        return nil
    }

    var languageValue: String {
        declaredLanguage ?? detectedLanguage ?? ""
    }

    func liveConfig() -> [String: Any] {
        let r = appearance.reflow
        let p = paddings()
        return [
            "css": ReflowStyleSheet.theme(r, pencil: appearance.pencil),
            "mode": r.paging == .vertical ? "scroll" : "paged",
            "twoColumns": r.twoColumnsInLandscape,
            "pad": ["t": Double(p.top), "r": Double(p.right), "b": Double(p.bottom), "l": Double(p.left)],
            "dir": directionValue,
            "lang": languageValue,
            "pen": penConfig,
            "vw": Double(viewportSize.width),
            "vh": Double(viewportSize.height)
        ]
    }

    func bootConfig(chapter: Int, generation: Int, target: ReflowTarget?, measureOnly: Bool, forceHTML: Bool) -> [String: Any] {
        var c = liveConfig()
        c["gen"] = generation
        c["chapter"] = chapter
        c["measureOnly"] = measureOnly
        c["htmlFallback"] = forceHTML
        c["extraCSS"] = document.extraCSS ?? ""
        c["key"] = layoutKey
        if let target { c["target"] = target.payload }
        if !measureOnly {
            c["annotations"] = annotationPayload(currentAnnotations(), chapter: chapter)
            c["tocIds"] = (tocByChapter[chapter] ?? []).compactMap(\.fragment)
            if let q = searchQuery { c["search"] = q }
        }
        return c
    }

    func installUserScripts(on view: WKWebView, config: [String: Any]) {
        let controller = view.configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: ReflowScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: contentWorld))
        let json = Self.jsonString(config)
        controller.addUserScript(WKUserScript(source: "window.RB && window.RB.boot(\(json));", injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: contentWorld))
    }

    static func jsonString(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object), let data = try? JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    func chapterURL(_ index: Int, forceHTML: Bool) -> URL? {
        guard document.chapters.indices.contains(index) else { return nil }
        let href = document.chapters[index].href
        let path = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        return ReflowResourceLoader.url(forPath: path, forceHTML: forceHTML)
    }

    func chapterIndex(forPath path: String) -> Int? {
        let normalized = ZipPath.normalize(path)
        if let i = chapterLookup[normalized] { return i }
        if let i = chapterLookup[normalized.lowercased()] { return i }
        if let decoded = normalized.removingPercentEncoding, let i = chapterLookup[decoded] ?? chapterLookup[decoded.lowercased()] { return i }
        return nil
    }

    func isExpectedNavigation(_ url: URL, role: ReflowMessageRole) -> Bool {
        let expected = role == .main ? expectedURL : paginator?.expectedURL
        guard let expected else { return false }
        return Self.stripFragment(url) == Self.stripFragment(expected)
    }

    static func stripFragment(_ url: URL) -> String {
        var s = url.absoluteString
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        return s
    }

    func loadChapter(_ index: Int, target: ReflowTarget, transition: ReflowTransition, shift: CGFloat = 0) {
        guard !isClosed, document.chapters.indices.contains(index) else { return }
        guard hasStarted, viewportSize.width > 1, isSceneActive else {
            currentChapter = index
            initialTarget = target
            initialTargetForCurrentLoad = target
            isLoaded = false
            return
        }
        loadGeneration += 1
        cancelJavaScriptRequests()
        let generation = loadGeneration
        prepareTransition(transition, shift: shift)
        cancelPageAnimation()
        currentChapter = index
        isLoaded = false
        overrideTarget = nil
        initialTargetForCurrentLoad = target
        domText = nil
        currentTOCOffsets = [:]
        hasSelection = false
        chapterPage = 0
        chapterTextOffset = 0
        rtlAnchor = nil
        paginator?.pause()
        inkSuspended = false
        relayoutNeedsConfig = false
        lastInkScroll = nil
        syncInk()
        let force = forceHTMLChapters.contains(index)
        let config = bootConfig(chapter: index, generation: generation, target: target, measureOnly: false, forceHTML: force)
        installUserScripts(on: webView, config: config)
        guard let url = chapterURL(index, forceHTML: force) else {
            markLoadedWithoutLayout()
            return
        }
        expectedURL = url
        applyScrollMode()
        webView.load(URLRequest(url: url))
        loadTimeoutTask?.cancel()
        loadTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.isSceneActive, self.loadGeneration == generation, !self.isLoaded else { return }
            self.markLoadedWithoutLayout()
        }
    }

    private func markLoadedWithoutLayout() {
        isLoaded = true
        hasBecomeReady = true
        chapterPageCount = pageCache.pages(key: layoutKey, chapter: currentChapter) ?? 1
        chapterPage = min(chapterPage, chapterPageCount - 1)
        finishTransition()
        publishStatus()
    }

    func applyScrollMode() {
        let sv = webView.scrollView
        if isPagedMode {
            sv.isScrollEnabled = false
            sv.bounces = false
            sv.alwaysBounceVertical = false
            sv.alwaysBounceHorizontal = false
            sv.showsVerticalScrollIndicator = false
            sv.isPagingEnabled = false
        } else {
            sv.isScrollEnabled = true
            sv.bounces = true
            sv.alwaysBounceVertical = true
            sv.alwaysBounceHorizontal = false
            sv.showsVerticalScrollIndicator = true
            sv.isPagingEnabled = false
        }
    }

    func receive(_ body: [String: Any], role: ReflowMessageRole) {
        guard !isClosed else { return }
        if role == .measure {
            paginator?.handle(body)
            return
        }
        let type = body["type"] as? String ?? ""
        let generation = Self.int(body["gen"]) ?? -1
        guard generation == loadGeneration else { return }
        switch type {
        case "ready":
            handleReady(body)
        case "layout":
            guard isLoaded else { return }
            applyState(body)
            endRelayoutCover()
        case "link":
            handleLink(body)
        case "image":
            handleImage(body)
        case "annotation":
            handleAnnotationTap(body)
        case "tap":
            if let x = Self.double(body["x"]), let y = Self.double(body["y"]) {
                deliverTap(CGPoint(x: x, y: y))
            }
        case "penHighlight":
            handlePenHighlight(body)
        case "selection":
            hasSelection = body["active"] as? Bool ?? false
        case "parseError":
            if !forceHTMLChapters.contains(currentChapter) {
                forceHTMLChapters.insert(currentChapter)
                loadChapter(currentChapter, target: pendingTargetForReload(), transition: transitionKind, shift: transitionShift)
            }
        default:
            break
        }
    }

    func pendingTargetForReload() -> ReflowTarget {
        if isLoaded { return .text(chapterTextOffset) }
        return overrideTarget ?? initialTargetForCurrentLoad ?? initialTarget
    }

    private func handleReady(_ body: [String: Any]) {
        loadTimeoutTask?.cancel()
        isLoaded = true
        let firstReady = !hasBecomeReady
        hasBecomeReady = true
        if let toc = body["toc"] as? [String: Any] {
            var offsets: [String: Int] = [:]
            for (k, v) in toc { if let o = Self.int(v) { offsets[k] = o } }
            currentTOCOffsets = offsets
        }
        var needsRelayout = relayoutNeedsConfig
        if let w = Self.double(body["w"]), let h = Self.double(body["h"]),
           Int(w.rounded()) != Int(viewportSize.width.rounded()) || Int(h.rounded()) != Int(viewportSize.height.rounded()) {
            needsRelayout = true
        }
        if needsRelayout { inkSuspended = true }
        applyState(body)
        finishTransition()
        if needsRelayout {
            scheduleRelayout(updateConfig: true)
        }
        if firstReady {
            webView.alpha = 0
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.webView.alpha = 1
            }
        }
        if let target = overrideTarget {
            overrideTarget = nil
            run(target: target)
        }
        if let segment = speechSegment, let anchor = segment.anchor, anchor.index == currentChapter {
            Task { [weak self] in
                guard let self else { return }
                if let st = await self.js("return RB.speak(s, e, t)", ["s": anchor.start, "e": anchor.end, "t": segment.text]) {
                    self.applyState(st)
                }
            }
        }
        if let host {
            let fresh = host.annotations
            if fresh != latestAnnotations {
                latestAnnotations = fresh
                pushAnnotations()
            }
        }
        schedulePaginator()
    }

    func applyState(_ dict: [String: Any]) {
        guard !isClosed, isSceneActive else { return }
        guard (dict["ok"] as? Bool) != false else { return }
        if let p = Self.int(dict["page"]) { chapterPage = max(0, p) }
        if let n = Self.int(dict["pages"]) { chapterPageCount = max(1, n) }
        if let o = Self.int(dict["textOffset"]) { chapterTextOffset = max(0, o) }
        if let t = Self.int(dict["total"]) { chapterTextTotal = max(0, t) }
        if let r = dict["rtl"] as? Bool {
            if r != isRightToLeftLayout { rtlAnchor = nil }
            isRightToLeftLayout = r
        }
        chapterPage = min(chapterPage, chapterPageCount - 1)
        if let w = Self.double(dict["w"]), let h = Self.double(dict["h"]),
           Int(w.rounded()) == Int(viewportSize.width.rounded()), Int(h.rounded()) == Int(viewportSize.height.rounded()) {
            pageCache.set(key: layoutKey, chapter: currentChapter, pages: chapterPageCount)
        }
        if isRightToLeftLayout && isPagedMode {
            let sv = webView.scrollView
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(120))
                guard let self, !self.isPanning, !self.isAnimatingPage, self.isLoaded else { return }
                self.rtlAnchor = (self.chapterPage, sv.contentOffset.x)
                self.syncInk()
            }
        }
        publishStatus()
    }

    func run(target: ReflowTarget) {
        let call = target.script
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            if let st = await self.js(call.body, call.args), generation == self.loadGeneration {
                self.applyState(st)
            }
        }
    }

    func navigate(chapter: Int, target: ReflowTarget, transition: ReflowTransition) {
        guard !document.chapters.isEmpty else { return }
        let c = min(max(chapter, 0), document.chapters.count - 1)
        if !hasStarted {
            currentChapter = c
            initialTarget = target
            return
        }
        if c == currentChapter {
            if isLoaded {
                cancelPageAnimation()
                run(target: target)
            } else {
                overrideTarget = target
            }
            return
        }
        loadChapter(c, target: target, transition: transition)
    }

    func js(_ body: String, _ args: [String: Any] = [:]) async -> [String: Any]? {
        guard !isClosed, isSceneActive, !Task.isCancelled else { return nil }
        let id = UUID()
        let generation = loadGeneration
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                javaScriptRequests[id] = continuation
                javaScriptTimeouts[id] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    self?.completeJavaScript(id, result: nil)
                }
                webView.callAsyncJavaScript(body, arguments: args, in: nil, in: contentWorld) { [weak self] result in
                    guard let self else { return }
                    let value = generation == self.loadGeneration ? (try? result.get()) as? [String: Any] : nil
                    self.completeJavaScript(id, result: value)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.completeJavaScript(id, result: nil)
            }
        }
    }

    private func completeJavaScript(_ id: UUID, result: [String: Any]?) {
        javaScriptTimeouts.removeValue(forKey: id)?.cancel()
        javaScriptRequests.removeValue(forKey: id)?.resume(returning: result)
    }

    private func cancelJavaScriptRequests() {
        let requests = javaScriptRequests
        javaScriptRequests.removeAll()
        for task in javaScriptTimeouts.values { task.cancel() }
        javaScriptTimeouts.removeAll()
        for continuation in requests.values { continuation.resume(returning: nil) }
    }

    func jsFireAndForget(_ body: String, _ args: [String: Any] = [:]) {
        guard !isClosed, isLoaded, isSceneActive else { return }
        webView.callAsyncJavaScript(body, arguments: args, in: nil, in: contentWorld, completionHandler: nil)
    }

    static func int(_ value: Any?) -> Int? {
        if let n = value as? NSNumber {
            let d = n.doubleValue
            guard d.isFinite else { return nil }
            return Int(exactly: d.rounded())
        }
        if let i = value as? Int { return i }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let n = value as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        guard let value = value as? Double, value.isFinite else { return nil }
        return value
    }

    static func rect(_ value: Any?) -> CGRect? {
        guard let d = value as? [String: Any], let x = double(d["x"]), let y = double(d["y"]), let w = double(d["w"]), let h = double(d["h"]) else { return nil }
        return CGRect(x: x, y: y, width: max(0, w), height: max(0, h))
    }

    func toContainer(_ rect: CGRect?) -> CGRect? {
        guard let rect else { return nil }
        return webView.convert(rect, to: container)
    }

    func prepareTransition(_ kind: ReflowTransition, shift: CGFloat = 0) {
        webView.layer.removeAllAnimations()
        webView.transform = .identity
        transitionKind = kind
        isTransitioning = true
        if let old = transitionSnapshot {
            if webView.alpha <= 0.01 {
                if shift != 0, shift.isFinite { transitionShift = shift }
                return
            }
            old.removeFromSuperview()
            transitionSnapshot = nil
        }
        transitionShift = shift.isFinite ? shift : 0
        guard hasBecomeReady, webView.alpha > 0.01, container.window != nil,
              let snapshot = webView.snapshotView(afterScreenUpdates: false) else {
            if hasBecomeReady { webView.alpha = 0 }
            return
        }
        snapshot.frame = webView.frame
        snapshot.isUserInteractionEnabled = false
        container.insertSubview(snapshot, aboveSubview: webView)
        transitionSnapshot = snapshot
        webView.alpha = 0
    }

    func finishTransition() {
        isTransitioning = false
        let kind = transitionKind
        let shift = transitionShift
        transitionKind = .none
        transitionShift = 0
        guard let snapshot = transitionSnapshot else {
            if hasBecomeReady && webView.alpha < 1 {
                UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction]) {
                    self.webView.alpha = 1
                }
            }
            return
        }
        transitionSnapshot = nil
        let w = container.bounds.width
        let h = container.bounds.height
        let animate = appearance.pageAnimation && !UIAccessibility.isReduceMotionEnabled
        switch kind {
        case .slide(let forward) where animate:
            let sign: CGFloat = (forward != isRightToLeftLayout) ? 1 : -1
            let start = sign * w + shift
            let travel = max(1, abs(start))
            webView.alpha = 1
            webView.transform = CGAffineTransform(translationX: start, y: 0)
            let duration = min(0.4, max(0.22, Double(travel / max(w, 1)) * 0.36))
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction, .curveEaseOut]) {
                self.webView.transform = .identity
                snapshot.transform = CGAffineTransform(translationX: -start, y: 0)
            } completion: { _ in
                snapshot.removeFromSuperview()
            }
        case .slideVertical(let forward) where animate:
            let sign: CGFloat = forward ? 1 : -1
            webView.alpha = 1
            webView.transform = CGAffineTransform(translationX: 0, y: sign * h)
            UIView.animate(withDuration: 0.38, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
                self.webView.transform = .identity
                snapshot.transform = CGAffineTransform(translationX: 0, y: -sign * h * 0.3)
                snapshot.alpha = 0
            } completion: { _ in
                snapshot.removeFromSuperview()
            }
        case .none:
            webView.alpha = 1
            snapshot.removeFromSuperview()
        default:
            webView.alpha = 1
            UIView.animate(withDuration: animate ? 0.2 : 0.12, delay: 0, options: [.allowUserInteraction]) {
                snapshot.alpha = 0
            } completion: { _ in
                snapshot.removeFromSuperview()
            }
        }
    }

    func beginRelayoutCover() {
        guard !relayoutCoverActive, !isTransitioning else { return }
        relayoutCoverActive = true
        webView.layer.removeAllAnimations()
        webView.alpha = 0
    }

    func endRelayoutCover() {
        guard relayoutCoverActive else { return }
        relayoutCoverActive = false
        UIView.animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.webView.alpha = 1
        }
    }

    func scheduleRelayout(updateConfig: Bool) {
        relayoutTask?.cancel()
        relayoutFallbackTask?.cancel()
        relayoutGeneration += 1
        let token = relayoutGeneration
        if updateConfig { relayoutNeedsConfig = true }
        relayoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self, self.isLoaded, self.isSceneActive else { return }
            let generation = self.loadGeneration
            let useConfig = self.relayoutNeedsConfig
            self.relayoutNeedsConfig = false
            let result: [String: Any]?
            if useConfig {
                result = await self.js("return RB.update(c)", ["c": self.liveConfig()])
            } else {
                result = await self.js("return RB.relayout()")
            }
            guard !Task.isCancelled, generation == self.loadGeneration, token == self.relayoutGeneration else { return }
            if let result { self.applyState(result) }
            self.resumeInk()
            self.endRelayoutCover()
            self.schedulePaginator()
        }
        relayoutFallbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, !self.isClosed, self.isSceneActive, token == self.relayoutGeneration else { return }
            self.resumeInk()
            self.endRelayoutCover()
        }
    }

    func resumeInk() {
        guard inkSuspended else { return }
        inkSuspended = false
        syncInk()
    }

    func apply(_ appearance: ReaderAppearance) {
        let old = self.appearance
        self.appearance = appearance
        let scheme = appearance.reflow.colorScheme
        if pageScheme != scheme { pageScheme = scheme }
        container.backgroundColor = scheme.uiBackground
        webView.underPageBackgroundColor = scheme.uiBackground
        webView.tintColor = UIColor(Color(hex: scheme.linkHex))
        pullIndicator.overrideUserInterfaceStyle = scheme.isDark ? .dark : .light
        applyInkAppearance()
        guard old != appearance else { return }
        let modeChanged = old.reflow.paging != appearance.reflow.paging
        if modeChanged {
            cancelPageAnimation()
            applyScrollMode()
            pullArmed = 0
            pullIndicator.alpha = 0
            rtlAnchor = nil
        }
        let newKey = computeLayoutKey()
        let layoutChanged = newKey != layoutKey
        layoutKey = newKey
        lastPaddings = paddings()
        if !layoutChanged && old.pencil != appearance.pencil { syncInk() }
        guard hasStarted else { return }
        guard isLoaded else {
            loadChapter(currentChapter, target: pendingTargetForReload(), transition: .cover)
            return
        }
        if layoutChanged {
            cancelPageAnimation()
            paginator?.stop()
            inkSuspended = true
            syncInk()
        }
        let generation = loadGeneration
        let config = liveConfig()
        Task { [weak self] in
            guard let self else { return }
            if let st = await self.js("return RB.update(c)", ["c": config]), generation == self.loadGeneration {
                self.applyState(st)
            }
            if layoutChanged {
                self.resumeInk()
                self.schedulePaginator()
            }
        }
    }

    func publishStatus() {
        var s = ReaderStatus()
        let count = document.chapters.count
        guard count > 0 else {
            s.isReady = hasBecomeReady
            if s != status {
                status = s
                host?.readerStatusDidChange(s)
            }
            syncInk()
            return
        }
        let density = pageDensity()
        var before = 0
        var total = 0
        for c in 0..<count {
            let p = pageCount(for: c, density: density)
            if c < currentChapter { before += p }
            total += p
        }
        let localCount = max(1, chapterPageCount)
        let local = min(max(0, chapterPage), localCount - 1)
        s.chapterIndex = currentChapter
        s.chapterPage = local + 1
        s.chapterPageCount = localCount
        s.pageNumber = max(1, before + local + 1)
        s.pageCount = max(total, s.pageNumber)
        s.chapterTitle = chapterTitle(chapter: currentChapter, offset: chapterTextOffset, useLiveOffsets: true)
        s.locator = currentLocator()
        s.isReady = hasBecomeReady
        if s != status {
            status = s
            host?.readerStatusDidChange(s)
        }
        syncInk()
    }

    func schedulePublishStatus() {
        guard statusThrottleTask == nil else { return }
        statusThrottleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, !self.isClosed else { return }
            self.statusThrottleTask = nil
            self.publishStatus()
        }
    }

    func currentLocator() -> ReaderLocator {
        let fraction: Double
        if chapterTextTotal > 0 {
            fraction = min(1, Double(chapterTextOffset) / Double(chapterTextTotal))
        } else if chapterPageCount > 1 {
            fraction = Double(chapterPage) / Double(chapterPageCount - 1)
        } else {
            fraction = 0
        }
        let atEnd = currentChapter == document.chapters.count - 1 && chapterPage >= chapterPageCount - 1
        let progression = atEnd ? 1 : progression(chapter: currentChapter, offset: chapterTextOffset, domTotal: chapterTextTotal, fraction: fraction)
        return ReaderLocator(index: currentChapter, offset: fraction, textOffset: chapterTextOffset, progression: progression)
    }

    func progression(chapter: Int, offset: Int, domTotal: Int?, fraction: Double? = nil) -> Double {
        let count = document.chapters.count
        guard count > 0 else { return 0 }
        if let lengths = textLengths, totalTextLength > 0, lengths.indices.contains(chapter) {
            let len = lengths[chapter]
            var within: Double
            if let domTotal, domTotal > 0 {
                within = Double(offset) / Double(domTotal) * Double(len)
            } else {
                within = Double(min(max(0, offset), len))
            }
            within = min(max(within, 0), Double(len))
            return min(1, max(0, (Double(prefixLengths[chapter]) + within) / Double(totalTextLength)))
        }
        let f: Double
        if let fraction {
            f = fraction
        } else if let domTotal, domTotal > 0 {
            f = Double(offset) / Double(domTotal)
        } else {
            f = 0
        }
        return min(1, max(0, (Double(chapter) + min(max(f, 0), 1)) / Double(count)))
    }

    func pageDensity() -> Double? {
        guard let lengths = textLengths else { return nil }
        var pages = 0
        var chars = 0
        for (c, p) in pageCache.all(key: layoutKey) where lengths.indices.contains(c) && lengths[c] > 400 {
            pages += p
            chars += lengths[c]
        }
        if chars > 0 { return Double(pages) / Double(chars) }
        let r = appearance.reflow
        let p = paddings()
        let cols = Double(columnsForCurrentSize())
        let width = max(100, Double(viewportSize.width) / cols - Double(p.left + p.right))
        let height = max(100, Double(viewportSize.height) - Double(p.top + p.bottom))
        let charsPerLine = width / (r.fontSize * 0.5)
        let lines = height / (r.fontSize * r.lineHeight)
        let perColumn = max(200, charsPerLine * lines * 0.85)
        return 1 / (perColumn * cols)
    }

    func pageCount(for chapter: Int, density: Double?) -> Int {
        if chapter == currentChapter && isLoaded { return max(1, chapterPageCount) }
        if let p = pageCache.pages(key: layoutKey, chapter: chapter) { return p }
        if let lengths = textLengths, lengths.indices.contains(chapter), let density {
            let chars = lengths[chapter]
            if chars <= 0 { return 1 }
            return max(1, Int((Double(chars) * density).rounded(.up)))
        }
        if isLoaded, chapterPageCount > 0 { return chapterPageCount }
        return 1
    }

    func estimatedGlobalPage(chapter: Int, fraction: Double) -> Int {
        let density = pageDensity()
        var before = 0
        for c in 0..<min(chapter, document.chapters.count) { before += pageCount(for: c, density: density) }
        let pages = pageCount(for: chapter, density: density)
        let local = min(pages - 1, max(0, Int((min(max(fraction, 0), 1) * Double(pages)).rounded(.down))))
        return before + local + 1
    }

    func chapterTitle(chapter: Int, offset: Int, useLiveOffsets: Bool) -> String? {
        var best: TOCEntry?
        var bestOffset = Int.min
        for entry in tocByChapter[chapter] ?? [] {
            var o = 0
            if let f = entry.fragment {
                if useLiveOffsets && chapter == currentChapter, let live = currentTOCOffsets[f] {
                    o = live
                } else if let a = swiftAnchors[chapter]?[f] {
                    o = a
                } else {
                    o = 0
                }
            }
            if o <= offset + 1 && o >= bestOffset {
                best = entry
                bestOffset = o
            }
        }
        if let best { return best.title }
        if let previous = toc.last(where: { $0.index < chapter }) { return previous.title }
        if document.chapters.indices.contains(chapter), let title = document.chapters[chapter].title, !title.isEmpty { return title }
        return nil
    }

    func startTextIndexing() {
        let store = textStore
        let needsLanguage = declaredLanguage == nil
        lengthsTask = Task { [weak self] in
            let result = await Self.computeLengths(store, detectLanguage: needsLanguage)
            guard let self, !Task.isCancelled else { return }
            self.applyLengths(result)
            if let language = result.language, self.declaredLanguage == nil, self.detectedLanguage == nil {
                self.detectedLanguage = language
                self.pushDetectedLanguage(language)
            }
            self.publishStatus()
        }
    }

    func applyLengths(_ result: LengthResult) {
        guard textLengths == nil else { return }
        textLengths = result.lengths
        var prefix: [Int] = []
        prefix.reserveCapacity(result.lengths.count)
        var sum = 0
        for l in result.lengths {
            prefix.append(sum)
            sum += l
        }
        prefixLengths = prefix
        totalTextLength = sum
        swiftAnchors = result.anchors
    }

    func pushDetectedLanguage(_ language: String) {
        guard isLoaded, !isClosed else { return }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            if let st = await self.js("return RB.update(c)", ["c": ["lang": language]]), generation == self.loadGeneration {
                self.applyState(st)
            }
        }
    }

    nonisolated struct LengthResult: Sendable {
        let lengths: [Int]
        let anchors: [Int: [String: Int]]
        let language: String?
    }

    @concurrent nonisolated static func computeLengths(_ store: ReflowTextStore, detectLanguage: Bool) async -> LengthResult {
        let lengths = store.allLengths()
        let language = detectLanguage ? store.dominantLanguage() : nil
        return LengthResult(lengths: lengths, anchors: store.allAnchors(), language: language)
    }

    func schedulePaginator() {
        paginatorStartTask?.cancel()
        paginatorStartTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled, let self, self.isLoaded, self.isSceneActive, !self.isClosed else { return }
            self.startPaginator()
        }
    }

    func startPaginator() {
        let count = document.chapters.count
        guard count > 1, viewportSize.width > 1, isSceneActive, !isClosed else { return }
        let measured = pageCache.all(key: layoutKey)
        var order: [Int] = []
        for distance in 1..<count {
            let after = currentChapter + distance
            let before = currentChapter - distance
            if after < count, measured[after] == nil { order.append(after) }
            if before >= 0, measured[before] == nil { order.append(before) }
        }
        guard !order.isEmpty else { return }
        if paginator == nil {
            let p = ReflowPaginator(handler: schemeHandler, world: contentWorld)
            p.engine = self
            p.webView.frame = webViewRestFrame
            container.insertSubview(p.webView, at: 0)
            paginator = p
        }
        paginator?.start(key: layoutKey, order: order)
    }

    func isMeasured(_ chapter: Int, key: String) -> Bool {
        pageCache.pages(key: key, chapter: chapter) != nil
    }

    func didMeasure(chapter: Int, pages: Int, key: String) {
        pageCache.set(key: key, chapter: chapter, pages: pages)
        if key == layoutKey { schedulePublishStatus() }
    }

    func paginatorDidFinish() {
        pageCache.saveNow()
        publishStatus()
    }

    func currentAnnotations() -> [Annotation] {
        if let host { return host.annotations }
        return latestAnnotations
    }

    func navigationDidFail(role: ReflowMessageRole, error: any Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
        if role == .measure {
            paginator?.skipCurrent()
            return
        }
        if !isLoaded {
            markLoadedWithoutLayout()
        }
    }

    func webContentProcessDidTerminate(role: ReflowMessageRole) {
        if role == .measure {
            paginator?.restartAfterCrash()
            return
        }
        guard !isClosed, hasStarted else { return }
        let target = pendingTargetForReload()
        isLoaded = false
        initialTargetForCurrentLoad = target
        guard isSceneActive else { return }
        loadChapter(currentChapter, target: target, transition: .none)
    }

    func setSceneActive(_ active: Bool) {
        guard !isClosed, isSceneActive != active else { return }
        isSceneActive = active
        recoveryTask?.cancel()
        if !active {
            cancelPageAnimation()
            paginatorStartTask?.cancel()
            paginator?.stop()
            loadTimeoutTask?.cancel()
            relayoutTask?.cancel()
            relayoutFallbackTask?.cancel()
            scrollStateTask?.cancel()
            snapTask?.cancel()
            cancelJavaScriptRequests()
            pageCache.saveNow()
            ink.flush()
            return
        }
        guard hasStarted else {
            startIfPossible()
            return
        }
        let generation = loadGeneration
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            let state = await self.js("return window.RB ? RB.state() : null")
            guard !Task.isCancelled, !self.isClosed, self.isSceneActive, self.loadGeneration == generation else { return }
            if let state, state["ok"] as? Bool == true, self.isLoaded {
                self.applyState(state)
                self.endRelayoutCover()
                self.scheduleRelayout(updateConfig: true)
            } else {
                self.loadChapter(self.currentChapter, target: self.pendingTargetForReload(), transition: .none)
            }
        }
    }

    func trimMemory() {
        textStore.trim()
        paginatorStartTask?.cancel()
        paginator?.tearDown()
        paginator = nil
    }

    func prepareForClose() {
        guard !isClosed else { return }
        ink.invalidate()
        if isMarkupActive { isMarkupActive = false }
        isClosed = true
        recoveryTask?.cancel()
        cancelJavaScriptRequests()
        loadTimeoutTask?.cancel()
        relayoutTask?.cancel()
        relayoutFallbackTask?.cancel()
        scrollStateTask?.cancel()
        snapTask?.cancel()
        paginatorStartTask?.cancel()
        statusThrottleTask?.cancel()
        lengthsTask?.cancel()
        rulesTimeoutTask?.cancel()
        paginator?.stop()
        paginator?.tearDown()
        paginator = nil
        offsetObservation?.invalidate()
        offsetObservation = nil
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        pageCache.saveNow()
        webView.stopLoading()
        let controller = webView.configuration.userContentController
        controller.removeAllScriptMessageHandlers()
        controller.removeAllUserScripts()
        messageProxy.engine = nil
        navigationDelegate.engine = nil
        gestures.engine = nil
        webView.engine = nil
        container.engine = nil
        host = nil
    }
}


enum ReflowBlockingRules {
    static let identifier = "RBookReflowBlockRemote.v2"
    static let source = #"[{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"block"}}]"#
    private static var list: WKContentRuleList?
    private static var waiters: [(WKContentRuleList?) -> Void] = []
    private static var isLoading = false
    private static var failed = false

    static func fetch(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if let list {
            completion(list)
            return
        }
        if failed {
            completion(nil)
            return
        }
        waiters.append(completion)
        guard !isLoading else { return }
        isLoading = true
        guard let store = WKContentRuleListStore.default() else {
            finish(nil)
            return
        }
        store.lookUpContentRuleList(forIdentifier: identifier) { found, _ in
            MainActor.assumeIsolated {
                if let found {
                    finish(found)
                    return
                }
                store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: source) { compiled, _ in
                    MainActor.assumeIsolated {
                        finish(compiled)
                    }
                }
            }
        }
    }

    private static func finish(_ result: WKContentRuleList?) {
        list = result
        failed = result == nil
        isLoading = false
        let pending = waiters
        waiters = []
        for w in pending { w(result) }
    }
}
