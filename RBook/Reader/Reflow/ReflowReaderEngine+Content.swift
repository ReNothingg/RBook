import SwiftUI
import UIKit
import WebKit
import ImageIO

extension ReflowReaderEngine {
    func handleNativeTap(at point: CGPoint) {
        guard isLoaded, !isTransitioning, !isClosed else {
            deliverTap(point)
            return
        }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            guard let hit = await self.js("return RB.tapAt(x, y)", ["x": Double(point.x), "y": Double(point.y)]), generation == self.loadGeneration else {
                self.deliverTap(point)
                return
            }
            switch hit["type"] as? String ?? "tap" {
            case "tap":
                self.deliverTap(point)
            case "image":
                self.handleImage(hit)
            case "annotation":
                self.handleAnnotationTap(hit)
            case "link":
                let href = hit["href"] as? String ?? ""
                try? await Task.sleep(for: .milliseconds(350))
                if let last = self.lastLinkEvent, last.href == href, Date().timeIntervalSince(last.time) < 1.2 { return }
                self.handleLink(hit)
            default:
                break
            }
        }
    }

    func deliverTap(_ point: CGPoint) {
        let p = webView.convert(point, to: container)
        host?.readerDidTap(at: p, in: container.bounds.size)
    }

    func handleNavigationLink(_ url: URL) {
        if let last = lastLinkEvent, Date().timeIntervalSince(last.time) < 1.0, last.href == url.absoluteString { return }
        handleLink(["href": url.absoluteString, "noteref": false])
    }

    func handleLink(_ info: [String: Any]) {
        guard let href = info["href"] as? String, !href.isEmpty, let url = URL(string: href) else { return }
        lastLinkEvent = (href, Date())
        let scheme = url.scheme?.lowercased() ?? ""
        let rect = toContainer(Self.rect(info["rect"]))
        guard scheme == ReflowResourceLoader.scheme else {
            if ["http", "https", "mailto", "tel", "sms", "maps", "facetime"].contains(scheme) {
                host?.readerDidRequestOpenURL(url)
            }
            return
        }
        let path = ReflowResourceLoader.path(from: url)
        let fragment = url.fragment(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 }
        let isNoteRef = info["noteref"] as? Bool ?? false
        if let note = info["note"] as? String, !note.isEmpty, let fragment {
            showFootnote(note, sourceRect: rect) { [weak self] in
                self?.navigate(chapter: self?.currentChapter ?? 0, target: .fragment(fragment), transition: .cover)
            }
            return
        }
        guard let chapter = chapterIndex(forPath: path) else {
            let mime = document.resources.mimeType(at: path)
            if mime.hasPrefix("image/") {
                handleImage(["src": href, "rect": info["rect"] ?? NSNull()])
            }
            return
        }
        if chapter == currentChapter {
            if let fragment {
                navigate(chapter: chapter, target: .fragment(fragment), transition: .none)
            }
            return
        }
        if isNoteRef, let fragment {
            let provider = document
            Task { [weak self] in
                let note = await Self.footnoteText(document: provider, chapter: chapter, fragment: fragment)
                guard let self else { return }
                if let note {
                    self.showFootnote(note, sourceRect: rect) { [weak self] in
                        self?.navigate(chapter: chapter, target: .fragment(fragment), transition: .cover)
                    }
                } else {
                    self.navigate(chapter: chapter, target: .fragment(fragment), transition: .cover)
                }
            }
            return
        }
        navigate(chapter: chapter, target: fragment.map { .fragment($0) } ?? .start, transition: .cover)
    }

    @concurrent nonisolated static func footnoteText(document: ReflowableDocument, chapter: Int, fragment: String) async -> String? {
        guard let data = document.chapterHTML(chapter) else { return nil }
        return ReflowTextExtractor.fragmentText(in: data, id: fragment)
    }

    func showFootnote(_ text: String, sourceRect: CGRect?, onOpen: (() -> Void)?) {
        guard let presenter = presentingController() else { return }
        let width = min(460, max(260, container.bounds.width - 48))
        let font = UIFont.preferredFont(forTextStyle: .body)
        let textHeight = (text as NSString).boundingRect(
            with: CGSize(width: width - 40, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: UIFont(descriptor: font.fontDescriptor.withDesign(.serif) ?? font.fontDescriptor, size: font.pointSize)],
            context: nil).height
        let height = min(min(520, container.bounds.height * 0.6), max(110, ceil(textHeight) + 48 + (onOpen == nil ? 0 : 58)))
        var dismissAndOpen: (() -> Void)?
        let hosting = UIHostingController(rootView: ReflowFootnoteView(text: text, onOpen: nil))
        if let onOpen {
            dismissAndOpen = { [weak hosting] in
                if let hosting, hosting.presentingViewController != nil {
                    hosting.dismiss(animated: true) { onOpen() }
                } else {
                    onOpen()
                }
            }
        }
        hosting.rootView = ReflowFootnoteView(text: text, onOpen: dismissAndOpen)
        hosting.modalPresentationStyle = .popover
        hosting.preferredContentSize = CGSize(width: width, height: height)
        hosting.view.backgroundColor = .clear
        hosting.overrideUserInterfaceStyle = pageScheme.isDark ? .dark : .light
        if let popover = hosting.popoverPresentationController {
            popover.sourceView = container
            popover.sourceRect = sourceRect ?? CGRect(x: container.bounds.midX, y: container.bounds.midY, width: 1, height: 1)
            popover.permittedArrowDirections = [.up, .down]
            popover.delegate = ReflowPopoverAdaptivity.shared
        }
        presenter.present(hosting, animated: true)
    }

    func presentingController() -> UIViewController? {
        var responder: UIResponder? = container
        var found: UIViewController?
        while let r = responder {
            if let vc = r as? UIViewController {
                found = vc
                break
            }
            responder = r.next
        }
        if found == nil { found = container.window?.rootViewController }
        guard var top = found else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    func handleImage(_ info: [String: Any]) {
        let src = info["src"] as? String ?? ""
        let rectInWeb = Self.rect(info["rect"])
        let title = (info["alt"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let resources = document.resources
        Task { [weak self] in
            var image: UIImage?
            if let url = URL(string: src), url.scheme?.lowercased() == ReflowResourceLoader.scheme {
                let path = ReflowResourceLoader.path(from: url)
                if let cg = await Self.decodeImage(resources: resources, path: path) {
                    image = UIImage(cgImage: cg.image)
                }
            } else if src.hasPrefix("data:"), let comma = src.firstIndex(of: ",") {
                let meta = src[..<comma]
                let payload = String(src[src.index(after: comma)...])
                let data = meta.contains(";base64") ? Data(base64Encoded: payload, options: .ignoreUnknownCharacters) : payload.removingPercentEncoding.map { Data($0.utf8) }
                if let data { image = UIImage(data: data) }
            }
            guard let self, !self.isClosed else { return }
            if image == nil, let rectInWeb, rectInWeb.width > 4, rectInWeb.height > 4 {
                let config = WKSnapshotConfiguration()
                config.rect = rectInWeb
                config.afterScreenUpdates = false
                image = try? await self.webView.takeSnapshot(configuration: config)
            }
            guard let image else { return }
            self.presentImageViewer(image, title: title, sourceRect: self.toContainer(rectInWeb))
        }
    }

    nonisolated struct DecodedImage: @unchecked Sendable {
        let image: CGImage
    }

    @concurrent nonisolated static func decodeImage(resources: any ResourceProvider, path: String) async -> DecodedImage? {
        var data = resources.data(at: path)
        if data == nil { data = resources.data(at: ZipPath.normalize(path)) }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return DecodedImage(image: image)
    }

    func presentImageViewer(_ image: UIImage, title: String?, sourceRect: CGRect?) {
        guard let presenter = presentingController() else { return }
        let viewer = ReflowImageViewerController(image: image, title: title)
        viewer.overrideUserInterfaceStyle = pageScheme.isDark ? .dark : .light
        if let sourceRect, sourceRect.width > 8, sourceRect.height > 8, !UIAccessibility.isReduceMotionEnabled {
            let source = UIImageView(image: image)
            source.contentMode = .scaleAspectFit
            source.frame = sourceRect
            source.alpha = 0.011
            source.isUserInteractionEnabled = false
            container.addSubview(source)
            viewer.preferredTransition = .zoom { _ in source }
            viewer.onDisappear = { [weak source] in source?.removeFromSuperview() }
        } else {
            viewer.modalTransitionStyle = .crossDissolve
        }
        viewer.modalPresentationStyle = .fullScreen
        presenter.present(viewer, animated: true)
    }

    func handleAnnotationTap(_ info: [String: Any]) {
        guard let idString = info["id"] as? String, let id = UUID(uuidString: idString) else { return }
        host?.readerDidSelectAnnotation(id, sourceRect: toContainer(Self.rect(info["rect"])))
    }

    func handlePenHighlight(_ info: [String: Any]) {
        guard let s = Self.int(info["start"]), let e = Self.int(info["end"]), e > s else { return }
        let raw = info["text"] as? String ?? ""
        let text = ReflowTextFolding.singleLine(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            jsFireAndForget("return RB.clearPen()")
            return
        }
        let color = appearance.pencil.defaultHighlightColor
        let rect = toContainer(Self.rect(info["rect"]))
        let annotation = Annotation(
            anchor: TextAnchor(index: currentChapter, start: s, end: e, rects: rect.map { [$0] }),
            text: text,
            color: color,
            style: .highlight,
            progression: progression(chapter: currentChapter, offset: s, domTotal: chapterTextTotal))
        lastAnnotationColor = color
        if let x = Self.double(info["x"]), let y = Self.double(info["y"]) {
            let point = webView.convert(CGPoint(x: x, y: y), to: container)
            UICanvasFeedbackGenerator(view: container).pathCompleted(at: point)
        }
        host?.readerDidCreateAnnotation(annotation)
        refreshAnnotationsFromHost()
    }

    func performTextAction(_ action: TextAction) {
        guard isLoaded else { return }
        let generation = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            guard let info = await self.js("return RB.selectionInfo()"), generation == self.loadGeneration,
                  (info["ok"] as? Bool) == true,
                  let s = Self.int(info["start"]), let e = Self.int(info["end"]) else { return }
            let text = info["text"] as? String ?? ""
            let rect = self.toContainer(Self.rect(info["rect"]))
            let rects = (info["rects"] as? [Any])?.compactMap { Self.rect($0) }.compactMap { self.toContainer($0) }
            let anchor = TextAnchor(index: self.currentChapter, start: s, end: max(s, e), rects: rects?.isEmpty == false ? rects : nil)
            let selection = TextSelection(
                text: text,
                anchor: anchor,
                progression: self.progression(chapter: self.currentChapter, offset: s, domTotal: self.chapterTextTotal),
                rectInView: rect)
            var createsAnnotation = false
            switch action {
            case .highlight(let color, _):
                self.lastAnnotationColor = color
                createsAnnotation = true
            case .addNote:
                createsAnnotation = true
            default:
                break
            }
            if createsAnnotation {
                _ = await self.js("return RB.clearSelection()")
                self.hasSelection = false
            }
            self.host?.readerDidRequest(action, for: selection)
            if createsAnnotation {
                self.refreshAnnotationsFromHost()
            }
        }
    }

    func refreshAnnotationsFromHost() {
        guard let host else { return }
        latestAnnotations = host.annotations
        pushAnnotations()
    }

    func annotationsDidChange(_ annotations: [Annotation]) {
        latestAnnotations = annotations
        pushAnnotations()
    }

    func pushAnnotations() {
        guard isLoaded else { return }
        let payload = annotationPayload(latestAnnotations, chapter: currentChapter)
        jsFireAndForget("return RB.setAnnotations(list)", ["list": payload])
    }

    func annotationPayload(_ list: [Annotation], chapter: Int) -> [[String: Any]] {
        list.compactMap { a in
            guard a.anchor.index == chapter, a.anchor.end > a.anchor.start else { return nil }
            let style: String
            switch a.style {
            case .highlight: style = "hl"
            case .underline: style = "ul"
            case .strikethrough: style = "st"
            }
            return ["id": a.id.uuidString, "s": a.anchor.start, "e": a.anchor.end, "c": a.color.rawValue, "st": style, "n": a.hasNote, "hex": a.color.hex]
        }
    }

    func reveal(_ annotation: Annotation) {
        let anchor = annotation.anchor
        navigate(chapter: anchor.index, target: .flash(start: anchor.start, end: max(anchor.start, anchor.end)), transition: .cover)
    }

    func search(_ query: String) async -> [ReaderSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSearch()
            return []
        }
        searchQuery = trimmed
        if isLoaded {
            jsFireAndForget("return RB.highlightSearch(q)", ["q": trimmed])
        }
        let hits = await Self.runSearch(store: textStore, query: trimmed)
        if Task.isCancelled { return [] }
        if textLengths == nil {
            let lengths = await Self.computeLengths(textStore, detectLanguage: false)
            applyLengths(lengths)
        }
        var results: [ReaderSearchResult] = []
        results.reserveCapacity(hits.count)
        for (i, hit) in hits.enumerated() {
            let length = textLengths?[hit.chapter] ?? max(1, hit.offset)
            let fraction = length > 0 ? Double(hit.offset) / Double(length) : 0
            let progression = progression(chapter: hit.chapter, offset: hit.offset, domTotal: nil, fraction: fraction)
            let locator = ReaderLocator(index: hit.chapter, offset: fraction, textOffset: hit.offset, progression: progression)
            let page = estimatedGlobalPage(chapter: hit.chapter, fraction: fraction)
            results.append(ReaderSearchResult(
                id: i,
                locator: locator,
                matchIndex: hit.matchIndex,
                snippetBefore: hit.before,
                match: hit.match,
                snippetAfter: hit.after,
                sectionTitle: chapterTitle(chapter: hit.chapter, offset: hit.offset, useLiveOffsets: false),
                pageLabel: String(page)))
        }
        return results
    }

    @concurrent nonisolated static func runSearch(store: ReflowTextStore, query: String) async -> [ReflowSearchHit] {
        store.search(query, limit: 500, isCancelled: { Task.isCancelled })
    }

    func show(_ result: ReaderSearchResult) {
        let query = searchQuery ?? result.match
        if searchQuery == nil { searchQuery = query }
        let target = ReflowTarget.search(query: query, matchIndex: result.matchIndex, approx: result.locator.textOffset ?? -1)
        navigate(chapter: result.locator.index, target: target, transition: .cover)
    }

    func clearSearch() {
        searchQuery = nil
        jsFireAndForget("return RB.clearSearch()")
    }

    func currentDOMText() async -> String? {
        guard isLoaded else { return nil }
        let generation = loadGeneration
        if let cached = domText, cached.generation == generation { return cached.text }
        guard let result = await js("return RB.text()"), generation == loadGeneration, let text = result["text"] as? String else { return nil }
        domText = (generation, text)
        return text
    }

    func speechSegments(from locator: ReaderLocator?, maxCount: Int) async -> [SpeechSegment] {
        let count = document.chapters.count
        guard maxCount > 0, count > 0 else { return [] }
        var chapter = min(max(locator?.index ?? currentChapter, 0), count - 1)
        var offset: Int
        if let t = locator?.textOffset {
            offset = t
        } else if let locator {
            let length = chapter == currentChapter && isLoaded ? chapterTextTotal : (textLengths?[chapter] ?? 0)
            offset = Int(Double(length) * min(max(locator.offset, 0), 1))
        } else {
            offset = chapter == currentChapter ? chapterTextOffset : 0
        }
        let language = declaredLanguage ?? detectedLanguage
        var segments: [SpeechSegment] = []
        while segments.count < maxCount && chapter < count {
            if Task.isCancelled { break }
            var text: String?
            if chapter == currentChapter && isLoaded {
                text = await currentDOMText()
            }
            if text == nil {
                text = await Self.loadChapterText(store: textStore, chapter: chapter)
            }
            let chapterText = text ?? ""
            if !chapterText.isEmpty {
                let pieces = await Self.buildSpeech(text: chapterText, chapter: chapter, start: offset, maxCount: maxCount - segments.count, language: language)
                let total = (chapterText as NSString).length
                for piece in pieces {
                    let fraction = total > 0 ? Double(piece.start) / Double(total) : 0
                    let locator = ReaderLocator(
                        index: chapter,
                        offset: fraction,
                        textOffset: piece.start,
                        progression: progression(chapter: chapter, offset: piece.start, domTotal: total))
                    segments.append(SpeechSegment(
                        id: (chapter << 32) | (piece.start & 0xFFFF_FFFF),
                        text: piece.text,
                        locator: locator,
                        anchor: TextAnchor(index: chapter, start: piece.start, end: piece.end),
                        language: piece.language))
                }
            }
            chapter += 1
            offset = 0
        }
        return segments
    }

    @concurrent nonisolated static func loadChapterText(store: ReflowTextStore, chapter: Int) async -> String {
        store.chapterText(chapter).text
    }

    @concurrent nonisolated static func buildSpeech(text: String, chapter: Int, start: Int, maxCount: Int, language: String?) async -> [ReflowSpeechPiece] {
        ReflowSpeechBuilder.segments(text: text, chapter: chapter, from: start, maxCount: maxCount, fallbackLanguage: language)
    }

    func highlightSpeech(_ segment: SpeechSegment?) {
        guard let segment, let anchor = segment.anchor else {
            speechSegment = nil
            jsFireAndForget("return RB.clearSpeech()")
            return
        }
        speechSegment = segment
        if anchor.index == currentChapter {
            guard isLoaded else { return }
            let generation = loadGeneration
            Task { [weak self] in
                guard let self else { return }
                guard let st = await self.js("return RB.speak(s, e, t, false)", ["s": anchor.start, "e": anchor.end, "t": segment.text]),
                      generation == self.loadGeneration, self.speechSegment == segment else { return }
                if self.isPanning || self.isTransitioning { return }
                let animate = self.appearance.pageAnimation && !UIAccessibility.isReduceMotionEnabled
                if self.isPagedMode, let page = Self.int(st["targetPage"]) {
                    if page != self.chapterPage { self.turn(to: page, animated: animate, velocity: 0) }
                } else if !self.isPagedMode, let y = Self.double(st["targetY"]) {
                    self.webView.scrollView.setContentOffset(CGPoint(x: 0, y: CGFloat(y)), animated: animate)
                    self.scheduleScrollStateUpdate(delay: animate ? 0.45 : 0.05)
                } else {
                    self.applyState(st)
                }
            }
        } else {
            let forward = anchor.index > currentChapter
            let transition: ReflowTransition = appearance.pageAnimation ? (isPagedMode ? .slide(forward: forward) : .slideVertical(forward: forward)) : .cover
            navigate(chapter: anchor.index, target: .speech(start: anchor.start, end: anchor.end, text: segment.text), transition: transition)
        }
    }
}

final class ReflowPopoverAdaptivity: NSObject, UIPopoverPresentationControllerDelegate {
    static let shared = ReflowPopoverAdaptivity()

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}
