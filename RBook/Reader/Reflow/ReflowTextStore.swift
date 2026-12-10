import Foundation
import NaturalLanguage

nonisolated struct ReflowSearchHit: Sendable {
    let chapter: Int
    let offset: Int
    let length: Int
    let matchIndex: Int
    let before: String
    let match: String
    let after: String
}

nonisolated struct ReflowSpeechPiece: Sendable {
    let chapter: Int
    let start: Int
    let end: Int
    let text: String
    let language: String?
}

nonisolated final class ReflowTextStore: @unchecked Sendable {
    private let document: ReflowableDocument
    private let tocIDs: [Int: Set<String>]
    private let lock = NSLock()
    private var cache: [Int: ReflowChapterText] = [:]
    private var recency: [Int] = []
    private var cachedUnits = 0
    private var lengthTable: [Int: Int] = [:]
    private var anchorTable: [Int: [String: Int]] = [:]
    private let budget = 12_000_000

    init(document: ReflowableDocument) {
        self.document = document
        var ids: [Int: Set<String>] = [:]
        for entry in document.toc {
            if let f = entry.fragment, !f.isEmpty {
                ids[entry.index, default: []].insert(f)
            }
        }
        self.tocIDs = ids
    }

    var chapterCount: Int { document.chapters.count }

    func isXML(chapter: Int) -> Bool {
        guard document.chapters.indices.contains(chapter) else { return false }
        let href = document.chapters[chapter].href
        let mime = document.resources.mimeType(at: href)
        if ReflowTextExtractor.isXMLMime(mime) { return true }
        if mime == "application/octet-stream", let data = document.chapterHTML(chapter) {
            let head = String(decoding: data.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return head.hasPrefix("<?xml")
        }
        return false
    }

    func chapterText(_ index: Int) -> ReflowChapterText {
        lock.lock()
        if let hit = cache[index] {
            if let pos = recency.firstIndex(of: index) { recency.remove(at: pos) }
            recency.append(index)
            lock.unlock()
            return hit
        }
        lock.unlock()
        let value: ReflowChapterText
        if let data = document.chapterHTML(index) {
            value = ReflowTextExtractor.extract(data, isXML: isXML(chapter: index), ids: tocIDs[index] ?? [])
        } else {
            value = ReflowChapterText(text: "", length: 0, anchors: [:])
        }
        lock.lock()
        lengthTable[index] = value.length
        anchorTable[index] = value.anchors
        if cache[index] == nil {
            cache[index] = value
            recency.append(index)
            cachedUnits += value.length
            while cachedUnits > budget, recency.count > 1, let oldest = recency.first {
                recency.removeFirst()
                if let removed = cache.removeValue(forKey: oldest) { cachedUnits -= removed.length }
            }
        }
        lock.unlock()
        return value
    }

    func knownLength(_ index: Int) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return lengthTable[index]
    }

    func trim() {
        lock.withLock {
            cache.removeAll()
            recency.removeAll()
            cachedUnits = 0
        }
    }

    func allLengths() -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(chapterCount)
        for i in 0..<chapterCount {
            if Task.isCancelled { return [] }
            if let known = knownLength(i) {
                result.append(known)
            } else {
                result.append(chapterText(i).length)
            }
        }
        return result
    }

    func dominantLanguage(sampleLimit: Int = 20_000) -> String? {
        var sample = ""
        for i in 0..<chapterCount where sample.utf16.count < sampleLimit {
            if Task.isCancelled { return nil }
            let text = chapterText(i).text
            guard !text.isEmpty else { continue }
            sample += String(text.prefix(sampleLimit - sample.utf16.count))
            sample += "\n"
        }
        let letters = sample.unicodeScalars.reduce(0) { $0 + (CharacterSet.letters.contains($1) ? 1 : 0) }
        guard letters >= 40 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        guard let language = recognizer.dominantLanguage, language != .undetermined else { return nil }
        let confidence = recognizer.languageHypotheses(withMaximum: 1)[language] ?? 0
        return confidence >= 0.5 ? language.rawValue : nil
    }

    func allAnchors() -> [Int: [String: Int]] {
        lock.lock()
        defer { lock.unlock() }
        return anchorTable
    }

    func search(_ query: String, limit: Int, isCancelled: () -> Bool) -> [ReflowSearchHit] {
        var needleUnits = ReflowTextFolding.fold(Array(query.utf16), withMap: false).units[...]
        while needleUnits.first == 0x20 { needleUnits = needleUnits.dropFirst() }
        while needleUnits.last == 0x20 { needleUnits = needleUnits.dropLast() }
        guard !needleUnits.isEmpty else { return [] }
        let needle = ReflowTextFolding.nsString(Array(needleUnits)) as String
        let needleLength = needleUnits.count
        var hits: [ReflowSearchHit] = []
        for chapter in 0..<chapterCount {
            if isCancelled() || hits.count >= limit { break }
            let text = chapterText(chapter).text
            guard !text.isEmpty else { continue }
            let folded = ReflowTextFolding.fold(Array(text.utf16), withMap: true)
            guard folded.units.count >= needleLength else { continue }
            let hay = ReflowTextFolding.nsString(folded.units)
            let source = text as NSString
            var range = NSRange(location: 0, length: hay.length)
            var matchIndex = 0
            while range.length >= needleLength, hits.count < limit {
                if isCancelled() { break }
                let r = hay.range(of: needle, options: .literal, range: range)
                if r.location == NSNotFound || r.length == 0 { break }
                let start = folded.map[r.location]
                let endIndex = r.location + r.length - 1
                let end = folded.map[endIndex] + 1
                let matchText = source.substring(with: NSRange(location: start, length: max(0, end - start)))
                let beforeStart = max(0, start - 60)
                let afterEnd = min(source.length, end + 60)
                var before = ReflowTextFolding.singleLine(source.substring(with: NSRange(location: beforeStart, length: start - beforeStart)))
                var after = ReflowTextFolding.singleLine(source.substring(with: NSRange(location: end, length: afterEnd - end)))
                if before.count > 40 {
                    before = String(before.suffix(40))
                    if let space = before.firstIndex(of: " "), before.distance(from: before.startIndex, to: space) < 12 {
                        before = String(before[before.index(after: space)...])
                    }
                    before = "\u{2026}" + before
                } else if beforeStart > 0 {
                    before = "\u{2026}" + before
                }
                if after.count > 40 {
                    after = String(after.prefix(40))
                    if let space = after.lastIndex(of: " "), after.distance(from: space, to: after.endIndex) < 12 {
                        after = String(after[..<space])
                    }
                    after += "\u{2026}"
                } else if afterEnd < source.length {
                    after += "\u{2026}"
                }
                hits.append(ReflowSearchHit(chapter: chapter, offset: start, length: end - start, matchIndex: matchIndex, before: before, match: ReflowTextFolding.singleLine(matchText), after: after))
                matchIndex += 1
                let next = r.location + max(1, r.length)
                range = NSRange(location: next, length: hay.length - next)
            }
        }
        return hits
    }
}

