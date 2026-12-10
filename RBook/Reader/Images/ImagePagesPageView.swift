import UIKit

final class ImagePagesPageView: UIView {
    private(set) var pageIndex: Int = -1
    private(set) var loadedLongSide = 0
    private(set) var loadedIsNatural = false
    private(set) var loadedTreatmentKey = ""
    private(set) var sourceRect = ImagePagesGeometry.unitRect
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var spinnerWork: DispatchWorkItem?
    private var flashView: UIView?
    private var failureView: UIImageView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isOpaque = false
        imageView.contentMode = .scaleToFill
        imageView.isAccessibilityElement = false
        addSubview(imageView)
        spinner.hidesWhenStopped = true
        addSubview(spinner)
        isAccessibilityElement = true
        accessibilityTraits = [.image]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func prepare(page: Int, pageCount: Int, source: CGRect, style: ImagePagesStyle) {
        if page != pageIndex {
            pageIndex = page
            imageView.image = nil
            loadedLongSide = 0
            loadedIsNatural = false
            loadedTreatmentKey = ""
            removeFlash()
            removeFailure()
            accessibilityLabel = String(localized: "Page \(page + 1) of \(pageCount)")
        }
        if sourceRect != source {
            sourceRect = source
            setNeedsLayout()
        }
        applyStyle(style)
        updateSpinner()
    }

    func setOutline(_ color: UIColor?, width: CGFloat) {
        if let color {
            layer.borderColor = color.cgColor
            layer.borderWidth = width
        } else if layer.borderWidth != 0 {
            layer.borderWidth = 0
        }
    }

    func applyStyle(_ style: ImagePagesStyle) {
        backgroundColor = imageView.image == nil ? style.placeholderColor : .clear
        alpha = style.pageAlpha
        spinner.color = style.spinnerColor
        placeholderColor = style.placeholderColor
    }

    private var placeholderColor: UIColor = .clear

    func setImage(_ entry: ImagePagesCacheEntry, allowDowngrade: Bool = false) {
        let isUpgrade = entry.treatmentKey != loadedTreatmentKey || entry.longSide > loadedLongSide || (entry.isNatural && !loadedIsNatural) || imageView.image == nil
        let isDowngrade = allowDowngrade && entry.treatmentKey == loadedTreatmentKey && entry.longSide < loadedLongSide
        guard isUpgrade || isDowngrade else { return }
        let wasEmpty = imageView.image == nil
        imageView.image = UIImage(cgImage: entry.image)
        loadedLongSide = entry.longSide
        loadedIsNatural = entry.isNatural
        loadedTreatmentKey = entry.treatmentKey
        backgroundColor = .clear
        removeFailure()
        updateSpinner()
        if wasEmpty && window != nil && !UIAccessibility.isReduceMotionEnabled {
            imageView.alpha = 0
            UIView.animate(withDuration: 0.16, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.imageView.alpha = 1
            }
        } else {
            imageView.alpha = 1
        }
    }

    var hasImage: Bool { imageView.image != nil }

    func isOversized(for needed: Int) -> Bool {
        hasImage && !loadedIsNatural && loadedLongSide > 3280 && loadedLongSide > needed * 2
    }

    func isSharp(for needed: Int, treatmentKey: String) -> Bool {
        guard hasImage, loadedTreatmentKey == treatmentKey else { return false }
        return loadedIsNatural || CGFloat(loadedLongSide) >= CGFloat(needed) * 0.92
    }

    func clear() {
        pageIndex = -1
        imageView.image = nil
        loadedLongSide = 0
        loadedIsNatural = false
        loadedTreatmentKey = ""
        spinnerWork?.cancel()
        spinner.stopAnimating()
        removeFlash()
        removeFailure()
        layer.borderWidth = 0
        backgroundColor = placeholderColor
    }

    func showFailure() {
        spinnerWork?.cancel()
        spinner.stopAnimating()
        guard failureView == nil, imageView.image == nil else { return }
        let config = UIImage.SymbolConfiguration(pointSize: 34, weight: .regular)
        let view = UIImageView(image: UIImage(systemName: "exclamationmark.triangle", withConfiguration: config))
        view.tintColor = spinner.color
        view.contentMode = .center
        view.isAccessibilityElement = false
        addSubview(view)
        failureView = view
        if pageIndex >= 0 {
            accessibilityLabel = String(localized: "Page \(pageIndex + 1) could not be displayed")
        }
        setNeedsLayout()
    }

    private func removeFailure() {
        failureView?.removeFromSuperview()
        failureView = nil
    }

    private func updateSpinner() {
        spinnerWork?.cancel()
        if imageView.image != nil || pageIndex < 0 || failureView != nil {
            spinner.stopAnimating()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.imageView.image == nil, self.pageIndex >= 0 else { return }
            self.spinner.startAnimating()
        }
        spinnerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        let sw = max(sourceRect.width, 0.01)
        let sh = max(sourceRect.height, 0.01)
        let fullW = size.width / sw
        let fullH = size.height / sh
        imageView.frame = CGRect(x: -sourceRect.minX * fullW, y: -sourceRect.minY * fullH, width: fullW, height: fullH)
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        failureView?.frame = bounds
        flashView?.frame = bounds
    }

    func flash(color: UIColor) {
        removeFlash()
        let view = UIView(frame: bounds)
        view.isUserInteractionEnabled = false
        view.backgroundColor = color.withAlphaComponent(0.22)
        view.layer.borderColor = color.withAlphaComponent(0.85).cgColor
        view.layer.borderWidth = 3
        view.alpha = 0
        addSubview(view)
        flashView = view
        UIView.animateKeyframes(withDuration: 1.1, delay: 0, options: [.allowUserInteraction]) {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.2) { view.alpha = 1 }
            UIView.addKeyframe(withRelativeStartTime: 0.45, relativeDuration: 0.55) { view.alpha = 0 }
        } completion: { [weak self, weak view] _ in
            guard let self, let view, self.flashView === view else { return }
            view.removeFromSuperview()
            self.flashView = nil
        }
    }

    private func removeFlash() {
        flashView?.layer.removeAllAnimations()
        flashView?.removeFromSuperview()
        flashView = nil
    }
}
