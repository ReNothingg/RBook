import SwiftUI
import UIKit
import QuickLook
import Observation

@Observable
final class QuickLookReaderEngine: ReaderEngine {
    let renderer: RendererKind = .quickLook
    private(set) var status: ReaderStatus
    let toc: [TOCEntry] = []
    var supportsMarkup: Bool { false }
    var isMarkupActive: Bool { false }
    var supportsSearch: Bool { false }
    var supportsTextSelection: Bool { false }
    var supportsThumbnails: Bool { false }
    var supportsSpeech: Bool { false }
    let schemeBackground: Color

    @ObservationIgnored let url: URL
    @ObservationIgnored private weak var host: ReaderHost?
    @ObservationIgnored private let book: Book
    @ObservationIgnored private weak var controller: QuickLookHostController?
    @ObservationIgnored private var pendingProgression: Double?
    @ObservationIgnored private let scheme: ReaderColorScheme = .day
    @ObservationIgnored private var flushScheduled = false
    @ObservationIgnored private var isClosed = false

    init(url: URL, book: Book, host: ReaderHost) {
        self.url = url
        self.book = book
        self.host = host
        self.schemeBackground = ReaderColorScheme.day.background
        let progression = min(max(book.position?.progression ?? 0, 0), 1)
        var initial = ReaderStatus()
        initial.pageCount = 1
        initial.pageNumber = 1
        initial.locator = ReaderLocator(index: 0, offset: progression, textOffset: nil, progression: progression)
        initial.isReady = false
        self.status = initial
        self.pendingProgression = progression > 0.001 ? progression : nil
    }

    func makeView() -> AnyView {
        AnyView(QuickLookReaderContainer(engine: self))
    }

    func makeController() -> QuickLookHostController {
        let title = book.title.isEmpty ? Book.titleFromFileName(book.fileName) : book.title
        let controller = QuickLookHostController(url: url, background: scheme.uiBackground, style: scheme.isDark ? .dark : .light, title: title)
        controller.onTap = { [weak self] location, size in
            self?.host?.readerDidTap(at: location, in: size)
        }
        controller.onProgress = { [weak self] progression in
            self?.updateProgress(progression)
        }
        controller.onReady = { [weak self] in
            self?.markReady()
        }
        controller.onOpenURL = { [weak self] url in
            self?.host?.readerDidRequestOpenURL(url)
        }
        controller.onScrollViewFound = { [weak self, weak controller] in
            guard let self, let controller, let pending = self.pendingProgression else { return }
            self.pendingProgression = nil
            controller.scroll(toProgression: pending, animated: false)
        }
        self.controller = controller
        return controller
    }

    func controllerWillDismantle(_ controller: QuickLookHostController) {
        if self.controller === controller {
            self.controller = nil
        }
    }

    private func markReady() {
        guard !status.isReady, !isClosed else { return }
        status.isReady = true
        host?.readerStatusDidChange(status)
    }

    private func updateProgress(_ progression: Double) {
        guard !isClosed else { return }
        let p = min(max(progression, 0), 1)
        guard abs(p - status.locator.progression) > 0.0005 else { return }
        status.locator = ReaderLocator(index: 0, offset: p, textOffset: nil, progression: p)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.flushScheduled = false
            guard !self.isClosed else { return }
            self.host?.readerStatusDidChange(self.status)
        }
    }

    func go(to locator: ReaderLocator, animated: Bool) {
        go(toProgression: locator.progression)
    }

    func go(toProgression progression: Double) {
        let p = progression.isFinite ? min(max(progression, 0), 1) : 0
        if let controller, controller.hasScrollView {
            controller.scroll(toProgression: p, animated: false)
        } else {
            pendingProgression = p
        }
    }

    func go(toPage pageNumber: Int) {
        go(toProgression: pageNumber <= 1 ? 0 : 1)
    }

    func go(to entry: TOCEntry) {}

    func nextPage(animated: Bool) {
        controller?.page(forward: true, animated: animated && (host?.appearance.pageAnimation ?? true))
    }

    func previousPage(animated: Bool) {
        controller?.page(forward: false, animated: animated && (host?.appearance.pageAnimation ?? true))
    }

    func apply(_ appearance: ReaderAppearance) {}

    func search(_ query: String) async -> [ReaderSearchResult] { [] }

    func show(_ result: ReaderSearchResult) {}

    func clearSearch() {}

    func annotationsDidChange(_ annotations: [Annotation]) {}

    func reveal(_ annotation: Annotation) {}

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment] { [] }

    func highlightSpeech(_ segment: SpeechSegment?) {}

    func prepareForClose() {
        guard !isClosed else { return }
        host?.readerStatusDidChange(status)
        isClosed = true
        controller?.stopObserving()
    }
}

private struct QuickLookReaderContainer: View {
    let engine: QuickLookReaderEngine

    var body: some View {
        QuickLookRepresentable(engine: engine)
            .background(engine.schemeBackground)
            .ignoresSafeArea()
    }
}

private struct QuickLookRepresentable: UIViewControllerRepresentable {
    let engine: QuickLookReaderEngine

