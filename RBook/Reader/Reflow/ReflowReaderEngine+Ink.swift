import UIKit
import PencilKit
import WebKit

extension ReflowReaderEngine {
    var inkStyle: UIUserInterfaceStyle {
        appearance.reflow.colorScheme.isDark ? .dark : .light
    }

    func installInk() {
        ink.install(in: container, page: webView, scrollView: webView.scrollView)
        ink.onMarkupChange = { [weak self] active, notifyHost in
            self?.inkMarkupDidChange(active, notifyHost: notifyHost)
        }
        ink.onInteractionChange = { [weak self] in
            self?.configureInkGestures()
        }
        ink.onNeedsSync = { [weak self] in
            self?.syncInk()
        }
        ink.onWillDraw = { [weak self] in
            self?.inkWillDraw()
        }
        configureInkGestures()
    }

    func setMarkupActive(_ active: Bool) {
        guard !isClosed else { return }
        ink.setMarkupActive(active)
        if isMarkupActive != ink.isMarkupActive { isMarkupActive = ink.isMarkupActive }
        configureInkGestures()
    }

    func inkMarkupDidChange(_ active: Bool, notifyHost: Bool) {
        if isMarkupActive != active { isMarkupActive = active }
        configureInkGestures()
        syncInk()
        if notifyHost { host?.readerMarkupStateDidChange(isActive: active) }
    }

    func configureInkGestures() {
        let highlights = appearance.pencil.pencilHighlightsText
        gestures.configure(pencilTaps: !ink.acceptsPencil && !highlights, fingerInk: ink.acceptsFingers)
    }

    var penConfig: [String: Any] {
        let p = appearance.pencil
        let ignore = p.drawsImmediately && !p.pencilHighlightsText
        return ["highlight": p.pencilHighlightsText, "hover": p.hoverPreview && !ignore, "ignore": ignore]
    }

    func applyInkAppearance() {
        ink.apply(pencil: appearance.pencil, inkStyle: inkStyle)
        configureInkGestures()
    }

    func syncInk() {
        let sv = webView.scrollView
        guard !isClosed, hasStarted, isLoaded, !inkSuspended, !document.chapters.isEmpty,
              viewportSize.width > 1, viewportSize.height > 1, !layoutKey.isEmpty,
              document.chapters.indices.contains(currentChapter) else {
            lastInkScroll = nil
            ink.update(placements: [], current: nil, in: sv)
            return
        }
        let hash = ink.keyHash(for: layoutKey)
        if isPagedMode {
            lastInkScroll = nil
            let count = max(1, chapterPageCount)
            let page = min(max(animationTargetPage ?? chapterPage, 0), count - 1)
            let width = pageWidth
            let height = max(1, sv.bounds.height.rounded())
            var placements: [ReflowInkPlacement] = []
            for p in [page, page - 1, page + 1] where p >= 0 && p < count {
                let frame = CGRect(x: nativeOffset(forPage: p), y: 0, width: width, height: height)
                placements.append(ReflowInkPlacement(
                    slot: ReflowInkSlot(keyHash: hash, chapter: currentChapter, page: p),
                    frame: frame,
                    contentSize: frame.size,
                    contentOffset: .zero))
            }
            var prefetch: [ReflowInkSlot] = []
            if page >= count - 2, let next = adjacentChapter(forward: true) {
                prefetch.append(ReflowInkSlot(keyHash: hash, chapter: next, page: 0))
            }
            if page <= 1, let previous = adjacentChapter(forward: false), let pages = pageCache.pages(key: layoutKey, chapter: previous), pages > 0 {
                prefetch.append(ReflowInkSlot(keyHash: hash, chapter: previous, page: pages - 1))
            }
            let current = ReflowInkSlot(keyHash: hash, chapter: currentChapter, page: page)
            ink.update(placements: placements, current: current, in: sv, prefetch: prefetch)
        } else {
            let placement = inkScrollPlacement(hash: hash)
            lastInkScroll = placement
            ink.update(placements: [placement], current: placement.slot, in: sv)
        }
    }

    func inkScrollPlacement(hash: String) -> ReflowInkPlacement {
        let sv = webView.scrollView
        let bounds = sv.bounds
        let width = max(1, bounds.width.rounded())
        let visibleHeight = max(1, bounds.height)
        let contentHeight = max(sv.contentSize.height, visibleHeight).rounded(.up)
        let step = max((visibleHeight * 0.5).rounded(), 64)
        let top = max(0, ((bounds.minY / step).rounded(.down) - 1) * step)
        var bottom = min(contentHeight, top + visibleHeight + step * 2)
        if bottom <= top { bottom = top + 1 }
        let frame = CGRect(x: 0, y: top, width: width, height: bottom - top)
        return ReflowInkPlacement(
            slot: ReflowInkSlot(keyHash: hash, chapter: currentChapter, page: ReflowInkSlot.scrollPage),
            frame: frame,
            contentSize: CGSize(width: width, height: contentHeight),
            contentOffset: CGPoint(x: 0, y: top))
    }

    func inkScrollDidChange() {
        guard !isPagedMode, isLoaded, !isClosed, !inkSuspended, !layoutKey.isEmpty else { return }
        let placement = inkScrollPlacement(hash: ink.keyHash(for: layoutKey))
        if let lastInkScroll, lastInkScroll == placement { return }
        syncInk()
    }

    func inkWillDraw() {
        guard !isPagedMode else { return }
        let sv = webView.scrollView
        if sv.isDecelerating {
            sv.setContentOffset(sv.contentOffset, animated: false)
        }
    }
}
