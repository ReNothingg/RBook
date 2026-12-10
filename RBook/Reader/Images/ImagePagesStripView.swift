import UIKit
import SwiftUI

final class ImagePagesStripView: UIView, UIScrollViewDelegate, ImagePagesModeView {
    private let session: ImagePagesSession
    private let scroller = UIScrollView()
    private let container = UIView()
    private var frames: [CGRect] = []
    private var totalHeight: CGFloat = 0
    private var active: [Int: ImagePagesPageView] = [:]
    private var pool: [ImagePagesPageView] = []
    private var canvasHost: ImagePagesCanvasHost!
    private var lastSize: CGSize = .zero
    private var isAdjusting = false
    private var pendingAnchor: (page: Int, offset: Double)?
    private var isAnimatingScroll = false
    private var needsGeometryRefresh = false
    private var lastTiledRange: ClosedRange<Int>?

    init(session: ImagePagesSession) {
        self.session = session
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = .clear
        scroller.delegate = self
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.showsHorizontalScrollIndicator = false
        scroller.showsVerticalScrollIndicator = true
        scroller.alwaysBounceVertical = true
        scroller.minimumZoomScale = 1
        scroller.maximumZoomScale = 6
        scroller.bouncesZoom = true
        scroller.decelerationRate = .normal
        scroller.backgroundColor = .clear
        container.backgroundColor = .clear
        scroller.addSubview(container)
        addSubview(scroller)
        canvasHost = ImagePagesCanvasHost(markup: session.markup, scrollView: scroller, container: container)
        pendingAnchor = (session.page, session.offset)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroller.frame = bounds
        if bounds.size != lastSize, bounds.width > 1, bounds.height > 1 {
            let anchor = pendingAnchor ?? currentAnchor()
            lastSize = bounds.size
            relayout(anchor: anchor)
            pendingAnchor = nil
        }
    }

    private var zoom: CGFloat { scroller.zoomScale }

    private func gap(between upper: Int, and lower: Int) -> CGFloat {
        let geometry = session.geometry
        if geometry.displayAspect(upper) > 2.2 && geometry.displayAspect(lower) > 2.2 { return 0 }
        return 8
    }

    private func computeFrames() {
        let width = bounds.width
        let height = bounds.height
        let geometry = session.geometry
        let fitPage = session.appearance.fixed.zoomMode == .fitPage
        var result: [CGRect] = []
        result.reserveCapacity(session.pageCount)
        var y: CGFloat = 0
        for i in 0..<session.pageCount {
            let aspect = geometry.displayAspect(i)
            var w = width
            if fitPage {
                w = min(width, height / aspect)
            }
            w = max(w.rounded(), 1)
            let h = max((w * aspect).rounded(), 1)
            if i > 0 { y += gap(between: i - 1, and: i) }
            result.append(CGRect(x: ((width - w) / 2).rounded(), y: y, width: w, height: h))
            y += h
        }
        frames = result
        totalHeight = max(y, 1)
    }

    private func pageIndex(atContainerY y: CGFloat) -> Int {
        guard !frames.isEmpty else { return 0 }
        var lo = 0
        var hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].maxY <= y {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private func visibleContainerRect() -> CGRect {
        let z = max(zoom, 0.01)
        let b = scroller.bounds
        return CGRect(x: b.minX / z, y: b.minY / z, width: b.width / z, height: b.height / z)
    }

    private func currentAnchor() -> (page: Int, offset: Double) {
        guard !frames.isEmpty else { return (session.page, session.offset) }
        let top = visibleContainerRect().minY + 0.5
        let page = pageIndex(atContainerY: top)
        let frame = frames[page]
        let offset = frame.height > 0 ? Double(min(max((top - frame.minY) / frame.height, 0), 1)) : 0
        return (page, offset)
    }

    private func relayout(anchor: (page: Int, offset: Double)) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        isAnimatingScroll = false
        needsGeometryRefresh = false
        isAdjusting = true
        let previousZoom = zoom
        let horizontalFraction: CGFloat = scroller.contentSize.width > scroller.bounds.width ? (scroller.contentOffset.x + scroller.bounds.width / 2) / max(scroller.contentSize.width, 1) : 0.5
        if scroller.zoomScale != 1 { scroller.zoomScale = 1 }
        computeFrames()
        container.transform = .identity
        container.frame = CGRect(x: 0, y: 0, width: bounds.width, height: totalHeight)
        scroller.contentSize = container.frame.size
        if previousZoom != 1 {
            scroller.zoomScale = min(max(previousZoom, scroller.minimumZoomScale), scroller.maximumZoomScale)
        }
        updateInsets()
        for (page, view) in active where page < frames.count {
            view.frame = frames[page]
        }
        applyAnchor(anchor, horizontalFraction: horizontalFraction)
        isAdjusting = false
        lastTiledRange = nil
        tile()
        settle()
    }

