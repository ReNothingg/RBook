import UIKit

final class ImagePagesSpreadView: UIScrollView, UIScrollViewDelegate {
    private let session: ImagePagesSession
    let content = UIView()
    private(set) var spreadIndex = -1
    private(set) var pages: [Int] = []
    private var pageViews: [ImagePagesPageView] = []
    private var pageFrames: [CGRect] = []
    private var canvasHost: ImagePagesCanvasHost!
    private var lastLayoutSize: CGSize = .zero
    private var layoutVersion = -1
    private var isLayingOut = false
    private var baseContentSize: CGSize = .zero
    private var laidOutPages: [Int] = []
    private var laidOutSources: [CGRect] = []
    var isCurrent = false

    init(session: ImagePagesSession) {
        self.session = session
        super.init(frame: .zero)
        delegate = self
        backgroundColor = .clear
        showsVerticalScrollIndicator = true
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .normal
        bouncesZoom = true
        alwaysBounceVertical = false
        alwaysBounceHorizontal = false
        scrollsToTop = false
        minimumZoomScale = 1
        maximumZoomScale = 6
        content.backgroundColor = .clear
        addSubview(content)
        canvasHost = ImagePagesCanvasHost(markup: session.markup, scrollView: self, container: content)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var currentPages: [Int] { pages }

    func configure(spreadIndex: Int, pages displayPages: [Int]) {
        self.spreadIndex = spreadIndex
        guard displayPages != pages else { return }
        canvasHost.detachAll()
        pages = displayPages
        while pageViews.count < pages.count {
            let view = ImagePagesPageView(frame: .zero)
            content.addSubview(view)
            pageViews.append(view)
        }
        while pageViews.count > pages.count {
            let view = pageViews.removeLast()
            view.clear()
            view.removeFromSuperview()
        }
        for view in pageViews { view.clear() }
        layoutVersion = -1
        setNeedsLayout()
        layoutIfNeeded()
    }

    func recycle() {
        canvasHost.detachAll()
        spreadIndex = -1
        pages = []
        for view in pageViews { view.clear() }
        pageFrames.removeAll()
        lastLayoutSize = .zero
        layoutVersion = -1
        baseContentSize = .zero
        laidOutPages = []
        laidOutSources = []
        if zoomScale != 1 {
            isLayingOut = true
            zoomScale = 1
            isLayingOut = false
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isLayingOut else { return }
        let structural = bounds.size != lastLayoutSize || laidOutPages != pages
        if structural || (layoutVersion != session.layoutStamp && !isZooming && !isZoomBouncing) {
            layoutPages()
        }
        centerContent()
    }

    func invalidateLayout() {
        layoutVersion = -1
        setNeedsLayout()
    }

    private func clampedOffset(_ point: CGPoint) -> CGPoint {
        let minX = -contentInset.left
        let minY = -contentInset.top
        let maxX = max(minX, contentSize.width + contentInset.right - bounds.width)
        let maxY = max(minY, contentSize.height + contentInset.bottom - bounds.height)
        return CGPoint(x: min(max(point.x, minX), maxX), y: min(max(point.y, minY), maxY))
    }

    private func layoutPages() {
        let size = bounds.size
        guard size.width > 1, size.height > 1, !pages.isEmpty, pageViews.count == pages.count else { return }
        isLayingOut = true
        defer { isLayingOut = false }
        let boundsChanged = size != lastLayoutSize
        lastLayoutSize = size
        layoutVersion = session.layoutStamp
        let geometry = session.geometry
        let style = session.style
        let sources = pages.map { geometry.sourceRect($0) }
        let widths = pages.map { 1 / geometry.displayAspect($0) }
        let totalWidth = max(widths.reduce(0, +), 0.01)
        let scale: CGFloat
        switch session.appearance.fixed.zoomMode {
        case .fitPage:
            scale = min(size.width / totalWidth, size.height)
        case .fitWidth:
            scale = size.width / totalWidth
        }
        let base = CGSize(width: max((totalWidth * scale).rounded(), 1), height: max(scale.rounded(), 1))
        for (i, page) in pages.enumerated() {
            pageViews[i].prepare(page: page, pageCount: session.pageCount, source: sources[i], style: style)
        }
        let isFresh = laidOutPages != pages
        guard isFresh || boundsChanged || base != baseContentSize || sources != laidOutSources else {
            return
        }
        let previousZoom = zoomScale
        var anchor: CGPoint?
        if !isFresh, contentSize.width > 0, contentSize.height > 0 {
            anchor = CGPoint(x: (contentOffset.x + bounds.width / 2) / contentSize.width, y: (contentOffset.y + bounds.height / 2) / contentSize.height)
        }
        if zoomScale != 1 { zoomScale = 1 }
        content.transform = .identity
        content.frame = CGRect(origin: .zero, size: base)
        var x: CGFloat = 0
        pageFrames = []
        for i in pages.indices {
            let w = i == pages.count - 1 ? base.width - x : (widths[i] * scale).rounded()
            let frame = CGRect(x: x, y: 0, width: max(w, 1), height: base.height)
            pageFrames.append(frame)
            pageViews[i].frame = frame
            x += w
        }
        contentSize = base
        baseContentSize = base
        laidOutPages = pages
        laidOutSources = sources
        if !isFresh && !boundsChanged && previousZoom > 1.001 {
            zoomScale = min(previousZoom, maximumZoomScale)
        }
        centerContent()
        if let anchor {
            contentOffset = clampedOffset(CGPoint(x: anchor.x * contentSize.width - bounds.width / 2, y: anchor.y * contentSize.height - bounds.height / 2))
        } else {
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
        }
        updateCanvases()
        requestImages(priority: isCurrent ? .visible : .prefetch)
    }

    private func centerContent() {
        let size = bounds.size
        let insetX = max(0, (size.width - contentSize.width) / 2).rounded()
        let insetY = max(0, (size.height - contentSize.height) / 2).rounded()
        let inset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if contentInset != inset {
            contentInset = inset
        }
    }

    func applyStyle() {
        let style = session.style
        for view in pageViews { view.applyStyle(style) }
        requestImages(priority: isCurrent ? .visible : .prefetch)
    }

    func requestImages(priority: ImagePagesRequestPriority) {
        let zoom = zoomScale
        for (i, view) in pageViews.enumerated() where i < pageFrames.count {
            let display = CGSize(width: pageFrames[i].width * zoom, height: pageFrames[i].height * zoom)
            session.loadImage(into: view, displaySize: display, priority: priority)
        }
    }

    func updateCanvases() {
        var items: [(page: Int, displayFrame: CGRect, source: CGRect)] = []
        for (i, page) in pages.enumerated() where i < pageFrames.count {
            items.append((page, pageFrames[i], session.geometry.sourceRect(page)))
        }
        if items.count > 1 {
            canvasHost.update([ImagePagesCanvasPlacement(spread: items)])
        } else {
            canvasHost.update(items.map { ImagePagesCanvasPlacement(page: $0.page, displayFrame: $0.displayFrame, source: $0.source) })
        }
    }

    func applyTouchPolicy(_ policy: ImagePagesTouchPolicy) {
        policy.apply(to: self)
    }

    func pageView(for page: Int) -> ImagePagesPageView? {
        pageViews.first { $0.pageIndex == page }
    }

    var isZoomedIn: Bool { zoomScale > 1.01 }

    func resetZoom(animated: Bool) {
        guard zoomScale != 1 else { return }
        setZoomScale(1, animated: animated)
        if !animated {
            centerContent()
            canvasHost.zoomDidEnd()
        }
    }

    func toggleZoom(at point: CGPoint) {
        if zoomScale > 1.01 {
            setZoomScale(1, animated: true)
        } else {
            let location = content.convert(point, from: self)
            let target: CGFloat = min(2.5, maximumZoomScale)
            let size = CGSize(width: bounds.width / target, height: bounds.height / target)
            let rect = CGRect(x: location.x - size.width / 2, y: location.y - size.height / 2, width: size.width, height: size.height)
            zoom(to: rect, animated: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !self.isZooming, !self.isZoomBouncing else { return }
            self.centerContent()
            self.canvasHost.zoomDidEnd()
            self.requestImages(priority: .visible)
        }
    }

    func haltMomentum() {
        guard isDecelerating, !isTracking, !isZooming, !isZoomBouncing else { return }
        setContentOffset(clampedOffset(contentOffset), animated: false)
    }

    func scrollToEdge(end: Bool) {
        let target = CGPoint(x: contentOffset.x, y: end ? .greatestFiniteMagnitude : -.greatestFiniteMagnitude)
        contentOffset = clampedOffset(target)
    }

    func canScrollWithin(forward: Bool) -> Bool {
        let maxY = contentSize.height + contentInset.bottom - bounds.height
        if forward {
            return contentOffset.y < maxY - 4
        }
        return contentOffset.y > -contentInset.top + 4
    }

    func scrollWithin(forward: Bool, animated: Bool) {
        let step = bounds.height * 0.88
        let y = forward ? contentOffset.y + step : contentOffset.y - step
        setContentOffset(clampedOffset(CGPoint(x: contentOffset.x, y: y)), animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        content
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !isLayingOut else { return }
        centerContent()
        canvasHost.zoomDidChange()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard !isLayingOut else { return }
        if layoutVersion != session.layoutStamp {
            setNeedsLayout()
        }
        centerContent()
        canvasHost.zoomDidEnd()
        requestImages(priority: .visible)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isLayingOut else { return }
        canvasHost.scrollViewDidScroll()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        canvasHost.zoomDidEnd()
    }
}

struct ImagePagesTouchPolicy: Equatable {
    var twoFingerPan = false
    var excludePencil = false

    var allowedTouchTypes: [NSNumber] {
        var types: [UITouch.TouchType] = [.direct, .indirect, .indirectPointer]
        if !excludePencil { types.append(.pencil) }
        return types.map { NSNumber(value: $0.rawValue) }
    }

    func apply(to scrollView: UIScrollView) {
        let numbers = allowedTouchTypes
        let minimumTouches = twoFingerPan ? 2 : 1
        if scrollView.panGestureRecognizer.minimumNumberOfTouches != minimumTouches {
            scrollView.panGestureRecognizer.minimumNumberOfTouches = minimumTouches
        }
        if scrollView.panGestureRecognizer.allowedTouchTypes != numbers {
            scrollView.panGestureRecognizer.allowedTouchTypes = numbers
        }
        if let pinch = scrollView.pinchGestureRecognizer, pinch.allowedTouchTypes != numbers {
            pinch.allowedTouchTypes = numbers
        }
        if scrollView.delaysContentTouches == excludePencil {
            scrollView.delaysContentTouches = !excludePencil
        }
    }

    func apply(to recognizer: UIGestureRecognizer) {
        let numbers = allowedTouchTypes
        if recognizer.allowedTouchTypes != numbers {
            recognizer.allowedTouchTypes = numbers
        }
    }
}