nonisolated enum ReflowTextFolding {
    struct Collapsed {
        let text: String
        let map: [Int]
    }

    static func isSpaceUnit(_ c: UInt16) -> Bool {
        switch c {
        case 0x20, 0x09, 0x0A, 0x0D, 0x0C, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            return true
        case 0x2000...0x200A:
            return true
        default:
            return false
        }
    }

    static func isIgnorableUnit(_ c: UInt16) -> Bool {
        c == 0xAD || c == 0x200B || c == 0x200C || c == 0x200D || c == 0x2060 || c == 0xFEFF
    }

    static func collapse(_ text: String) -> Collapsed {
        var out: [UInt16] = []
        var map: [Int] = []
        out.reserveCapacity(text.utf16.count)
        map.reserveCapacity(text.utf16.count)
        var previousSpace = false
        var i = 0
        for c in text.utf16 {
            if isIgnorableUnit(c) {
                i += 1
                continue
            }
            if isSpaceUnit(c) {
                if !previousSpace {
                    out.append(0x20)
                    map.append(i)
                    previousSpace = true
                }
            } else {
                out.append(c)
                map.append(i)
                previousSpace = false
            }
            i += 1
        }
        return Collapsed(text: String(decoding: out, as: UTF16.self), map: map)
    }

    static func collapseQuery(_ query: String) -> String {
        collapse(query).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func singleLine(_ text: String) -> String {
        collapse(text).text
    }

    static func fold(_ units: [UInt16], withMap: Bool) -> (units: [UInt16], map: [Int]) {
        let table = ReflowFoldTable.shared
        var out: [UInt16] = []
        var map: [Int] = []
        out.reserveCapacity(units.count)
        if withMap { map.reserveCapacity(units.count) }
        var previousSpace = false
        for (i, c) in units.enumerated() {
            if isIgnorableUnit(c) { continue }
            if isSpaceUnit(c) {
                if !previousSpace {
                    out.append(0x20)
                    if withMap { map.append(i) }
                    previousSpace = true
                }
                continue
            }
            previousSpace = false
            if c < 0x80 {
                out.append(c >= 0x41 && c <= 0x5A ? c + 32 : c)
                if withMap { map.append(i) }
                continue
            }
            let single = table.single[Int(c)]
            if single != ReflowFoldTable.multiMarker {
                out.append(single)
                if withMap { map.append(i) }
            } else if let many = table.multi[c] {
                for unit in many {
                    out.append(unit)
                    if withMap { map.append(i) }
                }
            } else {
                out.append(c)
                if withMap { map.append(i) }
            }
        }
        return (out, map)
    }

    static func nsString(_ units: [UInt16]) -> NSString {
        units.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, buffer.count > 0 else { return NSString() }
            return NSString(characters: base, length: buffer.count)
        }
    }
}