    private func updateInsets() {
        let contentH = scroller.contentSize.height
        let contentW = scroller.contentSize.width
        let insetY = max(0, (bounds.height - contentH) / 2).rounded()
        let insetX = max(0, (bounds.width - contentW) / 2).rounded()
        let inset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if scroller.contentInset != inset { scroller.contentInset = inset }
    }

    private var maxOffsetY: CGFloat {
        max(-scroller.contentInset.top, scroller.contentSize.height + scroller.contentInset.bottom - scroller.bounds.height)
    }

    private var maxOffsetX: CGFloat {
        max(-scroller.contentInset.left, scroller.contentSize.width + scroller.contentInset.right - scroller.bounds.width)
    }

    private func applyAnchor(_ anchor: (page: Int, offset: Double), horizontalFraction: CGFloat) {
        guard !frames.isEmpty else { return }
        let page = min(max(anchor.page, 0), frames.count - 1)
        let frame = frames[page]
        let y = (frame.minY + frame.height * CGFloat(min(max(anchor.offset, 0), 1))) * zoom
        let x = horizontalFraction * scroller.contentSize.width - scroller.bounds.width / 2
        scroller.contentOffset = CGPoint(x: min(max(x, -scroller.contentInset.left), maxOffsetX), y: min(max(y, -scroller.contentInset.top), maxOffsetY))
    }

    private func tile() {
        guard !frames.isEmpty else { return }
        let visible = visibleContainerRect()
        let first = pageIndex(atContainerY: visible.minY)
        var last = first
        while last + 1 < frames.count && frames[last + 1].minY < visible.maxY { last += 1 }
        let lower = max(0, first - 1)
        let upper = min(frames.count - 1, last + 1)
        var needed = Set(lower...upper)
        needed.formUnion(first...last)
        for (page, view) in active where !needed.contains(page) {
            view.clear()
            view.removeFromSuperview()
            if pool.count < 8 { pool.append(view) }
            active[page] = nil
        }
        let style = session.style
        let geometry = session.geometry
        var placements: [ImagePagesCanvasPlacement] = []
        for page in needed.sorted() {
            let view: ImagePagesPageView
            if let existing = active[page] {
                view = existing
            } else {
                view = pool.popLast() ?? ImagePagesPageView(frame: .zero)
                container.addSubview(view)
                active[page] = view
            }
            if view.frame != frames[page] { view.frame = frames[page] }
            view.prepare(page: page, pageCount: session.pageCount, source: geometry.sourceRect(page), style: style)
            view.setOutline(geometry.displayAspect(page) <= 2.2 ? style.separatorColor : nil, width: 1 / max(session.screenScale, 1))
            let isVisible = page >= first && page <= last
            session.loadImage(into: view, displaySize: CGSize(width: frames[page].width * zoom, height: frames[page].height * zoom), priority: isVisible ? .visible : .prefetch)
            placements.append(ImagePagesCanvasPlacement(page: page, displayFrame: frames[page], source: geometry.sourceRect(page)))
        }
        canvasHost.update(placements)
    }

    private func settle() {
        guard !frames.isEmpty else {
            session.reportStrip(page: 0, offset: 0, displayPage: 0, progression: 1)
            return
        }
        let visible = visibleContainerRect()
        let first = pageIndex(atContainerY: visible.minY)
        var last = first
        while last + 1 < frames.count && frames[last + 1].minY < visible.maxY { last += 1 }
        var keep = Set(max(0, first - 2)...min(frames.count - 1, last + 3))
        keep.formUnion(active.keys)
        session.retain(pages: keep)
        for page in [last + 1, last + 2, last + 3, first - 1, first - 2] where page >= 0 && page < frames.count && active[page] == nil {
            session.prefetch(page: page, displaySize: frames[page].size)
        }
        report()
    }

