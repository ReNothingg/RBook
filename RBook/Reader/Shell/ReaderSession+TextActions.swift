import SwiftUI
import UIKit

extension ReaderSession {
    func readerDidRequest(_ action: TextAction, for selection: TextSelection) {
        noteInteraction()
        switch action {
        case .copy:
            UIPasteboard.general.string = selection.text
            showToast(String(localized: "Copied"), systemImage: "doc.on.doc")
        case .highlight(let color, let style):
            addHighlight(for: selection, color: color, style: style)
        case .addNote:
            let annotation = addHighlight(for: selection, color: AppSettings.shared.pencil.defaultHighlightColor, style: .highlight)
            sheet = .noteEditor(annotation.id)
        case .translate:
            translate(selection)
        case .define:
            define(selection.text)
        case .webSearch:
            searchWeb(selection.text)
        case .speak:
            speech.speakSelection(selection.text, language: book?.language)
        case .share:
            shareQuote(selection.text, sourceRect: selection.rectInView)
        }
    }

    func readerDidCreateAnnotation(_ annotation: Annotation) {
        noteInteraction()
        if annotations.contains(where: { $0.id == annotation.id }) {
            LibraryStore.shared.updateAnnotation(annotation, in: bookID)
        } else {
            LibraryStore.shared.addAnnotation(annotation, to: bookID)
        }
        syncEngineAnnotations()
    }

    func readerDidSelectAnnotation(_ id: UUID, sourceRect: CGRect?) {
        noteInteraction()
        guard annotation(id: id) != nil else { return }
        annotationTarget = ShellAnnotationTarget(id: id, sourceRect: sourceRect)
    }

