import SwiftUI
import UIKit
import SafariServices
import LocalAuthentication

struct ShellSafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

struct ShellDictionaryView: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ uiViewController: UIReferenceLibraryViewController, context: Context) {}
}

struct ShellReadingPencilGestures: UIViewRepresentable {
    let isEnabled: Bool
    let onGesture: (UIPencilPreferredAction) -> Void

    func makeUIView(context: Context) -> ShellPencilGestureView {
        let view = ShellPencilGestureView()
        view.onGesture = onGesture
        view.setGesturesEnabled(isEnabled)
        return view
    }

    func updateUIView(_ uiView: ShellPencilGestureView, context: Context) {
        uiView.onGesture = onGesture
        uiView.setGesturesEnabled(isEnabled)
    }
}

final class ShellPencilGestureView: UIView, UIPencilInteractionDelegate {
    var onGesture: ((UIPencilPreferredAction) -> Void)?
    private lazy var pencilInteraction = UIPencilInteraction(delegate: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .clear
        pencilInteraction.isEnabled = false
        addInteraction(pencilInteraction)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }

    func setGesturesEnabled(_ enabled: Bool) {
        if pencilInteraction.isEnabled != enabled {
            pencilInteraction.isEnabled = enabled
        }
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        onGesture?(UIPencilInteraction.preferredTapAction)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        onGesture?(UIPencilInteraction.preferredSqueezeAction)
    }
}

struct ShellWindowSceneReader: UIViewRepresentable {
    let onChange: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> ShellSceneProbeView {
        let view = ShellSceneProbeView()
        view.onChange = onChange
        return view
    }

    func updateUIView(_ uiView: ShellSceneProbeView, context: Context) {
        uiView.onChange = onChange
    }
}

final class ShellSceneProbeView: UIView {
    var onChange: ((UIWindowScene?) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let scene = window?.windowScene
        let callback = onChange
        DispatchQueue.main.async {
            callback?(scene)
        }
    }
}

enum ShellSharePresenter {
    static func present(items: [Any], scene: UIWindowScene?, sourceRect: CGRect?) {
        guard let window = scene?.keyWindow ?? scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first,
              let root = window.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = window
            if let sourceRect, sourceRect.width.isFinite, sourceRect.height.isFinite, window.bounds.intersects(sourceRect) {
                popover.sourceRect = sourceRect
                popover.permittedArrowDirections = .any
            } else {
                popover.sourceRect = CGRect(x: window.bounds.maxX - 72, y: window.safeAreaInsets.top + 48, width: 1, height: 1)
                popover.permittedArrowDirections = .up
            }
        }
        top.present(controller, animated: true)
    }
}

nonisolated enum ShellAuthenticator {
    static func authenticate(reason: String) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let context = LAContext()
            context.localizedCancelTitle = String(localized: "Cancel")
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                continuation.resume(returning: true)
                return
            }
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

struct ShellEngineContainer: View, Equatable {
    let generation: Int
    let content: AnyView

    var body: some View {
        content
    }

    nonisolated static func == (lhs: ShellEngineContainer, rhs: ShellEngineContainer) -> Bool {
        lhs.generation == rhs.generation
    }
}
