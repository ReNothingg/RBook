import SwiftUI
import UIKit

final class ReflowPullIndicator: UIView {
    private let effectView = UIVisualEffectView(effect: UIGlassEffect())
    private let icon = UIImageView()
    private let label = UILabel()
    private(set) var isForward = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        effectView.clipsToBounds = true
        addSubview(effectView)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .label
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)
        label.font = UIFont.preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        effectView.contentView.addSubview(icon)
        effectView.contentView.addSubview(label)
        configure(forward: true)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(forward: Bool) {
        isForward = forward
        icon.image = UIImage(systemName: forward ? "arrow.down.to.line" : "arrow.up.to.line")
        label.text = forward ? String(localized: "Release for Next Chapter") : String(localized: "Release for Previous Chapter")
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize {
        let text = label.intrinsicContentSize
        return CGSize(width: ceil(text.width) + 22 + 8 + 36, height: max(40, ceil(text.height) + 18))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        effectView.frame = bounds
        effectView.layer.cornerRadius = bounds.height / 2
        let h = bounds.height
        icon.frame = CGRect(x: 18, y: (h - 20) / 2, width: 20, height: 20)
        let textSize = label.intrinsicContentSize
        label.frame = CGRect(x: 18 + 20 + 8, y: (h - textSize.height) / 2, width: bounds.width - 18 - 20 - 8 - 16, height: textSize.height)
    }
}

struct ReflowFootnoteView: View {
    let text: String
    let onOpen: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                Text(text)
                    .font(.system(.body, design: .serif))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize)
            if let onOpen {
                HStack {
                    Spacer(minLength: 0)
                    Button(action: onOpen) {
                        Label("Go to Note", systemImage: "arrow.turn.down.right")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.glass)
                    .hoverEffect(.highlight)
                    .accessibilityHint(Text("Opens the note in the book"))
                }
            }
        }
        .padding(20)
        .accessibilityElement(children: .contain)
    }
}

final class ReflowImageViewerController: UIViewController, UIScrollViewDelegate {
    private let image: UIImage
    private let imageTitle: String?
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let closeButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private var chromeHidden = false
    private var dismissPan: UIPanGestureRecognizer?
    var onDisappear: (() -> Void)?

    init(image: UIImage, title: String?) {
        self.image = image
        self.imageTitle = title
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var prefersStatusBarHidden: Bool { chromeHidden }
    override var prefersHomeIndicatorAutoHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scrollView.delegate = self
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.decelerationRate = .fast
        scrollView.bouncesZoom = true
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 6
        view.addSubview(scrollView)
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.accessibilityLabel = imageTitle ?? String(localized: "Illustration")
        scrollView.addSubview(imageView)

        var close = UIButton.Configuration.glass()
        close.image = UIImage(systemName: "xmark")
        close.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        close.cornerStyle = .capsule
        closeButton.configuration = close
        closeButton.accessibilityLabel = String(localized: "Close")
        closeButton.isPointerInteractionEnabled = true
        closeButton.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .primaryActionTriggered)
        view.addSubview(closeButton)

        var share = UIButton.Configuration.glass()
        share.image = UIImage(systemName: "square.and.arrow.up")
        share.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        share.cornerStyle = .capsule
        shareButton.configuration = share
        shareButton.accessibilityLabel = String(localized: "Share")
        shareButton.isPointerInteractionEnabled = true
        shareButton.addAction(UIAction { [weak self] _ in self?.shareImage() }, for: .primaryActionTriggered)
        view.addSubview(shareButton)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        pan.delegate = self
        view.addGestureRecognizer(pan)
        dismissPan = pan
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scrollView.frame = view.bounds
        if scrollView.zoomScale <= 1.001 {
            imageView.frame = fittedFrame(in: view.bounds.size)
            scrollView.contentSize = view.bounds.size
        }
        centerImage()
        let safe = view.safeAreaInsets
        let size: CGFloat = 48
        closeButton.frame = CGRect(x: view.bounds.width - safe.right - 20 - size, y: safe.top + 16, width: size, height: size)
        shareButton.frame = CGRect(x: closeButton.frame.minX - 12 - size, y: safe.top + 16, width: size, height: size)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentingViewController == nil || isBeingDismissed {
            onDisappear?()
            onDisappear = nil
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(title: String(localized: "Close"), action: #selector(closeFromKeyboard), input: UIKeyCommand.inputEscape)
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    override func accessibilityPerformEscape() -> Bool {
        dismiss(animated: true)
        return true
    }

    @objc private func closeFromKeyboard() {
        dismiss(animated: true)
    }

    private func fittedFrame(in bounds: CGSize) -> CGRect {
        let size = image.size
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return CGRect(origin: .zero, size: bounds) }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        return CGRect(x: 0, y: 0, width: w, height: h)
    }

    private func centerImage() {
        let bounds = scrollView.bounds.size
        var frame = imageView.frame
        frame.origin.x = frame.width < bounds.width ? (bounds.width - frame.width) / 2 : 0
        frame.origin.y = frame.height < bounds.height ? (bounds.height - frame.height) / 2 : 0
        imageView.frame = frame
        scrollView.contentSize = CGSize(width: max(frame.width, bounds.width), height: max(frame.height, bounds.height))
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerImage()
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1, animated: true)
        } else {
            let point = g.location(in: imageView)
            let scale: CGFloat = 3
            let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    @objc private func handleSingleTap(_ g: UITapGestureRecognizer) {
        chromeHidden.toggle()
        UIView.animate(withDuration: 0.2) {
            self.closeButton.alpha = self.chromeHidden ? 0 : 1
            self.shareButton.alpha = self.chromeHidden ? 0 : 1
            self.setNeedsStatusBarAppearanceUpdate()
        }
    }

    @objc private func handleDismissPan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: view)
        switch g.state {
        case .changed:
            let progress = min(1, abs(t.y) / max(1, view.bounds.height * 0.5))
            scrollView.transform = CGAffineTransform(translationX: t.x * 0.4, y: t.y).scaledBy(x: 1 - progress * 0.15, y: 1 - progress * 0.15)
            view.backgroundColor = UIColor.systemBackground.withAlphaComponent(1 - progress * 0.8)
        case .ended, .cancelled:
            let v = g.velocity(in: view).y
            if abs(t.y) > 120 || abs(v) > 900 {
                dismiss(animated: true)
            } else {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                    self.scrollView.transform = .identity
                    self.view.backgroundColor = .systemBackground
                }
            }
        default:
            break
        }
    }

    private func shareImage() {
        let activity = UIActivityViewController(activityItems: [image], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = shareButton
        activity.popoverPresentationController?.sourceRect = shareButton.bounds
        present(activity, animated: true)
    }
}

extension ReflowImageViewerController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan, let pan = dismissPan else { return true }
        guard scrollView.zoomScale <= 1.01 else { return false }
        let v = pan.velocity(in: view)
        return abs(v.y) > abs(v.x)
    }
}
