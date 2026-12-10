import SwiftUI
import UIKit
import WebKit

extension ReflowReaderEngine {
    func go(to locator: ReaderLocator, animated: Bool) {
        guard !document.chapters.isEmpty else { return }
        let index = min(max(locator.index, 0), document.chapters.count - 1)
        let target: ReflowTarget
        if let t = locator.textOffset {
            target = .text(t)
        } else if locator.offset > 0 {
            target = .fraction(locator.offset)
        } else if locator.progression > 0, let fraction = fractionWithin(chapter: index, progression: locator.progression) {
            target = .fraction(fraction)
        } else {
            target = .fraction(0)
        }
        navigate(chapter: index, target: target, transition: animated ? .cover : .none)
    }

    func fractionWithin(chapter: Int, progression: Double) -> Double? {
        guard let lengths = textLengths, totalTextLength > 0, lengths.indices.contains(chapter), prefixLengths.indices.contains(chapter), lengths[chapter] > 0 else { return nil }
        let goal = min(max(progression, 0), 1) * Double(totalTextLength)
        let within = (goal - Double(prefixLengths[chapter])) / Double(lengths[chapter])
        guard within.isFinite, within > 0 else { return nil }
        return min(within, 1)
    }

    var isSettled: Bool { isLoaded && !isTransitioning }

    func go(toProgression progression: Double) {
        let count = document.chapters.count
        guard count > 0 else { return }
        let p = min(max(progression.isFinite ? progression : 0, 0), 1)
        if let lengths = textLengths, totalTextLength > 0 {
            let goal = p * Double(totalTextLength)
            var chapter = count - 1
            for c in 0..<count where Double(prefixLengths[c] + lengths[c]) > goal {
                chapter = c
                break
            }
            let within = goal - Double(prefixLengths[chapter])
            let length = max(1, lengths[chapter])
            let fraction = min(max(within / Double(length), 0), 1)
            if p >= 0.9999 {
                navigate(chapter: count - 1, target: .end, transition: .cover)
            } else {
                navigate(chapter: chapter, target: .fraction(fraction), transition: .cover)
            }
            return
        }
        let scaled = p * Double(count)
        let chapter = min(count - 1, Int(scaled.rounded(.down)))
        navigate(chapter: chapter, target: .fraction(scaled - Double(chapter)), transition: .cover)
    }

    func go(toPage pageNumber: Int) {
        let count = document.chapters.count
        guard count > 0 else { return }
        var remaining = max(0, pageNumber - 1)
        let density = pageDensity()
        for c in 0..<count {
            let pages = pageCount(for: c, density: density)
            if remaining < pages {
                navigate(chapter: c, target: .page(remaining), transition: .cover)
                return
            }
            remaining -= pages
        }
        navigate(chapter: count - 1, target: .end, transition: .cover)
    }

    func go(to entry: TOCEntry) {
        let target: ReflowTarget = entry.fragment.map { .fragment($0) } ?? .start
        navigate(chapter: entry.index, target: target, transition: .cover)
    }

    func nextPage(animated: Bool) {
        guard hasStarted, isLoaded, !isClosed else { return }
        let animate = animated && appearance.pageAnimation && !UIAccessibility.isReduceMotionEnabled
        if isPagedMode {
            let base = animationTargetPage ?? chapterPage
            let target = base + 1
            if target < chapterPageCount {
                turn(to: target, animated: animate, velocity: 0)
            } else if let next = adjacentChapter(forward: true) {
                loadChapter(next, target: .start, transition: animate ? .slide(forward: true) : .cover)
            }
        } else {
            scrollByScreen(forward: true, animated: animate)
        }
    }

    func previousPage(animated: Bool) {
        guard hasStarted, isLoaded, !isClosed else { return }
        let animate = animated && appearance.pageAnimation && !UIAccessibility.isReduceMotionEnabled
        if isPagedMode {
            let base = animationTargetPage ?? chapterPage
            let target = base - 1
            if target >= 0 {
                turn(to: target, animated: animate, velocity: 0)
            } else if let previous = adjacentChapter(forward: false) {
                loadChapter(previous, target: .end, transition: animate ? .slide(forward: false) : .cover)
            }
        } else {
            scrollByScreen(forward: false, animated: animate)
        }
    }

    func adjacentChapter(forward: Bool) -> Int? {
        let next = currentChapter + (forward ? 1 : -1)
        return document.chapters.indices.contains(next) ? next : nil
    }

    var pageWidth: CGFloat {
        max(1, webView.scrollView.bounds.width.rounded())
    }

