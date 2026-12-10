import SwiftUI
import UIKit
import WebKit

final class ReflowWebView: WKWebView {
    weak var engine: ReflowReaderEngine?

    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let engine, engine.isContentReady, engine.hasSelection || !engine.ink.ownsFirstResponder else { return }
        let removable: [UIMenu.Identifier] = [.lookup, .share, .speech, .learn, .replace, .transformations, .spelling, .format, .autoFill]
        for id in removable where builder.menu(for: id) != nil {
            builder.remove(menu: id)
        }
        let menu = makeSelectionMenu(engine: engine)
        if builder.menu(for: .standardEdit) != nil {
            builder.insertSibling(menu, afterMenu: .standardEdit)
        } else {
            builder.insertChild(menu, atEndOfMenu: .root)
        }
    }

    private func makeSelectionMenu(engine: ReflowReaderEngine) -> UIMenu {
        let colors: [UIMenuElement] = HighlightColor.allCases.map { color in
            UIAction(title: color.title, image: Self.swatch(color)) { [weak engine] _ in
                engine?.performTextAction(.highlight(color, .highlight))
            }
        }
        let lineColor = engine.lastAnnotationColor ?? engine.appearance.defaultHighlightColor
        let underline = UIAction(title: String(localized: "Underline"), image: UIImage(systemName: "underline")) { [weak engine] _ in
            engine?.performTextAction(.highlight(lineColor, .underline))
        }
        let strike = UIAction(title: String(localized: "Strikethrough"), image: UIImage(systemName: "strikethrough")) { [weak engine] _ in
            engine?.performTextAction(.highlight(lineColor, .strikethrough))
        }
        let highlight = UIMenu(
            title: String(localized: "Highlight"),
            image: UIImage(systemName: "highlighter"),
            children: [
                UIMenu(title: "", options: [.displayInline, .displayAsPalette], children: colors),
                UIMenu(title: "", options: .displayInline, children: [underline, strike])
            ])
        let note = UIAction(title: String(localized: "Add Note"), image: UIImage(systemName: "note.text.badge.plus")) { [weak engine] _ in
            engine?.performTextAction(.addNote)
        }
        let translate = UIAction(title: String(localized: "Translate"), image: UIImage(systemName: "translate")) { [weak engine] _ in
            engine?.performTextAction(.translate)
        }
        let lookUp = UIAction(title: String(localized: "Look Up"), image: UIImage(systemName: "character.book.closed")) { [weak engine] _ in
            engine?.performTextAction(.define)
        }
        let web = UIAction(title: String(localized: "Search Web"), image: UIImage(systemName: "magnifyingglass")) { [weak engine] _ in
            engine?.performTextAction(.webSearch)
        }
        let speak = UIAction(title: String(localized: "Speak"), image: UIImage(systemName: "speaker.wave.2")) { [weak engine] _ in
            engine?.performTextAction(.speak)
        }
        let share = UIAction(title: String(localized: "Share"), image: UIImage(systemName: "square.and.arrow.up")) { [weak engine] _ in
            engine?.performTextAction(.share)
        }
        return UIMenu(
            title: "",
            identifier: UIMenu.Identifier("com.renothingg.rbook.reflow.selection"),
            options: .displayInline,
            children: [highlight, note, translate, lookUp, web, speak, share])
    }

    private static func swatch(_ color: HighlightColor) -> UIImage? {
        UIImage(systemName: "circle.fill")?.withTintColor(color.uiColor, renderingMode: .alwaysOriginal)
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = super.keyCommands ?? []
        guard let engine, engine.isContentReady, AppSettings.shared.keyboardPageTurning else { return commands }
        let next = #selector(rbNextPage)
        let previous = #selector(rbPreviousPage)
        func command(_ input: String, _ modifiers: UIKeyModifierFlags, _ action: Selector) -> UIKeyCommand {
            let c = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
        if engine.isPagedMode {
            let rtl = engine.isRightToLeftLayout
            commands.append(command(UIKeyCommand.inputRightArrow, [], rtl ? previous : next))
            commands.append(command(UIKeyCommand.inputLeftArrow, [], rtl ? next : previous))
            commands.append(command(UIKeyCommand.inputDownArrow, [], next))
            commands.append(command(UIKeyCommand.inputUpArrow, [], previous))
        }
        commands.append(command(" ", [], next))
        commands.append(command(" ", .shift, previous))
        commands.append(command(UIKeyCommand.inputPageDown, [], next))
        commands.append(command(UIKeyCommand.inputPageUp, [], previous))
        return commands
    }

    @objc private func rbNextPage() {
        engine?.nextPage(animated: true)
    }

    @objc private func rbPreviousPage() {
        engine?.previousPage(animated: true)
    }
}

final class ReflowContainerView: UIView {
    weak var engine: ReflowReaderEngine?
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isOpaque = true
        accessibilityTraits.insert(.causesPageTurn)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        clipsToBounds = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        engine?.containerDidLayout(boundsChanged: bounds.size != lastBoundsSize)
        lastBoundsSize = bounds.size
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        engine?.containerDidMoveToWindow()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        engine?.containerSafeAreaDidChange()
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        engine?.accessibilityScroll(direction) ?? false
    }
}

struct ReflowEngineRoot: View {
    let engine: ReflowReaderEngine

