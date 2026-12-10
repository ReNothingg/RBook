import UIKit
import SwiftUI

@MainActor
protocol ImagePagesModeView: UIView {
    func show(page: Int, offset: Double, animated: Bool)
    func show(progression: Double)
    func step(forward: Bool, animated: Bool)
    func geometryDidChange()
    func styleDidChange()
    func settingsDidChange()
    func markupDidChange()
    func handleDoubleTap(at point: CGPoint)
    func flash(page: Int)
    func isPageVisible(_ page: Int) -> Bool
    func haltMomentum()
    func teardown()
}

final class ImagePagesPagedView: UIView, UIScrollViewDelegate, ImagePagesModeView {
    private let session: ImagePagesSession
    private let pager = UIScrollView()
    private let gap: CGFloat = 24
    private var spreads: [[Int]] = []
    private var spreadOfPage: [Int] = []
    private var active: [Int: ImagePagesSpreadView] = [:]
    private var pool: [ImagePagesSpreadView] = []
    private var currentSpread = 0
    private var lastSize: CGSize = .zero
    private var isAdjusting = false
    private var twoUp = false
    private var needsRebuild = false
    private var isAnimatingScroll = false
    private var touchPolicy = ImagePagesTouchPolicy()

    init(session: ImagePagesSession) {
        self.session = session
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = .clear
        pager.isPagingEnabled = true
        pager.showsHorizontalScrollIndicator = false
        pager.showsVerticalScrollIndicator = false
        pager.contentInsetAdjustmentBehavior = .never
        pager.alwaysBounceVertical = false
        pager.alwaysBounceHorizontal = true
        pager.isDirectionalLockEnabled = true
        pager.scrollsToTop = false
        pager.decelerationRate = .fast
        pager.backgroundColor = .clear
        pager.delegate = self
        addSubview(pager)
        isAccessibilityElement = false
        accessibilityTraits = [.causesPageTurn]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastSize {
            lastSize = bounds.size
            rebuild(keeping: session.page, force: true)
        }
    }

    private var pageWidth: CGFloat { bounds.width + gap }

    private func slot(for spread: Int) -> Int {
        session.isRightToLeft ? spreads.count - 1 - spread : spread
    }

    private func spreadIndex(forSlot slot: Int) -> Int {
        session.isRightToLeft ? spreads.count - 1 - slot : slot
    }

    private func displayOrder(_ pages: [Int]) -> [Int] {
        session.isRightToLeft ? pages.reversed() : pages
    }

    private func frame(forSpread spread: Int) -> CGRect {
        CGRect(x: CGFloat(slot(for: spread)) * pageWidth + gap / 2, y: 0, width: bounds.width, height: bounds.height)
    }

    private func rebuild(keeping page: Int, force: Bool, deferWhileBusy: Bool = true) {
        guard bounds.width > 1, bounds.height > 1 else { return }
        if !force && deferWhileBusy && (pager.isDragging || pager.isDecelerating || pager.isTracking || isAnimatingScroll) {
            needsRebuild = true
            for view in active.values { view.invalidateLayout() }
            return
        }
        needsRebuild = false
        isAnimatingScroll = false
        let fixed = session.appearance.fixed
        twoUp = fixed.twoPagesInLandscape && bounds.width > bounds.height && bounds.width >= 640
        let geometry = session.geometry
        let count = session.pageCount
        let wide = (0..<count).map { geometry.isWide($0) }
        let newSpreads = ImagePagesSpreads.make(pageCount: count, twoUp: twoUp, skipCover: fixed.skipCover, wide: wide)
        let spreadsChanged = newSpreads != spreads
        let target: Int
        if spreadsChanged || force {
            spreads = newSpreads
            spreadOfPage = Array(repeating: 0, count: count)
            for (s, pages) in spreads.enumerated() {
                for p in pages where p < count { spreadOfPage[p] = s }
            }
            var rekeyed: [Int: ImagePagesSpreadView] = [:]
            var lookup: [[Int]: Int] = [:]
            for (s, pages) in spreads.enumerated() { lookup[displayOrder(pages)] = s }
            for view in active.values {
                if let s = lookup[view.currentPages], rekeyed[s] == nil {
                    rekeyed[s] = view
                } else {
                    recycle(view)
                }
            }
            active = rekeyed
            target = spreads.isEmpty ? 0 : spreadOfPage[min(max(page, 0), count - 1)]
        } else {
            target = currentSpread
        }
        isAdjusting = true
        pager.frame = CGRect(x: -gap / 2, y: 0, width: pageWidth, height: bounds.height)
        pager.contentSize = CGSize(width: pageWidth * CGFloat(spreads.count), height: bounds.height)
        currentSpread = target
        pager.contentOffset = CGPoint(x: CGFloat(slot(for: target)) * pageWidth, y: 0)
        isAdjusting = false
        for view in active.values { view.invalidateLayout() }
        tile()
        settle()
    }

