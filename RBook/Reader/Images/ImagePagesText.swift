import Foundation
import NaturalLanguage

nonisolated final class ImagePagesTextStore: @unchecked Sendable {
    private let loader: any ImagePageLoader
    private let cache = NSCache<NSNumber, NSString>()

    init(loader: any ImagePageLoader) {
        self.loader = loader
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    var pageCount: Int { loader.pageCount }

    func text(at index: Int) -> String {
        guard index >= 0, index < loader.pageCount else { return "" }
        if let cached = cache.object(forKey: NSNumber(value: index)) { return cached as String }
        let normalized = Self.normalize(loader.text(at: index) ?? "")
        cache.setObject(normalized as NSString, forKey: NSNumber(value: index), cost: normalized.utf16.count * 2)
        return normalized
    }

    func trim() {
        cache.removeAllObjects()
    }

    static func normalize(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: "(?<=\\p{L})[-\u{00AD}]\\s*\\n\\s*(?=\\p{Ll})", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\u{00AD}", with: "")
        s = s.replacingOccurrences(of: "[\\s\u{00A0}]+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func hasAnyText(sampleLimit: Int = 6) -> Bool {
        let count = loader.pageCount
        guard count > 0 else { return false }
        var candidates: [Int] = Array(0..<min(count, sampleLimit))
        if count > sampleLimit {
            let step = max(1, count / sampleLimit)
            var i = sampleLimit
            while i < count && candidates.count < sampleLimit * 2 {
                candidates.append(i)
                i += step
            }
        }
        for index in candidates {
            if Task.isCancelled { return false }
            let text = text(at: index)
            if text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                return true
            }
        }
        return false
    }
}

nonisolated enum ImagePagesTextSearch {
    static let maxResults = 1500

    static func tocTitle(for page: Int, toc: [TOCEntry]) -> String? {
        var best: TOCEntry?
        for entry in toc where entry.index <= page {
            if let current = best, entry.index < current.index { continue }
            best = entry
        }
        return best?.title
    }

    static func progression(page: Int, pageCount: Int) -> Double {
        guard pageCount > 1 else { return 1 }
        return Double(min(max(page, 0), pageCount - 1)) / Double(pageCount - 1)
    }

    @concurrent static func search(store: ImagePagesTextStore, query: String, toc: [TOCEntry]) async -> [ReaderSearchResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let pageCount = store.pageCount
        var results: [ReaderSearchResult] = []
        for page in 0..<pageCount {
            if Task.isCancelled || results.count >= maxResults { break }
            let text = store.text(at: page)
            guard !text.isEmpty else { continue }
            let ns = text as NSString
            var searchRange = NSRange(location: 0, length: ns.length)
            var matchIndex = 0
            let section = tocTitle(for: page, toc: toc)
            while searchRange.length > 0 && results.count < maxResults {
                let found = ns.range(of: needle, options: options, range: searchRange)
                guard found.location != NSNotFound, found.length > 0 else { break }
                let beforeStart = max(0, found.location - 64)
                var before = ns.substring(with: NSRange(location: beforeStart, length: found.location - beforeStart))
                if beforeStart > 0, let space = before.firstIndex(of: " ") {
                    before = String(before[before.index(after: space)...])
                }
                let afterStart = found.location + found.length
                let afterLength = min(64, ns.length - afterStart)
                var after = afterLength > 0 ? ns.substring(with: NSRange(location: afterStart, length: afterLength)) : ""
                if afterStart + afterLength < ns.length, let space = after.lastIndex(of: " ") {
                    after = String(after[..<space])
                }
                let locator = ReaderLocator(index: page, offset: 0, textOffset: found.location, progression: progression(page: page, pageCount: pageCount))
                results.append(ReaderSearchResult(
                    id: results.count,
                    locator: locator,
                    matchIndex: matchIndex,
                    snippetBefore: before,
                    match: ns.substring(with: found),
                    snippetAfter: after,
                    sectionTitle: section,
                    pageLabel: String(page + 1)))
                matchIndex += 1
                let next = found.location + found.length
                searchRange = NSRange(location: next, length: ns.length - next)
            }
        }
        return results
    }

    @concurrent static func speechSegments(store: ImagePagesTextStore, startPage: Int, startOffset: Int?, maxCount: Int, fallbackLanguage: String?) async -> [SpeechSegment] {
        let pageCount = store.pageCount
        guard pageCount > 0, maxCount > 0 else { return [] }
        var results: [SpeechSegment] = []
        var page = min(max(startPage, 0), pageCount - 1)
        var emptyRun = 0
        while page < pageCount && results.count < maxCount && (results.isEmpty || emptyRun < 60) {
            if Task.isCancelled { break }
            let text = store.text(at: page)
            if text.isEmpty {
                emptyRun += 1
                page += 1
                continue
            }
            emptyRun = 0
            let language = detectLanguage(text) ?? fallbackLanguage
            let tokenizer = NLTokenizer(unit: .sentence)
            tokenizer.string = text
            let minimumOffset = page == startPage ? (startOffset ?? 0) : 0
            var pageSegments: [(NSRange, String)] = []
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let nsRange = NSRange(range, in: text)
                if nsRange.location + nsRange.length <= minimumOffset { return true }
                for piece in split(String(text[range]), baseOffset: nsRange.location) {
                    pageSegments.append(piece)
                }
                return true
            }
            for (range, sentence) in pageSegments {
                guard results.count < maxCount else { break }
                guard sentence.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { continue }
                let locator = ReaderLocator(index: page, offset: 0, textOffset: range.location, progression: progression(page: page, pageCount: pageCount))
                results.append(SpeechSegment(
                    id: page &* 1_000_000 &+ range.location,
                    text: sentence,
                    locator: locator,
                    anchor: TextAnchor(index: page, start: range.location, end: range.location + range.length),
                    language: language))
            }
            page += 1
        }
        return results
    }

    private static func detectLanguage(_ text: String) -> String? {
        guard text.count >= 24 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(1200)))
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        return language.rawValue
    }

    private static func split(_ sentence: String, baseOffset: Int) -> [(NSRange, String)] {
        let ns = sentence as NSString
        let limit = 420
        var pieces: [(NSRange, String)] = []
        var start = 0
        while start < ns.length {
            var end = min(ns.length, start + limit)
            if end < ns.length {
                let window = NSRange(location: start, length: end - start)
                let space = ns.range(of: " ", options: .backwards, range: window)
                if space.location != NSNotFound && space.location > start + limit / 3 {
                    end = space.location + 1
                }
            }
            let range = NSRange(location: start, length: end - start)
            let raw = ns.substring(with: range)
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let leading = (raw as NSString).range(of: trimmed).location
                let location = baseOffset + start + (leading == NSNotFound ? 0 : leading)
                pieces.append((NSRange(location: location, length: (trimmed as NSString).length), trimmed))
            }
            start = end
        }
        return pieces
    }
}