nonisolated final class ReflowFoldTable: Sendable {
    static let shared = ReflowFoldTable()
    static let multiMarker: UInt16 = 0xFFFF

    let single: [UInt16]
    let multi: [UInt16: [UInt16]]

    private init() {
        var single = [UInt16](repeating: 0, count: 65536)
        var multi: [UInt16: [UInt16]] = [:]
        for value in 0..<65536 {
            let unit = UInt16(value)
            if value < 0x80 {
                single[value] = (value >= 0x41 && value <= 0x5A) ? unit + 32 : unit
                continue
            }
            guard let scalar = Unicode.Scalar(unit) else {
                single[value] = unit
                continue
            }
            var kept = String.UnicodeScalarView()
            for s in String(Character(scalar)).decomposedStringWithCanonicalMapping.unicodeScalars where !(0x300...0x36F).contains(s.value) {
                kept.append(s)
            }
            let folded = Array(String(kept).lowercased().utf16)
            if folded.count == 1, folded[0] != Self.multiMarker {
                single[value] = folded[0]
            } else {
                single[value] = Self.multiMarker
                multi[unit] = folded
            }
        }
        self.single = single
        self.multi = multi
    }
}

nonisolated enum ReflowSpeechBuilder {
    static func segments(text: String, chapter: Int, from start: Int, maxCount: Int, fallbackLanguage: String?) -> [ReflowSpeechPiece] {
        let ns = text as NSString
        let length = ns.length
        guard length > 0, maxCount > 0 else { return [] }
        var begin = max(0, min(start, length))
        while begin < length, ReflowTextFolding.isSpaceUnit(ns.character(at: begin)) { begin += 1 }
        if begin > 0, begin < length, isWordUnit(ns.character(at: begin - 1)) {
            var k = begin
            while k < length, isWordUnit(ns.character(at: k)) { k += 1 }
            if k - begin < 24 { begin = k }
            while begin < length, ReflowTextFolding.isSpaceUnit(ns.character(at: begin)) || isPunctuationUnit(ns.character(at: begin)) { begin += 1 }
        }
        guard begin < length else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        let lower = String.Index(utf16Offset: begin, in: text)
        var pieces: [ReflowSpeechPiece] = []
        let recognizer = NLLanguageRecognizer()
        let hint = fallbackLanguage.map { NLLanguage(rawValue: Locale(identifier: $0).language.languageCode?.identifier ?? $0) }
        tokenizer.enumerateTokens(in: lower..<text.endIndex) { range, _ in
            let s = range.lowerBound.utf16Offset(in: text)
            let e = range.upperBound.utf16Offset(in: text)
            for part in split(ns, s, e) {
                guard pieces.count < maxCount else { break }
                let raw = ns.substring(with: NSRange(location: part.0, length: part.1 - part.0))
                let spoken = ReflowTextFolding.singleLine(raw).trimmingCharacters(in: .whitespacesAndNewlines)
                guard spoken.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { continue }
                var language = fallbackLanguage
                if spoken.count >= 16 {
                    recognizer.reset()
                    if let hint { recognizer.languageHints = [hint: 0.65] }
                    recognizer.processString(spoken)
                    if let dominant = recognizer.dominantLanguage, dominant != .undetermined {
                        let hypotheses = recognizer.languageHypotheses(withMaximum: 1)
                        if (hypotheses[dominant] ?? 0) > 0.5 { language = dominant.rawValue }
                    }
                }
                pieces.append(ReflowSpeechPiece(chapter: chapter, start: part.0, end: part.1, text: spoken, language: language))
            }
            return pieces.count < maxCount
        }
        return pieces
    }

    private static func split(_ ns: NSString, _ start: Int, _ end: Int) -> [(Int, Int)] {
        var s = start
        var e = end
        while s < e, ReflowTextFolding.isSpaceUnit(ns.character(at: s)) { s += 1 }
        while e > s, ReflowTextFolding.isSpaceUnit(ns.character(at: e - 1)) { e -= 1 }
        guard e > s else { return [] }
        let maxLength = 320
        if e - s <= maxLength + 80 { return [(s, e)] }
        var parts: [(Int, Int)] = []
        var cursor = s
        while e - cursor > maxLength + 80 {
            let windowEnd = cursor + maxLength
            var cut = -1
            var k = windowEnd
            while k > cursor + maxLength / 3 {
                let c = ns.character(at: k - 1)
                if c == 0x3B || c == 0x3A || c == 0x2C || c == 0x2014 || c == 0x2013 {
                    cut = k
                    break
                }
                k -= 1
            }
            if cut < 0 {
                k = windowEnd
                while k > cursor + maxLength / 3 {
                    if ReflowTextFolding.isSpaceUnit(ns.character(at: k - 1)) {
                        cut = k
                        break
                    }
                    k -= 1
                }
            }
            if cut < 0 { cut = windowEnd }
            var pe = cut
            while pe > cursor, ReflowTextFolding.isSpaceUnit(ns.character(at: pe - 1)) { pe -= 1 }
            if pe > cursor { parts.append((cursor, pe)) }
            cursor = cut
            while cursor < e, ReflowTextFolding.isSpaceUnit(ns.character(at: cursor)) { cursor += 1 }
        }
        if e > cursor { parts.append((cursor, e)) }
        return parts
    }

    private static func isWordUnit(_ c: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return true }
        return CharacterSet.alphanumerics.contains(scalar) || c == 0xAD
    }

    private static func isPunctuationUnit(_ c: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return false }
        return CharacterSet.punctuationCharacters.contains(scalar)
    }
}