    func nativeOffset(forPage page: Int) -> CGFloat {
        let w = pageWidth
        if !isRightToLeftLayout {
            return CGFloat(page) * w
        }
        let anchor = rtlAnchor ?? (chapterPage, webView.scrollView.contentOffset.x)
        return anchor.x + CGFloat(anchor.page - page) * w
    }

    func turn(to page: Int, animated: Bool, velocity: CGFloat) {
        let target = min(max(page, 0), chapterPageCount - 1)
        let sv = webView.scrollView
        if isRightToLeftLayout && rtlAnchor == nil && !isAnimatingPage {
            rtlAnchor = (chapterPage, sv.contentOffset.x)
        }
        let x = nativeOffset(forPage: target)
        chapterPage = target
        publishStatus()
        if animated {
            animatePaging(to: x, velocity: velocity, page: target)
        } else {
            cancelPageAnimation()
            sv.contentOffset = CGPoint(x: x, y: 0)
            if isRightToLeftLayout { rtlAnchor = (target, x) }
            syncPage(target)
        }
    }

    func animatePaging(to x: CGFloat, velocity: CGFloat, page: Int) {
        let sv = webView.scrollView
        let current = sv.layer.presentation()?.bounds.origin.x ?? sv.contentOffset.x
        if isAnimatingPage {
            sv.layer.removeAllAnimations()
            sv.contentOffset = CGPoint(x: current, y: 0)
        }
        let distance = abs(x - current)
        guard distance > 0.5 else {
            sv.contentOffset = CGPoint(x: x, y: 0)
            if isRightToLeftLayout { rtlAnchor = (page, x) }
            isAnimatingPage = false
            animationTargetPage = nil
            syncPage(page)
            return
        }
        isAnimatingPage = true
        animationTargetPage = page
        if isRightToLeftLayout { rtlAnchor = (page, x) }
        let springVelocity = min(abs(velocity) / max(distance, 1), 12)
        let duration = min(0.42, max(0.24, Double(distance / pageWidth) * 0.36))
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: springVelocity, options: [.allowUserInteraction, .curveEaseOut]) {
            sv.contentOffset = CGPoint(x: x, y: 0)
        } completion: { [weak self] finished in
            guard let self, finished, self.animationTargetPage == page else { return }
            self.isAnimatingPage = false
            self.animationTargetPage = nil
            self.syncPage(page)
        }
    }

    func cancelPageAnimation() {
        guard isAnimatingPage else { return }
        let sv = webView.scrollView
        let current = sv.layer.presentation()?.bounds.origin.x ?? sv.contentOffset.x
        sv.layer.removeAllAnimations()
        sv.contentOffset = CGPoint(x: current, y: sv.contentOffset.y)
        isAnimatingPage = false
        if let target = animationTargetPage {
            animationTargetPage = nil
            sv.contentOffset = CGPoint(x: nativeOffset(forPage: target), y: 0)
            syncPage(target)
        }
    }

    func syncPage(_ page: Int) {
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            guard let st = await self.js("return RB.setPage(p)", ["p": page]) else { return }
            guard generation == self.loadGeneration, self.chapterPage == page, !self.isAnimatingPage else { return }
            self.applyState(st)
        }
    }

    func pagePanShouldBegin(_ pan: UIPanGestureRecognizer) -> Bool {
        guard isPagedMode, isLoaded, !isTransitioning, !hasSelection, !isClosed, chapterPageCount >= 1 else { return false }
        let v = pan.velocity(in: webView)
        return abs(v.x) > abs(v.y) * 1.15 && abs(v.x) > 30
    }

    func handlePagePan(_ g: UIPanGestureRecognizer) {
        let sv = webView.scrollView
        let w = pageWidth
        switch g.state {
        case .began:
            if isAnimatingPage {
                let current = sv.layer.presentation()?.bounds.origin.x ?? sv.contentOffset.x
                sv.layer.removeAllAnimations()
                sv.contentOffset = CGPoint(x: current, y: 0)
                isAnimatingPage = false
                if let target = animationTargetPage { chapterPage = target }
                animationTargetPage = nil
            } else if isRightToLeftLayout {
                rtlAnchor = (chapterPage, sv.contentOffset.x)
            }
            isPanning = true
            panStartOffset = sv.contentOffset.x
            panStartPage = chapterPage
        case .changed:
            let dx = g.translation(in: webView).x
            var x = panStartOffset - dx
            let a = nativeOffset(forPage: 0)
            let b = nativeOffset(forPage: chapterPageCount - 1)
            let minX = min(a, b), maxX = max(a, b)
            if x < minX {
                x = minX - rubberBand(minX - x, w)
            } else if x > maxX {
                x = maxX + rubberBand(x - maxX, w)
            }
            sv.contentOffset = CGPoint(x: x, y: 0)
        case .ended, .cancelled, .failed:
            isPanning = false
            let dir: CGFloat = isRightToLeftLayout ? -1 : 1
            let x = sv.contentOffset.x
            let pf = CGFloat(chapterPage) + (x - nativeOffset(forPage: chapterPage)) / (dir * w)
            let vx = g.state == .ended ? g.velocity(in: webView).x : 0
            let vf = -vx * dir / w
            var target: Int
            if vf > 0.3 {
                target = Int(floor(pf + 0.001)) + 1
            } else if vf < -0.3 {
                target = Int(ceil(pf - 0.001)) - 1
            } else {
                target = Int(pf.rounded())
            }
            target = min(max(target, panStartPage - 1), panStartPage + 1)
            let animateChapter = appearance.pageAnimation && !UIAccessibility.isReduceMotionEnabled
            if target >= chapterPageCount {
                if let next = adjacentChapter(forward: true) {
                    let restore = nativeOffset(forPage: chapterPageCount - 1)
                    loadChapter(next, target: .start, transition: animateChapter ? .slide(forward: true) : .cover, shift: restore - x)
                    sv.contentOffset = CGPoint(x: restore, y: 0)
                    return
                }
                target = chapterPageCount - 1
            } else if target < 0 {
                if let previous = adjacentChapter(forward: false) {
                    let restore = nativeOffset(forPage: 0)
                    loadChapter(previous, target: .end, transition: animateChapter ? .slide(forward: false) : .cover, shift: restore - x)
                    sv.contentOffset = CGPoint(x: restore, y: 0)
                    return
                }
                target = 0
            }
            let destination = nativeOffset(forPage: target)
            chapterPage = target
            publishStatus()
            animatePaging(to: destination, velocity: abs(vx), page: target)
        default:
            break
        }
    }

    private func rubberBand(_ distance: CGFloat, _ dimension: CGFloat) -> CGFloat {
        let c: CGFloat = 0.55
        return (1 - 1 / (distance * c / max(dimension, 1) + 1)) * dimension
    }

    func scrollByScreen(forward: Bool, animated: Bool) {
        let sv = webView.scrollView
        let h = sv.bounds.height
        let maxY = max(0, sv.contentSize.height - h)
        let overlap = CGFloat(min(80, max(24, appearance.reflow.fontSize * appearance.reflow.lineHeight)))
        let step = max(80, h - overlap)
        if forward {
            if sv.contentOffset.y >= maxY - 2 {
                if let next = adjacentChapter(forward: true) {
                    loadChapter(next, target: .start, transition: animated ? .slideVertical(forward: true) : .cover)
                }
                return
            }
            sv.setContentOffset(CGPoint(x: 0, y: min(maxY, sv.contentOffset.y + step)), animated: animated)
        } else {
            if sv.contentOffset.y <= 2 {
                if let previous = adjacentChapter(forward: false) {
                    loadChapter(previous, target: .end, transition: animated ? .slideVertical(forward: false) : .cover)
                }
                return
            }
            sv.setContentOffset(CGPoint(x: 0, y: max(0, sv.contentOffset.y - step)), animated: animated)
        }
        scheduleScrollStateUpdate(delay: animated ? 0.4 : 0.05)
    }

    func contentOffsetDidChange() {
        guard isLoaded, !isClosed, !isTransitioning else { return }
        if isPagedMode {
            guard !isPanning, !isAnimatingPage else { return }
            scheduleSnapCheck()
        } else {
            let sv = webView.scrollView
            let h = max(1, sv.bounds.height)
            let contentHeight = sv.contentSize.height
            let pages = max(1, Int(((contentHeight - 2) / h).rounded(.up)))
            let y = sv.contentOffset.y
            let page = (y + h >= contentHeight - 2) ? pages - 1 : min(pages - 1, max(0, Int(((y + 2) / h).rounded(.down))))
            if page != chapterPage || pages != chapterPageCount {
                chapterPage = page
                chapterPageCount = pages
                publishStatus()
            }
            updatePullIndicator()
            inkScrollDidChange()
            scheduleScrollStateUpdate(delay: 0.25)
        }
    }

    func scheduleScrollStateUpdate(delay: Double) {
        scrollStateTask?.cancel()
        let generation = loadGeneration
        scrollStateTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.isLoaded, generation == self.loadGeneration else { return }
            if let st = await self.js("return RB.syncScroll()"), generation == self.loadGeneration {
                self.applyState(st)
            }
        }
    }

    func wheelShouldBegin() -> Bool {
        isPagedMode && isLoaded && !isTransitioning && !isClosed && !isPanning
    }

    func handleWheel(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            guard !wheelTurnHandled else { return }
            let t = g.translation(in: webView)
            let horizontal = abs(t.x) > abs(t.y)
            let delta = horizontal ? t.x : t.y
            guard abs(delta) >= 1 else { return }
            wheelTurnHandled = true
            var forward = delta < 0
            if horizontal && isRightToLeftLayout { forward.toggle() }
            if forward { nextPage(animated: true) } else { previousPage(animated: true) }
        default:
            wheelTurnHandled = false
        }
    }

    func scheduleSnapCheck() {
        snapTask?.cancel()
        snapTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self else { return }
            self.snapIfNeeded()
        }
    }

    private func snapIfNeeded() {
        guard isPagedMode, isLoaded, !isPanning, !isAnimatingPage, !isTransitioning, !relayoutCoverActive else { return }
        let sv = webView.scrollView
        var offset = sv.contentOffset
        var changed = false
        if abs(offset.y) > 0.5 {
            offset.y = 0
            changed = true
        }
        if !isRightToLeftLayout {
            let w = pageWidth
            let expected = nativeOffset(forPage: chapterPage)
            if abs(offset.x - expected) > 1 {
                let nearest = min(max(Int((offset.x / w).rounded()), 0), chapterPageCount - 1)
                offset.x = CGFloat(nearest) * w
                changed = true
                if nearest != chapterPage {
                    chapterPage = nearest
                    publishStatus()
                }
                sv.contentOffset = offset
                syncPage(nearest)
                return
            }
        }
        if changed { sv.contentOffset = offset }
    }

    func handleScrollViewPan(_ g: UIPanGestureRecognizer) {
        guard !isPagedMode, isLoaded, !isTransitioning else { return }
        switch g.state {
        case .changed:
            updatePullIndicator()
        case .ended, .cancelled:
            let armed = pullArmed
            pullArmed = 0
            updatePullIndicator(force: true)
            if armed > 0, let next = adjacentChapter(forward: true) {
                loadChapter(next, target: .start, transition: .slideVertical(forward: true))
            } else if armed < 0, let previous = adjacentChapter(forward: false) {
                loadChapter(previous, target: .end, transition: .slideVertical(forward: false))
            }
        default:
            break
        }
    }

    func updatePullIndicator(force: Bool = false) {
        guard !isPagedMode else {
            if pullIndicator.alpha > 0 { pullIndicator.alpha = 0 }
            return
        }
        let sv = webView.scrollView
        let h = sv.bounds.height
        let maxY = max(0, sv.contentSize.height - h)
        let threshold: CGFloat = 76
        var state = 0
        if sv.isDragging && !force {
            if sv.contentOffset.y - maxY > threshold, adjacentChapter(forward: true) != nil {
                state = 1
            } else if sv.contentOffset.y < -threshold, adjacentChapter(forward: false) != nil {
                state = -1
            }
        }
        if state != pullArmed {
            pullArmed = state
            if state != 0 {
                pullIndicator.configure(forward: state > 0)
                layoutPullIndicator()
                UISelectionFeedbackGenerator().selectionChanged()
            }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.pullIndicator.alpha = state == 0 ? 0 : 1
            }
        }
    }

    func layoutPullIndicator() {
        let size = pullIndicator.intrinsicContentSize
        let bounds = container.bounds
        let y: CGFloat
        if pullIndicator.isForward {
            y = bounds.height - container.safeAreaInsets.bottom - size.height - 24
        } else {
            y = container.safeAreaInsets.top + 24
        }
        pullIndicator.frame = CGRect(x: (bounds.width - size.width) / 2, y: y, width: size.width, height: size.height)
    }

    func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard isLoaded else { return false }
        switch direction {
        case .left, .next:
            if isPagedMode && isRightToLeftLayout { previousPage(animated: false) } else { nextPage(animated: false) }
        case .right, .previous:
            if isPagedMode && isRightToLeftLayout { nextPage(animated: false) } else { previousPage(animated: false) }
        case .up:
            nextPage(animated: false)
        case .down:
            previousPage(animated: false)
        @unknown default:
            return false
        }
        let pageText = String(localized: "Page \(status.pageNumber) of \(status.pageCount)")
        UIAccessibility.post(notification: .pageScrolled, argument: pageText)
        return true
    }
}