    private func dequeue() -> ImagePagesSpreadView {
        let view = pool.popLast() ?? ImagePagesSpreadView(session: session)
        view.applyTouchPolicy(touchPolicy)
        if view.superview !== pager { pager.addSubview(view) }
        return view
    }

    private func recycle(_ view: ImagePagesSpreadView) {
        view.recycle()
        view.isCurrent = false
        view.removeFromSuperview()
        if pool.count < 4 { pool.append(view) }
    }

    private func tile() {
        guard !spreads.isEmpty, pager.bounds.width > 0 else { return }
        let pw = pager.bounds.width
        let x = pager.contentOffset.x
        let firstSlot = max(0, Int((x / pw).rounded(.down)))
        let lastSlot = min(spreads.count - 1, max(firstSlot, Int(((x + pw - 1) / pw).rounded(.down))))
        var needed = Set<Int>()
        for slot in firstSlot...lastSlot {
            needed.insert(spreadIndex(forSlot: slot))
        }
        for s in (currentSpread - 1)...(currentSpread + 1) where s >= 0 && s < spreads.count {
            needed.insert(s)
        }
        for (s, view) in active where !needed.contains(s) {
            recycle(view)
            active[s] = nil
        }
        for s in needed.sorted() {
            let view = active[s] ?? dequeue()
            let frame = frame(forSpread: s)
            if view.frame != frame { view.frame = frame }
            view.isCurrent = s == currentSpread
            view.configure(spreadIndex: s, pages: displayOrder(spreads[s]))
            active[s] = view
        }
    }

    private func updateCurrentFlags() {
        for (s, view) in active { view.isCurrent = s == currentSpread }
    }

    private func settle() {
        guard !spreads.isEmpty else {
            session.reportPaged(pages: [])
            return
        }
        for (s, view) in active where s != currentSpread && view.isZoomedIn {
            view.resetZoom(animated: false)
        }
        updateCurrentFlags()
        active[currentSpread]?.requestImages(priority: .visible)
        prefetch()
        session.reportPaged(pages: spreads[currentSpread])
    }

    private func prefetch() {
        var keep = Set<Int>()
        let lower = max(0, currentSpread - 2)
        let upper = min(spreads.count - 1, currentSpread + 2)
        guard lower <= upper else { return }
        for s in lower...upper {
            for p in spreads[s] { keep.insert(p) }
        }
        session.retain(pages: keep)
        let order = [currentSpread + 1, currentSpread - 1, currentSpread + 2, currentSpread - 2]
        for s in order where s >= 0 && s < spreads.count {
            if let view = active[s] {
                view.requestImages(priority: .prefetch)
                continue
            }
            let pages = spreads[s]
            let widths = pages.map { 1 / session.geometry.displayAspect($0) }
            let total = max(widths.reduce(0, +), 0.01)
            let scale: CGFloat = session.appearance.fixed.zoomMode == .fitPage ? min(bounds.width / total, bounds.height) : bounds.width / total
            for (i, page) in pages.enumerated() {
                session.prefetch(page: page, displaySize: CGSize(width: widths[i] * scale, height: scale))
            }
        }
    }

    func show(page: Int, offset: Double, animated: Bool) {
        guard session.pageCount > 0 else { return }
        guard !spreads.isEmpty else {
            session.setPendingPosition(page: page, offset: 0)
            return
        }
        let clamped = min(max(page, 0), session.pageCount - 1)
        go(toSpread: spreadOfPage[clamped], animated: animated, alignEnd: false)
    }

    func show(progression: Double) {
        guard session.pageCount > 0 else { return }
        let p = min(max(progression, 0), 1)
        let page = Int((p * Double(session.pageCount - 1)).rounded())
        show(page: page, offset: 0, animated: false)
    }

