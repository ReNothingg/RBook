import SwiftUI
import Observation

@Observable
final class ShellSearchModel {
    var query = ""
    private(set) var results: [ReaderSearchResult] = []
    private(set) var isSearching = false
    private(set) var selectedIndex: Int?
    private(set) var searchedQuery = ""

    @ObservationIgnored weak var session: ReaderSession?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isActive: Bool { !searchedQuery.isEmpty }
    var hasResults: Bool { !results.isEmpty }

    var positionText: String {
        if let selectedIndex, !results.isEmpty {
            return String(localized: "\(selectedIndex + 1) of \(results.count)")
        }
        return String(localized: "\(results.count) results")
    }

    func queryDidChange() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        if trimmed.isEmpty {
            clearResults()
            return
        }
        guard trimmed.count >= 2 || trimmed.unicodeScalars.contains(where: { !$0.isASCII }) else {
            task = nil
            isSearching = false
            return
        }
        schedule(trimmed, delay: .milliseconds(350))
    }

    func submit() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        task?.cancel()
        schedule(trimmed, delay: .zero)
    }

    private func schedule(_ text: String, delay: Duration) {
        task = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.run(text)
        }
    }

    private func run(_ text: String) async {
        guard let engine = session?.engine, engine.supportsSearch else {
            isSearching = false
            return
        }
        isSearching = true
        let found = await engine.search(text)
        guard !Task.isCancelled, session?.engine === engine else { return }
        isSearching = false
        results = found
        searchedQuery = text
        selectedIndex = nil
        session?.noteInteraction()
    }

    func select(_ index: Int) {
        guard results.indices.contains(index), let session else { return }
        let isFirst = selectedIndex == nil
        selectedIndex = index
        let result = results[index]
        if isFirst {
            session.jumpWithHistory { $0.show(result) }
        } else {
            session.suppressAutoHide()
            session.noteInteraction()
            session.engine?.show(result)
        }
    }

    func next() {
        guard !results.isEmpty else { return }
        select(((selectedIndex ?? -1) + 1) % results.count)
    }

    func previous() {
        guard !results.isEmpty else { return }
        let index = selectedIndex.map { ($0 - 1 + results.count) % results.count } ?? results.count - 1
        select(index)
    }

    func clear() {
        task?.cancel()
        task = nil
        query = ""
        clearResults()
    }

    private func clearResults() {
        let hadResults = !results.isEmpty || !searchedQuery.isEmpty
        results = []
        searchedQuery = ""
        selectedIndex = nil
        isSearching = false
        if hadResults {
            session?.engine?.clearSearch()
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        query = ""
        results = []
        searchedQuery = ""
        selectedIndex = nil
        isSearching = false
    }

    static func snippet(for result: ReaderSearchResult) -> AttributedString {
        var text = AttributedString(collapse(result.snippetBefore))
        var match = AttributedString(result.match)
        match.font = .callout.weight(.bold)
        match.foregroundColor = RBTheme.accent
        text.append(match)
        text.append(AttributedString(collapse(result.snippetAfter)))
        return text
    }

    private static func collapse(_ string: String) -> String {
        string.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}