    func makeUIViewController(context: Context) -> QuickLookHostController {
        let controller = engine.makeController()
        controller.onDismantle = { [weak engine] dismantled in
            engine?.controllerWillDismantle(dismantled)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: QuickLookHostController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: QuickLookHostController, coordinator: ()) {
        uiViewController.stopObserving()
        uiViewController.onDismantle?(uiViewController)
        uiViewController.onDismantle = nil
    }
}

final class QuickLookHostController: UIViewController, QLPreviewControllerDataSource, QLPreviewControllerDelegate, UIGestureRecognizerDelegate {
    let url: URL
    private let documentTitle: String
    private let background: UIColor
    private var preview: QLPreviewController?
    private var unavailableHost: UIHostingController<QuickLookUnavailableView>?
    private weak var contentScrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var sizeObservation: NSKeyValueObservation?
    private var discoveryTask: Task<Void, Never>?
    private let singleTap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private var didSignalReady = false

    var onTap: ((CGPoint, CGSize) -> Void)?
    var onProgress: ((Double) -> Void)?
    var onReady: (() -> Void)?
    var onScrollViewFound: (() -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onDismantle: ((QuickLookHostController) -> Void)?

    init(url: URL, background: UIColor, style: UIUserInterfaceStyle, title: String) {
        self.url = url
        self.background = background
        self.documentTitle = title
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = style
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var hasScrollView: Bool { contentScrollView != nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = background
        if QLPreviewController.canPreview(url as NSURL) {
            installPreview()
        } else {
            installUnavailable()
        }
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delaysTouchesEnded = false
        doubleTap.delegate = self
        singleTap.numberOfTapsRequired = 1
        singleTap.cancelsTouchesInView = false
        singleTap.delaysTouchesEnded = false
        singleTap.delegate = self
        singleTap.require(toFail: doubleTap)
        singleTap.addTarget(self, action: #selector(handleTap(_:)))
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(singleTap)
    }

    private func installPreview() {
        let controller = QLPreviewController()
        controller.dataSource = self
        controller.delegate = self
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.backgroundColor = background
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
        preview = controller
    }

    private func installUnavailable() {
        let host = UIHostingController(rootView: QuickLookUnavailableView(url: url, title: documentTitle))
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        unavailableHost = host
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startDiscovery()
        if !didSignalReady {
            didSignalReady = true
            onReady?()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let preview {
            hideBars(in: preview.view)
        }
    }

    private func hideBars(in root: UIView) {
        for subview in root.subviews {
            if subview is UINavigationBar || subview is UIToolbar {
                if !subview.isHidden { subview.isHidden = true }
                continue
            }
            hideBars(in: subview)
        }
    }

    private func startDiscovery() {
        guard preview != nil, contentScrollView == nil, discoveryTask == nil else { return }
        discoveryTask = Task { [weak self] in
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, !Task.isCancelled else { return }
                if self.attachScrollView() {
                    self.discoveryTask = nil
                    return
                }
            }
            self?.discoveryTask = nil
        }
    }

    private func attachScrollView() -> Bool {
        guard let root = preview?.view, let scrollView = findScrollView(in: root) else { return false }
        contentScrollView = scrollView
        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.reportProgress()
            }
        }
        sizeObservation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.reportProgress()
            }
        }
        onScrollViewFound?()
        reportProgress()
        return true
    }

    private func findScrollView(in root: UIView) -> UIScrollView? {
        var queue: [UIView] = [root]
        var best: UIScrollView?
        var bestArea: CGFloat = 0
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let scrollView = view as? UIScrollView, !(view is UITextView) {
                let area = scrollView.bounds.width * scrollView.bounds.height
                if scrollView.contentSize.height > scrollView.bounds.height + 1, area > bestArea {
                    best = scrollView
                    bestArea = area
                }
            }
            queue.append(contentsOf: view.subviews)
        }
        return best
    }

    private func reportProgress() {
        guard let scrollView = contentScrollView else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
        guard maxY - minY > 1 else {
            onProgress?(1)
            return
        }
        let p = (scrollView.contentOffset.y - minY) / (maxY - minY)
        onProgress?(Double(min(max(p, 0), 1)))
    }

    func scroll(toProgression progression: Double, animated: Bool) {
        guard let scrollView = contentScrollView else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height)
        let y = minY + (maxY - minY) * CGFloat(min(max(progression, 0), 1))
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: animated)
    }

    func page(forward: Bool, animated: Bool) {
        guard let scrollView = contentScrollView else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height)
        let step = scrollView.bounds.height * 0.88
        let y = forward ? min(maxY, scrollView.contentOffset.y + step) : max(minY, scrollView.contentOffset.y - step)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    func stopObserving() {
        discoveryTask?.cancel()
        discoveryTask = nil
        offsetObservation?.invalidate()
        offsetObservation = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onTap?(recognizer.location(in: view), view.bounds.size)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is UIControl)
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        QuickLookPreviewItem(url: url, title: documentTitle)
    }

    func previewController(_ controller: QLPreviewController, editingModeFor previewItem: any QLPreviewItem) -> QLPreviewItemEditingMode {
        .disabled
    }

    func previewController(_ controller: QLPreviewController, shouldOpen url: URL, for item: any QLPreviewItem) -> Bool {
        if url.isFileURL { return true }
        guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return true }
        onOpenURL?(url)
        return false
    }
}

private final class QuickLookPreviewItem: NSObject, QLPreviewItem {
    let previewItemURL: URL?
    let previewItemTitle: String?

    init(url: URL, title: String) {
        previewItemURL = url
        previewItemTitle = title
    }
}

struct QuickLookUnavailableView: View {
    let url: URL
    let title: String

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 54, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Text("This document can't be displayed on iPad. You can open it in another app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            ShareLink(item: url) {
                Label("Open In…", systemImage: "square.and.arrow.up")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(RBTheme.accent)
            .hoverEffect(.highlight)
        }
        .padding(32)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: RBTheme.panelCornerRadius))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