    private func go(toSpread target: Int, animated: Bool, alignEnd: Bool) {
        guard target >= 0, target < spreads.count else { return }
        let offset = CGPoint(x: CGFloat(slot(for: target)) * pageWidth, y: 0)
        let distance = abs(target - currentSpread)
        let shouldAnimate = animated && session.appearance.pageAnimation && distance == 1 && window != nil && !UIAccessibility.isReduceMotionEnabled && pager.contentOffset != offset
        if shouldAnimate {
            tile()
            if let view = active[target] {
                view.resetZoom(animated: false)
                view.scrollToEdge(end: alignEnd)
            }
            isAnimatingScroll = true
            pager.setContentOffset(offset, animated: true)
            return
        }
        if target == currentSpread && pager.contentOffset == offset {
            if alignEnd { active[target]?.scrollToEdge(end: true) }
            settle()
            return
        }
        currentSpread = target
        isAdjusting = true
        pager.setContentOffset(offset, animated: false)
        isAdjusting = false
        tile()
        if let view = active[target] {
            view.resetZoom(animated: false)
            view.scrollToEdge(end: alignEnd)
        }
        settle()
    }

    func step(forward: Bool, animated: Bool) {
        guard !spreads.isEmpty else { return }
        if let view = active[currentSpread], view.contentSize.height > view.bounds.height + 8, view.canScrollWithin(forward: forward) {
            view.scrollWithin(forward: forward, animated: animated && session.appearance.pageAnimation)
            return
        }
        let target = currentSpread + (forward ? 1 : -1)
        guard target >= 0, target < spreads.count else { return }
        go(toSpread: target, animated: animated, alignEnd: !forward)
    }

    func geometryDidChange() {
        rebuild(keeping: session.page, force: false)
    }

    func styleDidChange() {
        for view in active.values { view.applyStyle() }
    }

    func settingsDidChange() {
        for view in active.values { recycle(view) }
        active.removeAll()
        spreads = []
        rebuild(keeping: session.page, force: true)
    }

    func markupDidChange() {
        touchPolicy = session.markup.touchPolicy
        touchPolicy.apply(to: pager)
        for view in active.values {
            view.applyTouchPolicy(touchPolicy)
            view.updateCanvases()
        }
        for view in pool { view.applyTouchPolicy(touchPolicy) }
    }

    func handleDoubleTap(at point: CGPoint) {
        guard let view = active[currentSpread] else { return }
        view.toggleZoom(at: convert(point, to: view))
    }

    func flash(page: Int) {
        for view in active.values {
            view.pageView(for: page)?.flash(color: UIColor(RBTheme.accent))
        }
    }

    func isPageVisible(_ page: Int) -> Bool {
        guard currentSpread >= 0, currentSpread < spreads.count else { return false }
        return spreads[currentSpread].contains(page)
    }

    func haltMomentum() {
        for view in active.values { view.haltMomentum() }
    }

    func teardown() {
        for view in active.values { view.recycle() }
        active.removeAll()
        pool.removeAll()
        pager.delegate = nil
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, !isAdjusting, !spreads.isEmpty else { return }
        let pw = pager.bounds.width
        guard pw > 0 else { return }
        let slot = min(max(Int((pager.contentOffset.x / pw).rounded()), 0), spreads.count - 1)
        let s = spreadIndex(forSlot: slot)
        if s != currentSpread {
            currentSpread = s
            updateCurrentFlags()
            session.reportPaged(pages: spreads[s])
        }
        tile()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pager else { return }
        didSettle()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === pager, !decelerate else { return }
        didSettle()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === pager else { return }
        isAnimatingScroll = false
        didSettle()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === pager else { return }
        isAnimatingScroll = false
    }

    private func didSettle() {
        if needsRebuild {
            rebuild(keeping: session.page, force: false, deferWhileBusy: false)
            return
        }
        tile()
        settle()
    }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let forward: Bool
        switch direction {
        case .left: forward = !session.isRightToLeft
        case .right: forward = session.isRightToLeft
        case .next, .down: forward = true
        case .previous, .up: forward = false
        @unknown default: return false
        }
        let before = currentSpread
        go(toSpread: currentSpread + (forward ? 1 : -1), animated: false, alignEnd: false)
        if before != currentSpread {
            UIAccessibility.post(notification: .pageScrolled, argument: session.accessibilityPositionText)
        }
        return before != currentSpread
    }
}