    private func report() {
        guard !frames.isEmpty else { return }
        let anchor = currentAnchor()
        let visible = visibleContainerRect()
        let probe = visible.minY + visible.height * 0.4
        var displayPage = pageIndex(atContainerY: probe)
        let first = pageIndex(atContainerY: visible.minY)
        var last = first
        while last + 1 < frames.count && frames[last + 1].minY < visible.maxY { last += 1 }
        let maxY = maxOffsetY
        let minY = -scroller.contentInset.top
        let y = scroller.contentOffset.y
        let progression: Double
        if maxY - minY <= 1 {
            progression = 1
        } else {
            progression = Double(min(max((y - minY) / (maxY - minY), 0), 1))
        }
        if y >= maxY - 2 { displayPage = last }
        session.reportStrip(page: anchor.page, offset: anchor.offset, displayPage: displayPage, progression: progression)
    }

    func show(page: Int, offset: Double, animated: Bool) {
        guard !frames.isEmpty else {
            pendingAnchor = (page, offset)
            return
        }
        let clamped = min(max(page, 0), frames.count - 1)
        let frame = frames[clamped]
        let y = (frame.minY + frame.height * CGFloat(min(max(offset, 0), 1))) * zoom
        let target = CGPoint(x: scroller.contentOffset.x, y: min(max(y, -scroller.contentInset.top), maxOffsetY))
        let shouldAnimate = animated && session.appearance.pageAnimation && window != nil && !UIAccessibility.isReduceMotionEnabled && abs(target.y - scroller.contentOffset.y) > 0.5 && abs(target.y - scroller.contentOffset.y) < scroller.bounds.height * 3
        scroll(to: target, animated: shouldAnimate)
    }

    func show(progression: Double) {
        guard !frames.isEmpty else {
            let count = max(session.pageCount, 1)
            let exact = min(max(progression, 0), 1) * Double(count)
            let page = min(Int(exact), count - 1)
            pendingAnchor = (page, min(max(exact - Double(page), 0), 1))
            return
        }
        let p = CGFloat(progression.isFinite ? min(max(progression, 0), 1) : 0)
        let minY = -scroller.contentInset.top
        let y = minY + (maxOffsetY - minY) * p
        scroll(to: CGPoint(x: scroller.contentOffset.x, y: y), animated: false)
    }

    func step(forward: Bool, animated: Bool) {
        guard !frames.isEmpty else { return }
        let step = scroller.bounds.height * 0.88
        let minY = -scroller.contentInset.top
        let current = scroller.contentOffset.y
        let y = forward ? min(maxOffsetY, current + step) : max(minY, current - step)
        guard abs(y - current) > 0.5 else { return }
        let shouldAnimate = animated && session.appearance.pageAnimation && window != nil && !UIAccessibility.isReduceMotionEnabled
        scroll(to: CGPoint(x: scroller.contentOffset.x, y: y), animated: shouldAnimate)
    }

    private func scroll(to target: CGPoint, animated: Bool) {
        if animated {
            isAnimatingScroll = true
            scroller.setContentOffset(target, animated: true)
            return
        }
        isAnimatingScroll = false
        scroller.setContentOffset(target, animated: false)
        if needsGeometryRefresh {
            refreshGeometry()
        }
        tile()
        settle()
    }

    func geometryDidChange() {
        guard !frames.isEmpty, bounds.width > 1, bounds.height > 1 else { return }
        if bounds.size != lastSize {
            relayout(anchor: currentAnchor())
        } else if isAnimatingScroll || scroller.isZooming || scroller.isZoomBouncing {
            needsGeometryRefresh = true
        } else {
            refreshGeometry()
        }
    }

    private func refreshGeometry() {
        needsGeometryRefresh = false
        let anchor = currentAnchor()
        isAdjusting = true
        computeFrames()
        let z = zoom
        container.bounds = CGRect(x: 0, y: 0, width: bounds.width, height: totalHeight)
        container.center = CGPoint(x: bounds.width * z / 2, y: totalHeight * z / 2)
        scroller.contentSize = CGSize(width: bounds.width * z, height: totalHeight * z)
        updateInsets()
        for (page, view) in active where page < frames.count {
            view.frame = frames[page]
        }
        let page = min(max(anchor.page, 0), frames.count - 1)
        let frame = frames[page]
        let y = (frame.minY + frame.height * CGFloat(anchor.offset)) * z
        let clampedY = min(max(y, -scroller.contentInset.top), maxOffsetY)
        if abs(clampedY - scroller.contentOffset.y) > 0.5 {
            scroller.contentOffset = CGPoint(x: scroller.contentOffset.x, y: clampedY)
        }
        isAdjusting = false
        lastTiledRange = nil
        tile()
        report()
    }