    var body: some View {
        ReflowEngineView(engine: engine)
            .ignoresSafeArea()
            .background(engine.pageScheme.background.ignoresSafeArea())
            .accessibilityElement(children: .contain)
    }
}

struct ReflowEngineView: UIViewRepresentable {
    let engine: ReflowReaderEngine

    func makeUIView(context: Context) -> ReflowContainerView {
        engine.container
    }

    func updateUIView(_ uiView: ReflowContainerView, context: Context) {}
}

final class ReflowGestureCoordinator: NSObject, UIGestureRecognizerDelegate {
    weak var engine: ReflowReaderEngine?
    let tap = UITapGestureRecognizer()
    let pan = UIPanGestureRecognizer()
    let wheel = UIPanGestureRecognizer()
    private weak var scrollPan: UIPanGestureRecognizer?
    private(set) var touchDownTime: TimeInterval = 0

    override init() {
        super.init()
        tap.addTarget(self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        pan.addTarget(self, action: #selector(handlePan(_:)))
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = .continuous
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        pan.delegate = self
        wheel.addTarget(self, action: #selector(handleWheel(_:)))
        wheel.allowedScrollTypesMask = .discrete
        wheel.allowedTouchTypes = []
        wheel.cancelsTouchesInView = false
        wheel.delegate = self
    }

    func install(on view: UIView) {
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(wheel)
    }

    func observeScrollPan(_ recognizer: UIPanGestureRecognizer) {
        scrollPan = recognizer
        recognizer.addTarget(self, action: #selector(handleScrollPan(_:)))
    }

    @objc private func handleScrollPan(_ g: UIPanGestureRecognizer) {
        engine?.handleScrollViewPan(g)
    }

    func configure(pencilTaps: Bool, fingerInk: Bool) {
        let direct = NSNumber(value: UITouch.TouchType.direct.rawValue)
        let pointer = NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)
        let pencil = NSNumber(value: UITouch.TouchType.pencil.rawValue)
        let types = pencilTaps ? [direct, pointer, pencil] : [direct, pointer]
        let touches = fingerInk ? 2 : 1
        if tap.allowedTouchTypes != types { tap.allowedTouchTypes = types }
        if tap.isEnabled == fingerInk { tap.isEnabled = !fingerInk }
        if pan.minimumNumberOfTouches != touches || pan.maximumNumberOfTouches != touches {
            if fingerInk {
                pan.maximumNumberOfTouches = touches
                pan.minimumNumberOfTouches = touches
            } else {
                pan.minimumNumberOfTouches = touches
                pan.maximumNumberOfTouches = touches
            }
        }
        guard let scrollPan else { return }
        if scrollPan.allowedTouchTypes != types { scrollPan.allowedTouchTypes = types }
        if scrollPan.minimumNumberOfTouches != touches { scrollPan.minimumNumberOfTouches = touches }
        if let pinch = (scrollPan.view as? UIScrollView)?.pinchGestureRecognizer, pinch.allowedTouchTypes != types {
            pinch.allowedTouchTypes = types
        }
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, let view = g.view else { return }
        engine?.handleNativeTap(at: g.location(in: view))
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        engine?.handlePagePan(g)
    }

    @objc private func handleWheel(_ g: UIPanGestureRecognizer) {
        engine?.handleWheel(g)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let engine else { return false }
        if gestureRecognizer === pan {
            let isTrackpadScroll = pan.numberOfTouches == 0
            if !isTrackpadScroll && ProcessInfo.processInfo.systemUptime - touchDownTime > 0.55 { return false }
            return engine.pagePanShouldBegin(pan)
        }
        if gestureRecognizer === wheel {
            return engine.wheelShouldBegin()
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === pan { touchDownTime = touch.timestamp }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

nonisolated enum ReflowMessageRole: Sendable {
    case main
    case measure
}

final class ReflowMessageProxy: NSObject, WKScriptMessageHandler {
    weak var engine: ReflowReaderEngine?
    let role: ReflowMessageRole

    init(role: ReflowMessageRole) {
        self.role = role
        super.init()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        engine?.receive(body, role: role)
    }
}

final class ReflowNavigationDelegate: NSObject, WKNavigationDelegate, WKUIDelegate {
    weak var engine: ReflowReaderEngine?
    let role: ReflowMessageRole

    init(role: ReflowMessageRole) {
        self.role = role
        super.init()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == ReflowResourceLoader.scheme {
            if navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
                decisionHandler(.cancel)
                if role == .main { engine?.handleNavigationLink(url) }
                return
            }
            if !isMainFrame {
                decisionHandler(.allow)
                return
            }
            decisionHandler(engine?.isExpectedNavigation(url, role: role) == true ? .allow : .cancel)
            return
        }
        if scheme == "about" || scheme == "data" || scheme == "blob" {
            decisionHandler(isMainFrame ? .cancel : .allow)
            return
        }
        decisionHandler(.cancel)
        if role == .main, navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
            engine?.handleNavigationLink(url)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        engine?.navigationDidFail(role: role, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        engine?.navigationDidFail(role: role, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        engine?.webContentProcessDidTerminate(role: role)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if role == .main, let url = navigationAction.request.url {
            engine?.handleNavigationLink(url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo, completionHandler: @escaping @MainActor (UIContextMenuConfiguration?) -> Void) {
        completionHandler(nil)
    }
}
