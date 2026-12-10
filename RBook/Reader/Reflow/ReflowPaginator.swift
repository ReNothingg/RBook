import UIKit
import WebKit

final class ReflowPaginator {
    weak var engine: ReflowReaderEngine? {
        didSet {
            proxy.engine = engine
            navigation.engine = engine
        }
    }
    let webView: WKWebView
    private let proxy = ReflowMessageProxy(role: .measure)
    private let navigation = ReflowNavigationDelegate(role: .measure)
    private let world: WKContentWorld
    private var queue: [Int] = []
    private var key = ""
    private var generation = 0
    private var current: Int?
    private var timeoutTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var advanceTask: Task<Void, Never>?
    private var forceHTML: Set<Int> = []
    private var failures: [Int: Int] = [:]
    private(set) var expectedURL: URL?
    private(set) var isRunning = false
    private var isPaused = false

    init(handler: ReflowSchemeHandler, world: WKContentWorld) {
        self.world = world
        let configuration = ReflowReaderEngine.makeConfiguration(handler: handler)
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 10, height: 10), configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.alpha = 0
        webView.isUserInteractionEnabled = false
        webView.accessibilityElementsHidden = true
        webView.isAccessibilityElement = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = navigation
        configuration.userContentController.add(proxy, contentWorld: world, name: "rbook")
        ReflowReaderEngine.installBlockingRules(on: configuration.userContentController)
    }

    func start(key: String, order: [Int]) {
        timeoutTask?.cancel()
        resumeTask?.cancel()
        advanceTask?.cancel()
        webView.stopLoading()
        generation += 1
        self.key = key
        queue = order.reversed()
        failures = [:]
        isRunning = true
        isPaused = false
        resumeTask?.cancel()
        advanceTask?.cancel()
        loadNext()
    }

    func stop() {
        generation += 1
        queue = []
        current = nil
        isRunning = false
        isPaused = false
        timeoutTask?.cancel()
        resumeTask?.cancel()
        expectedURL = nil
        webView.stopLoading()
    }

    func pause() {
        guard isRunning, !isPaused else { return }
        isPaused = true
        generation += 1
        if let current { queue.append(current) }
        current = nil
        timeoutTask?.cancel()
        advanceTask?.cancel()
        webView.stopLoading()
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.isPaused else { return }
            self.isPaused = false
            self.generation += 1
            self.loadNext()
        }
    }

    func tearDown() {
        stop()
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.removeFromSuperview()
    }

    func skipCurrent() {
        guard isRunning, let c = current else { return }
        failures[c, default: 0] += 1
        current = nil
        timeoutTask?.cancel()
        advanceTask?.cancel()
        loadNext()
    }

    func restartAfterCrash() {
        guard isRunning else { return }
        if let c = current { failures[c, default: 0] += 1 }
        current = nil
        timeoutTask?.cancel()
        advanceTask?.cancel()
        let token = generation
        advanceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.loadNext()
        }
    }

    private func loadNext() {
        guard isRunning, !isPaused, let engine else { return }
        while let c = queue.last, engine.isMeasured(c, key: key) || (failures[c] ?? 0) >= 2 {
            queue.removeLast()
        }
        guard !queue.isEmpty else {
            isRunning = false
            current = nil
            expectedURL = nil
            engine.paginatorDidFinish()
            return
        }
        generation += 1
        let chapter = queue.removeLast()
        current = chapter
        let force = forceHTML.contains(chapter)
        let config = engine.bootConfig(chapter: chapter, generation: generation, target: nil, measureOnly: true, forceHTML: force)
        engine.installUserScripts(on: webView, config: config)
        guard let url = engine.chapterURL(chapter, forceHTML: force) else {
            current = nil
            loadNext()
            return
        }
        expectedURL = url
        webView.load(URLRequest(url: url))
        let token = generation
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, self.generation == token, self.current == chapter else { return }
            self.failures[chapter, default: 0] += 1
            self.current = nil
            self.loadNext()
        }
    }

    func handle(_ body: [String: Any]) {
        guard isRunning, let chapter = current else { return }
        guard ReflowReaderEngine.int(body["gen"]) == generation else { return }
        guard ReflowReaderEngine.int(body["chapter"]) == chapter else { return }
        let type = body["type"] as? String ?? ""
        switch type {
        case "parseError":
            if !forceHTML.contains(chapter) {
                forceHTML.insert(chapter)
                queue.append(chapter)
            } else {
                failures[chapter, default: 0] += 2
            }
            current = nil
            timeoutTask?.cancel()
            loadNext()
        case "measured":
            timeoutTask?.cancel()
            current = nil
            let pages = ReflowReaderEngine.int(body["pages"]) ?? 0
            let measuredKey = body["key"] as? String ?? key
            if pages > 0, measuredKey == key {
                engine?.didMeasure(chapter: chapter, pages: pages, key: key)
            } else {
                failures[chapter, default: 0] += 1
            }
            let token = generation
            advanceTask?.cancel()
            advanceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, let self, self.generation == token else { return }
                self.loadNext()
            }
        default:
            break
        }
    }
}