    func styleDidChange() {
        let style = session.style
        for (page, view) in active {
            view.applyStyle(style)
            view.setOutline(session.geometry.displayAspect(page) <= 2.2 ? style.separatorColor : nil, width: 1 / max(session.screenScale, 1))
            session.loadImage(into: view, displaySize: CGSize(width: frames[page].width * zoom, height: frames[page].height * zoom), priority: .visible)
        }
    }

    func settingsDidChange() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        relayout(anchor: frames.isEmpty ? (session.page, session.offset) : currentAnchor())
    }

    func markupDidChange() {
        session.markup.touchPolicy.apply(to: scroller)
        tile()
    }

    func handleDoubleTap(at point: CGPoint) {
        if scroller.zoomScale > 1.01 {
            scroller.setZoomScale(1, animated: true)
        } else {
            let location = container.convert(point, from: self)
            let target: CGFloat = min(2.5, scroller.maximumZoomScale)
            let size = CGSize(width: scroller.bounds.width / target, height: scroller.bounds.height / target)
            scroller.zoom(to: CGRect(x: location.x - size.width / 2, y: location.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, !self.scroller.isZooming, !self.scroller.isZoomBouncing else { return }
            self.zoomSettled()
        }
    }

    private func zoomSettled() {
        if needsGeometryRefresh {
            refreshGeometry()
        }
        updateInsets()
        canvasHost.zoomDidEnd()
        tile()
        settle()
    }

    func flash(page: Int) {
        active[page]?.flash(color: UIColor(RBTheme.accent))
    }

    func isPageVisible(_ page: Int) -> Bool {
        guard page >= 0, page < frames.count else { return false }
        let visible = visibleContainerRect()
        return frames[page].intersects(visible)
    }

    func haltMomentum() {
        guard !frames.isEmpty, scroller.isDecelerating, !scroller.isTracking, !scroller.isZooming, !scroller.isZoomBouncing else { return }
        let x = min(max(scroller.contentOffset.x, -scroller.contentInset.left), maxOffsetX)
        let y = min(max(scroller.contentOffset.y, -scroller.contentInset.top), maxOffsetY)
        isAnimatingScroll = false
        scroller.setContentOffset(CGPoint(x: x, y: y), animated: false)
        settle()
    }

    func teardown() {
        canvasHost.detachAll()
        for view in active.values { view.clear() }
        active.removeAll()
        pool.removeAll()
        scroller.delegate = nil
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        container
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !isAdjusting else { return }
        updateInsets()
        canvasHost.zoomDidChange()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard !isAdjusting else { return }
        zoomSettled()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard !isAdjusting, !frames.isEmpty else { return }
        if !scroller.isZooming && !scroller.isZoomBouncing {
            canvasHost.scrollViewDidScroll()
        }
        tileIfNeeded()
        report()
    }

    private func tileIfNeeded() {
        let visible = visibleContainerRect()
        let first = pageIndex(atContainerY: visible.minY)
        var last = first
        while last + 1 < frames.count && frames[last + 1].minY < visible.maxY { last += 1 }
        let range = first...last
        if range != lastTiledRange {
            lastTiledRange = range
            tile()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        settle()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { settle() }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isAnimatingScroll = false
        if needsGeometryRefresh && !scroller.isZooming && !scroller.isZoomBouncing {
            refreshGeometry()
        }
        tile()
        settle()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isAnimatingScroll = false
        if needsGeometryRefresh && !scroller.isZooming && !scroller.isZoomBouncing {
            refreshGeometry()
        }
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) {
        settle()
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        switch direction {
        case .down, .next:
            step(forward: true, animated: false)
        case .up, .previous:
            step(forward: false, animated: false)
        default:
            return false
        }
        UIAccessibility.post(notification: .pageScrolled, argument: session.accessibilityPositionText)
        return true
    }
}