    func readerDidRequestOpenURL(_ url: URL) {
        noteInteraction()
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            openWeb(url)
            return
        }
        guard !isKidsMode else {
            showToast(String(localized: "Not Available in Kids Mode"), systemImage: "figure.child")
            return
        }
        UIApplication.shared.open(url, options: [:]) { [weak self] success in
            guard !success else { return }
            Task { @MainActor in
                self?.showToast(String(localized: "Can't Open This Link"), systemImage: "link")
            }
        }
    }

    func annotation(id: UUID) -> Annotation? {
        annotations.first { $0.id == id }
    }

    @discardableResult
    func addHighlight(for selection: TextSelection, color: HighlightColor, style: AnnotationStyle) -> Annotation {
        if var existing = annotations.first(where: {
            $0.anchor.index == selection.anchor.index && $0.anchor.start == selection.anchor.start && $0.anchor.end == selection.anchor.end
        }) {
            existing.color = color
            existing.style = style
            updateAnnotation(existing)
            return existing
        }
        let annotation = Annotation(anchor: selection.anchor, text: selection.text, color: color, style: style, progression: selection.progression)
        LibraryStore.shared.addAnnotation(annotation, to: bookID)
        syncEngineAnnotations()
        return annotation
    }

    func updateAnnotation(_ annotation: Annotation) {
        LibraryStore.shared.updateAnnotation(annotation, in: bookID)
        syncEngineAnnotations()
    }

    func setNote(_ note: String?, for id: UUID) {
        guard var annotation = annotation(id: id) else { return }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        annotation.note = trimmed.isEmpty ? nil : trimmed
        updateAnnotation(annotation)
    }

    func deleteAnnotation(_ id: UUID) {
        if annotationTarget?.id == id { annotationTarget = nil }
        LibraryStore.shared.removeAnnotation(id, from: bookID)
        syncEngineAnnotations()
    }

    func syncEngineAnnotations() {
        engine?.annotationsDidChange(annotations)
    }

    func openNoteEditor(for id: UUID) {
        if isCompactLayout, isSidebarVisible || isSearchVisible {
            annotationTarget = nil
            isSidebarVisible = false
            isSearchVisible = false
            presentAfterTransition(delay: .milliseconds(650)) { $0.sheet = .noteEditor(id) }
        } else if annotationTarget != nil {
            annotationTarget = nil
            presentAfterTransition { $0.sheet = .noteEditor(id) }
        } else {
            sheet = .noteEditor(id)
        }
    }

    func shareAnnotation(_ id: UUID) {
        guard let annotation = annotation(id: id) else { return }
        let rect = annotationTarget?.sourceRect
        var text = annotation.text
        if let note = annotation.note, annotation.hasNote {
            text += "\n\n" + note
        }
        if annotationTarget != nil {
            annotationTarget = nil
            presentAfterTransition { $0.shareQuote(text, sourceRect: rect) }
        } else {
            shareQuote(text, sourceRect: rect)
        }
    }

    func copyAnnotation(_ id: UUID) {
        guard let annotation = annotation(id: id) else { return }
        UIPasteboard.general.string = annotation.text
        annotationTarget = nil
        showToast(String(localized: "Copied"), systemImage: "doc.on.doc")
    }

    private func translate(_ selection: TextSelection) {
        let text = String(selection.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(5000))
        guard !text.isEmpty else { return }
        let settings = AppSettings.shared
        switch settings.translator {
        case .appleTranslate, .none:
            translationAnchor = selection.rectInView
            translationText = text
            isTranslationPresented = true
        case .googleTranslateWeb, .yandexTranslateWeb, .deepLWeb:
            if let url = ShellWebLinks.translationURL(text: text, service: settings.translator, target: settings.translatorTargetLanguage) {
                openWeb(url)
            }
        }
    }

    private func define(_ text: String) {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !term.isEmpty else { return }
        let language = ShellWebLinks.languageCode(book?.language)
        switch AppSettings.shared.dictionary {
        case .system, .none:
            sheet = .dictionary(String(term.prefix(120)))
        case .wiktionary:
            if let url = ShellWebLinks.wiktionary(term, language: language) { openWeb(url) }
        case .wikipedia:
            if let url = ShellWebLinks.wikipedia(term, language: language) { openWeb(url) }
        }
    }

    private func searchWeb(_ text: String) {
        let query = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        guard !query.isEmpty else { return }
        if let url = AppSettings.shared.webSearch.url(for: query) ?? WebSearchChoice.google.url(for: query) {
            openWeb(url)
        }
    }

    func openWeb(_ url: URL) {
        guard !isKidsMode else {
            showToast(String(localized: "Not Available in Kids Mode"), systemImage: "figure.child")
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return }
        sheet = .safari(url)
    }

    func shareQuote(_ text: String, sourceRect: CGRect?) {
        guard !isKidsMode else {
            showToast(String(localized: "Not Available in Kids Mode"), systemImage: "figure.child")
            return
        }
        guard let book else { return }
        let quote = Self.quoteText(text, book: book)
        ShellSharePresenter.present(items: [quote], scene: windowScene, sourceRect: sourceRect)
    }

    static func quoteText(_ text: String, book: Book) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = book.displayAuthors
        if author.isEmpty {
            return String(localized: "“\(trimmed)”\n— \(book.title)")
        }
        return String(localized: "“\(trimmed)”\n— \(author), \(book.title)")
    }
}

nonisolated enum ShellWebLinks {
    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    static func encode(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    static func languageCode(_ value: String?) -> String {
        if let value {
            let base = value.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased() ?? ""
            if (2...3).contains(base.count), base.allSatisfy({ $0.isLetter && $0.isASCII }) {
                return base
            }
        }
        return Locale.current.language.languageCode?.identifier ?? "en"
    }

    static func translationURL(text: String, service: TranslatorChoice, target: String) -> URL? {
        let query = encode(String(text.prefix(1800)))
        let lang = languageCode(target)
        switch service {
        case .googleTranslateWeb:
            return URL(string: "https://translate.google.com/?sl=auto&tl=\(lang)&text=\(query)&op=translate")
        case .yandexTranslateWeb:
            return URL(string: "https://translate.yandex.com/?source_lang=auto&target_lang=\(lang)&text=\(query)")
        case .deepLWeb:
            return URL(string: "https://www.deepl.com/translator#auto/\(lang)/\(query)")
        case .appleTranslate, .none:
            return nil
        }
    }

    static func wiktionary(_ term: String, language: String) -> URL? {
        let word = term.split(whereSeparator: \.isWhitespace).count == 1 ? term.lowercased() : term
        return URL(string: "https://\(language).m.wiktionary.org/wiki/\(encode(word))")
    }

    static func wikipedia(_ term: String, language: String) -> URL? {
        URL(string: "https://\(language).m.wikipedia.org/w/index.php?search=\(encode(term))")
    }
}
