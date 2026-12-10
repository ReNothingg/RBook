import Foundation

nonisolated enum BooksEPUBParser: DocumentParser {
    static var supportedFormats: Set<BookFormat> { [.epub] }

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        try BooksExtraction.ensureReadable(url)
        guard let archive = try locateArchive(url) else {
            return try BooksZipParser.readMetadata(from: url, format: .zip)
        }
        let package = try BooksEPUBPackage(archive: archive)
        let protection = BooksEPUBProtection(archive: archive)
        var metadata = package.metadata
        func load(_ path: String?) -> Bool {
            guard let path, !protection.isEncrypted(path: path),
                  let data = archive.data(at: path), BooksImageTypes.isRasterImageData(data) else { return false }
            metadata.coverImageData = data
            return true
        }
        let primary = package.coverImagePath(in: archive)
        if !load(primary) {
            for candidate in package.fallbackCoverCandidates(in: archive, excluding: primary) where load(candidate) { break }
        }
        return metadata
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        try BooksExtraction.ensureReadable(url)
        guard let archive = try locateArchive(url) else {
            return try BooksZipParser.open(url: url, format: .zip)
        }
        let protection = BooksEPUBProtection(archive: archive)
        if protection.hasDRM { throw DocumentError.encrypted }
        let package = try BooksEPUBPackage(archive: archive)
        return .reflowable(try package.makeDocument(archive: archive, protection: protection))
    }

    static func isEPUBArchive(_ archive: ZipArchive) -> Bool {
        if archive.contains("META-INF/container.xml") { return true }
        if let mime = archive.data(at: "mimetype"), String(decoding: mime.prefix(64), as: UTF8.self).contains("application/epub+zip") { return true }
        return archive.filePaths.contains { $0.lowercased().hasSuffix(".opf") && !BooksArchivePaths.isJunk($0) }
    }

    static func locateArchive(_ url: URL) throws -> ZipArchive? {
        let archive: ZipArchive
        do {
            archive = try ZipArchive(url: url)
        } catch DocumentError.notFound {
            throw DocumentError.notFound
        } catch {
            throw DocumentError.corrupted(String(localized: "The EPUB archive cannot be read."))
        }
        if isEPUBArchive(archive) { return archive }
        let nested = archive.entries.filter { !$0.isDirectory && !BooksArchivePaths.isJunk($0.path) && $0.path.lowercased().hasSuffix(".epub") }
        if let inner = nested.max(by: { $0.uncompressedSize < $1.uncompressedSize }) {
            let extracted = try BooksExtraction.extractedURL(for: inner, in: archive, sourceURL: url)
            let innerArchive = try ZipArchive(url: extracted)
            if isEPUBArchive(innerArchive) { return innerArchive }
        }
        return nil
    }
}

nonisolated struct BooksEPUBManifestItem: Sendable {
    let id: String
    let path: String
    let mediaType: String
    let properties: Set<String>

    var isHTML: Bool {
        let t = mediaType
        if t == "application/xhtml+xml" || t == "text/html" || t == "application/xml" || t == "text/xml" || t == "text/x-oeb1-document" || t == "application/x-dtbook+xml" { return true }
        let ext = (path as NSString).pathExtension.lowercased()
        return t.isEmpty || t == "application/octet-stream" ? ["xhtml", "html", "htm", "xml", "xht"].contains(ext) : false
    }

    var isImage: Bool {
        mediaType.hasPrefix("image/") || BooksImageTypes.isImage(path) || (path as NSString).pathExtension.lowercased() == "svg"
    }
}

nonisolated struct BooksEPUBSpineItem: Sendable {
    let item: BooksEPUBManifestItem
    let isLinear: Bool
}

nonisolated struct BooksEPUBTarget: Sendable {
    let index: Int
    let fragment: String?
}

nonisolated struct BooksEPUBPackage: Sendable {
    let opfPath: String
    let manifest: [String: BooksEPUBManifestItem]
    let manifestItems: [BooksEPUBManifestItem]
    let spine: [BooksEPUBSpineItem]
    let ncxID: String?
    let isRightToLeft: Bool
    let metadata: BookMetadata
    let uniqueIdentifier: String?
    let identifiers: [String]
    let metaCoverRef: String?
    let guideCoverHref: String?

    init(archive: ZipArchive) throws {
        guard let opfPath = BooksEPUBPackage.locateOPF(in: archive) else {
            throw DocumentError.corrupted(String(localized: "The EPUB package document is missing."))
        }
        guard let opfData = archive.data(at: opfPath), let root = BooksXML.parse(opfData) else {
            throw DocumentError.corrupted(String(localized: "The EPUB package document cannot be read."))
        }
        self.opfPath = opfPath
        let metadataElement = root.child("metadata") ?? root.firstDescendant("metadata")
        let manifestElement = root.child("manifest") ?? root.firstDescendant("manifest")
        let spineElement = root.child("spine") ?? root.firstDescendant("spine")
        let guideElement = root.child("guide") ?? root.firstDescendant("guide")

        var manifest: [String: BooksEPUBManifestItem] = [:]
        var items: [BooksEPUBManifestItem] = []
        for el in manifestElement?.descendants("item") ?? [] {
            guard let href = el.attr("href"), !href.isEmpty else { continue }
            let id = el.attr("id") ?? href
            let path = ZipPath.resolve(href, against: opfPath)
            let mediaType = (el.attr("media-type") ?? "").lowercased().trimmingCharacters(in: .whitespaces)
            let props = Set((el.attr("properties") ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
            let item = BooksEPUBManifestItem(id: id, path: path, mediaType: mediaType, properties: props)
            if manifest[id] == nil { manifest[id] = item }
            items.append(item)
        }
        self.manifest = manifest
        self.manifestItems = items

        var foldedManifest: [String: BooksEPUBManifestItem] = [:]
        for item in items where foldedManifest[item.id.lowercased()] == nil { foldedManifest[item.id.lowercased()] = item }

        var spine: [BooksEPUBSpineItem] = []
        for ref in spineElement?.descendants("itemref") ?? [] {
            guard let idref = ref.attr("idref"), let item = manifest[idref] ?? foldedManifest[idref.lowercased()] else { continue }
            let linear = (ref.attr("linear") ?? "yes").lowercased() != "no"
            spine.append(BooksEPUBSpineItem(item: item, isLinear: linear))
        }
        if spine.isEmpty {
            spine = items.filter { $0.isHTML && !$0.properties.contains("nav") }.map { BooksEPUBSpineItem(item: $0, isLinear: true) }
        }
        self.spine = spine
        self.ncxID = spineElement?.attr("toc")
        self.isRightToLeft = (spineElement?.attr("page-progression-direction") ?? "").lowercased() == "rtl"

        let parsed = BooksEPUBPackage.parseMetadata(metadataElement, uniqueIDRef: root.attr("unique-identifier"))
        self.metadata = parsed.metadata
        self.uniqueIdentifier = parsed.uniqueIdentifier
        self.identifiers = parsed.identifiers
        self.metaCoverRef = parsed.coverRef

        var guideCover: String?
        for ref in guideElement?.descendants("reference") ?? [] {
            let type = (ref.attr("type") ?? "").lowercased()
            if type == "cover" || type == "other.cover", let href = ref.attr("href") {
                guideCover = ZipPath.resolve(href, against: opfPath)
                break
            }
        }
        self.guideCoverHref = guideCover
    }

    static func locateOPF(in archive: ZipArchive) -> String? {
        if let data = archive.data(at: "META-INF/container.xml"), let root = BooksXML.parse(data) {
            let rootfiles = root.descendants("rootfile")
            let preferred = rootfiles.filter { ($0.attr("media-type") ?? "").lowercased() == "application/oebps-package+xml" } + rootfiles
            for rf in preferred {
                if let p = rf.attr("full-path"), archive.contains(p) {
                    return archive.entry(at: p)?.path ?? ZipPath.normalize(p)
                }
            }
        }
        let candidates = archive.filePaths.filter { $0.lowercased().hasSuffix(".opf") && !BooksArchivePaths.isJunk($0) }
        return candidates.min { a, b in
            let da = a.filter { $0 == "/" }.count
            let db = b.filter { $0 == "/" }.count
            return da == db ? a < b : da < db
        }
    }

    private struct ParsedMetadata {
        var metadata: BookMetadata
        var uniqueIdentifier: String?
        var identifiers: [String]
        var coverRef: String?
    }

    private static func parseMetadata(_ element: BooksXMLElement?, uniqueIDRef: String?) -> ParsedMetadata {
        var meta = BookMetadata()
        guard let element else { return ParsedMetadata(metadata: meta, uniqueIdentifier: nil, identifiers: [], coverRef: nil) }

        var refines: [String: [(property: String, value: String)]] = [:]
        let metas = element.descendants("meta")
        for m in metas {
            guard let r = m.attr("refines") else { continue }
            let id = r.hasPrefix("#") ? String(r.dropFirst()) : r
            refines[id, default: []].append(((m.attr("property") ?? "").lowercased(), m.collapsedText))
        }
        func refined(_ el: BooksXMLElement, _ property: String) -> String? {
            guard let id = el.attr("id") else { return nil }
            return refines[id]?.first { $0.property == property }?.value
        }

        let titles = element.descendants("title")
        let mainTitle = titles.first { refined($0, "title-type")?.lowercased() == "main" } ?? titles.first { !$0.collapsedText.isEmpty }
        meta.title = BooksText.nonEmpty(mainTitle?.text)

        var authors: [String] = []
        for creator in element.descendants("creator") {
            let role = (creator.attr("role") ?? refined(creator, "role"))?.lowercased().trimmingCharacters(in: .whitespaces)
            guard role == nil || role == "" || role == "aut" else { continue }
            let name = creator.collapsedText
            if !name.isEmpty { authors.append(name) }
        }
        meta.authors = BooksText.uniqueOrdered(authors)

        var seriesName: String?
        var seriesIndex: Double?
        let collections = metas.filter { ($0.attr("property") ?? "").lowercased() == "belongs-to-collection" }
        let seriesCollection = collections.first { refined($0, "collection-type")?.lowercased() == "series" }
            ?? collections.first { refined($0, "collection-type")?.lowercased() == "set" }
        if let c = seriesCollection, let name = BooksText.nonEmpty(c.text) {
            seriesName = name
            seriesIndex = BooksText.number(from: refined(c, "group-position"))
        }
        if seriesName == nil {
            for m in metas {
                let name = (m.attr("name") ?? "").lowercased()
                if name == "calibre:series", let v = BooksText.nonEmpty(m.attr("content")) { seriesName = v }
            }
            if seriesName != nil {
                for m in metas where (m.attr("name") ?? "").lowercased() == "calibre:series_index" {
                    seriesIndex = BooksText.number(from: m.attr("content"))
                }
            }
        }
        if seriesName == nil, let c = collections.first, let name = BooksText.nonEmpty(c.text) {
            seriesName = name
            seriesIndex = BooksText.number(from: refined(c, "group-position"))
        }
        meta.series = seriesName
        meta.seriesIndex = seriesName == nil ? nil : seriesIndex

        meta.language = element.descendants("language").lazy.compactMap { BooksText.nonEmpty($0.text) }.first
        meta.publisher = element.descendants("publisher").lazy.compactMap { BooksText.nonEmpty($0.text) }.first

        let dates = element.descendants("date")
        let preferredDates = dates.filter { ($0.attr("event") ?? "").lowercased().contains("publication") } + dates.filter { $0.attr("event") == nil } + dates
        meta.year = preferredDates.lazy.compactMap { BooksText.year(from: $0.text) }.first

        if let description = element.descendants("description").first?.text {
            let plain = HTMLTextExtractor.plainText(fromHTML: description).trimmingCharacters(in: .whitespacesAndNewlines)
            meta.summary = plain.isEmpty ? nil : plain
        }

        meta.genres = BooksText.uniqueOrdered(element.descendants("subject").map(\.text))

        let identifierElements = element.descendants("identifier")
        let identifiers = identifierElements.map { $0.collapsedText }.filter { !$0.isEmpty }
        var isbn: String?
        for el in identifierElements {
            let scheme = (el.attr("scheme") ?? "").lowercased()
            let type = refined(el, "identifier-type")
            let text = el.collapsedText
            if scheme == "isbn" || text.lowercased().contains("isbn") || type == "15" || type == "02" {
                if let n = BooksText.normalizedISBN(text) { isbn = n; break }
            }
        }
        if isbn == nil {
            for el in identifierElements {
                let text = el.collapsedText
                let digits = text.filter(\.isNumber)
                if (digits.count == 13 && (digits.hasPrefix("978") || digits.hasPrefix("979"))), let n = BooksText.normalizedISBN(text) {
                    isbn = n
                    break
                }
            }
        }
        let unique = identifierElements.first { el in uniqueIDRef != nil && el.attr("id") == uniqueIDRef }?.collapsedText
        meta.identifier = isbn ?? BooksText.nonEmpty(unique) ?? identifiers.first

        var coverRef: String?
        for m in metas where (m.attr("name") ?? "").lowercased() == "cover" {
            if let c = m.attr("content"), !c.isEmpty { coverRef = c; break }
        }
        return ParsedMetadata(metadata: meta, uniqueIdentifier: BooksText.nonEmpty(unique), identifiers: identifiers, coverRef: coverRef)
    }

    func fallbackCoverCandidates(in archive: ZipArchive, excluding primary: String?) -> [String] {
        var result: [String] = []
        let named = manifestItems.filter { item in
            item.isImage && !item.mediaType.contains("svg") && archive.contains(item.path)
                && (item.id.lowercased().contains("cover") || (item.path as NSString).lastPathComponent.lowercased().contains("cover"))
        }
        result.append(contentsOf: named.map(\.path))
        if let first = spine.first?.item, first.isHTML, let found = firstImage(inDocument: first.path, archive: archive) {
            result.append(found)
        }
        var seen = Set<String>()
        if let primary { seen.insert(primary.lowercased()) }
        return result.filter { seen.insert($0.lowercased()).inserted }
    }

    func coverImagePath(in archive: ZipArchive) -> String? {
        if let item = manifestItems.first(where: { $0.properties.contains("cover-image") }), archive.contains(item.path) {
            return item.path
        }
        if let ref = metaCoverRef {
            if let item = manifest[ref] ?? manifestItems.first(where: { $0.id.lowercased() == ref.lowercased() }), item.isImage, archive.contains(item.path) {
                return item.path
            }
            let p = ZipPath.resolve(ref, against: opfPath)
            if archive.contains(p), BooksImageTypes.isImage(p) { return p }
        }
        if let page = guideCoverHref {
            if BooksImageTypes.isImage(page), archive.contains(page) { return page }
            if let found = firstImage(inDocument: page, archive: archive) { return found }
        }
        let named = manifestItems.filter { $0.isImage && ($0.id.lowercased().contains("cover") || ($0.path as NSString).lastPathComponent.lowercased().contains("cover")) && archive.contains($0.path) }
        if let best = named.first(where: { !$0.mediaType.contains("svg") }) ?? named.first { return best.path }
        if let first = spine.first {
            let item = first.item
            if item.isImage, archive.contains(item.path) { return item.path }
            let name = (item.path as NSString).lastPathComponent.lowercased()
            if item.isHTML, name.contains("cover") || name.contains("title"), let found = firstImage(inDocument: item.path, archive: archive) {
                return found
            }
        }
        return nil
    }

    private func firstImage(inDocument path: String, archive: ZipArchive) -> String? {
        guard let data = archive.data(at: path), let root = BooksXML.parse(data) else { return nil }
        let candidates: [String?] = [
            root.firstDescendant("img")?.attr("src"),
            root.firstDescendant("image")?.attr("href")
        ]
        for c in candidates {
            guard let c, !c.isEmpty, !c.hasPrefix("data:") else { continue }
            let resolved = ZipPath.resolve(c, against: path)
            if archive.contains(resolved) { return resolved }
        }
        return nil
    }

    func makeDocument(archive: ZipArchive, protection: BooksEPUBProtection) throws -> ReflowableDocument {
        var chapters: [ReflowChapter] = []
        var overlay: [String: Data] = [:]
        var indexByPath: [String: Int] = [:]
        var markupChapters = Set<String>()
        var htmlChapters = Set<String>()
        for spineItem in spine {
            let item = spineItem.item
            guard let entry = archive.entry(at: item.path) else { continue }
            let path = ZipPath.normalize(entry.path)
            let index = chapters.count
            if item.isHTML {
                chapters.append(ReflowChapter(index: index, href: path, title: nil, isLinear: spineItem.isLinear))
                let ext = (path as NSString).pathExtension.lowercased()
                if item.mediaType == "text/html" || ((ext == "html" || ext == "htm") && item.mediaType != "application/xhtml+xml") {
                    htmlChapters.insert(path.lowercased())
                } else {
                    markupChapters.insert(path.lowercased())
                }
            } else if item.isImage {
                let directory = ZipPath.directory(of: path)
                let wrapperName = "rbook-image-page-\(index).xhtml"
                let wrapperPath = directory.isEmpty ? wrapperName : directory + "/" + wrapperName
                let src = BooksText.percentEncodePath((path as NSString).lastPathComponent)
                let xhtml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!DOCTYPE html>\n<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><meta charset=\"utf-8\"/><title></title></head><body class=\"rbook-image-page\"><div class=\"rbook-image-page-frame\"><img src=\"\(BooksText.escape(src))\" alt=\"\"/></div></body></html>"
                overlay[wrapperPath] = Data(xhtml.utf8)
                chapters.append(ReflowChapter(index: index, href: wrapperPath, title: nil, isLinear: spineItem.isLinear))
                indexByPath[wrapperPath.lowercased()] = index
            } else {
                continue
            }
            if indexByPath[path.lowercased()] == nil { indexByPath[path.lowercased()] = index }
        }
        guard !chapters.isEmpty else {
            throw DocumentError.corrupted(String(localized: "The EPUB has no readable chapters."))
        }

        var toc = navTOC(archive: archive, indexByPath: indexByPath)
        if toc.isEmpty { toc = ncxTOC(archive: archive, indexByPath: indexByPath) }
        if toc.isEmpty { toc = fallbackTOC(archive: archive, chapters: chapters) }

        var titles: [Int: String] = [:]
        for entry in toc where titles[entry.index] == nil { titles[entry.index] = entry.title }
        chapters = chapters.map { ReflowChapter(index: $0.index, href: $0.href, title: titles[$0.index], isLinear: $0.isLinear) }

        var mediaTypes: [String: String] = [:]
        for item in manifestItems where !item.mediaType.isEmpty && item.mediaType != "application/octet-stream" {
            mediaTypes[item.path.lowercased()] = item.mediaType
        }

        let provider = BooksEPUBResourceProvider(
            archive: archive,
            overlay: overlay,
            markupChapters: markupChapters,
            htmlChapters: htmlChapters,
            mediaTypes: mediaTypes,
            obfuscation: protection.obfuscated,
            uniqueIdentifier: uniqueIdentifier,
            identifiers: identifiers
        )
        return ReflowableDocument(
            metadata: metadata,
            chapters: chapters,
            toc: toc,
            resources: provider,
            extraCSS: BooksEPUBPackage.extraCSS,
            isRightToLeft: isRightToLeft,
            language: metadata.language
        )
    }

    static let extraCSS = """
    .rbook-image-page { margin: 0; padding: 0; text-indent: 0; }
    .rbook-image-page-frame { text-align: center; margin: 0; padding: 0; }
    .rbook-image-page-frame img { max-width: 100%; max-height: 96vh; height: auto; object-fit: contain; }
    """

    private func resolveTarget(_ href: String, base: String, indexByPath: [String: Int]) -> BooksEPUBTarget? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.contains("://") || lower.hasPrefix("mailto:") || lower.hasPrefix("javascript:") || lower.hasPrefix("data:") { return nil }
        let fragment = ZipPath.fragment(of: trimmed)
        let pathPart: String
        if let hash = trimmed.firstIndex(of: "#") { pathPart = String(trimmed[..<hash]) } else { pathPart = trimmed }
        let path = pathPart.isEmpty ? ZipPath.normalize(base) : ZipPath.resolve(pathPart, against: base)
        guard let index = indexByPath[path.lowercased()] else { return nil }
        return BooksEPUBTarget(index: index, fragment: fragment)
    }

    private func navTOC(archive: ZipArchive, indexByPath: [String: Int]) -> [TOCEntry] {
        guard let navItem = manifestItems.first(where: { $0.properties.contains("nav") }),
              let data = archive.data(at: navItem.path),
              let root = BooksXML.parse(data) else { return [] }
        let navs = root.descendants("nav")
        let tocNav = navs.first { nav in
            (nav.attr("type") ?? "").lowercased().split(whereSeparator: \.isWhitespace).contains("toc")
        } ?? navs.first { ($0.attr("role") ?? "").lowercased() == "doc-toc" } ?? navs.first
        guard let tocNav, let list = tocNav.child("ol") ?? tocNav.child("ul") ?? tocNav.firstDescendant("ol") ?? tocNav.firstDescendant("ul") else { return [] }
        var entries: [TOCEntry] = []
        let base = navItem.path

        func firstTarget(in list: BooksXMLElement) -> BooksEPUBTarget? {
            for a in list.descendants("a") {
                if let href = a.attr("href"), let t = resolveTarget(href, base: base, indexByPath: indexByPath) { return t }
            }
            return nil
        }

        func walk(_ list: BooksXMLElement, level: Int, depth: Int) {
            guard depth < 32 else { return }
            for li in list.children(named: "li") {
                let nested = li.child("ol") ?? li.child("ul")
                let label = li.elements.first { $0.name != "ol" && $0.name != "ul" }
                let anchor: BooksXMLElement? = label.flatMap { $0.name == "a" ? $0 : $0.firstDescendant("a") }
                var title = BooksText.collapse(label?.text ?? "")
                if title.isEmpty, let t = anchor?.attr("title") { title = BooksText.collapse(t) }
                var target = anchor?.attr("href").flatMap { resolveTarget($0, base: base, indexByPath: indexByPath) }
                if target == nil, let nested { target = firstTarget(in: nested) }
                var added = false
                if let target, !title.isEmpty {
                    entries.append(TOCEntry(id: entries.count, title: title, level: level, index: target.index, fragment: target.fragment))
                    added = true
                }
                if let nested { walk(nested, level: added ? level + 1 : level, depth: depth + 1) }
            }
        }
        walk(list, level: 0, depth: 0)
        return entries
    }

    private func ncxTOC(archive: ZipArchive, indexByPath: [String: Int]) -> [TOCEntry] {
        var ncxPath: String?
        if let id = ncxID, let item = manifest[id] { ncxPath = item.path }
        if ncxPath == nil { ncxPath = manifestItems.first { $0.mediaType == "application/x-dtbncx+xml" }?.path }
        if ncxPath == nil { ncxPath = manifestItems.first { ($0.path as NSString).pathExtension.lowercased() == "ncx" }?.path }
        if ncxPath == nil { ncxPath = archive.filePaths.first { $0.lowercased().hasSuffix(".ncx") && !BooksArchivePaths.isJunk($0) } }
        guard let path = ncxPath, let data = archive.data(at: path), let root = BooksXML.parse(data),
              let navMap = root.firstDescendant("navmap") else { return [] }
        var entries: [TOCEntry] = []

        func walk(_ parent: BooksXMLElement, level: Int, depth: Int) {
            guard depth < 32 else { return }
            for point in parent.children(named: "navpoint") {
                let label = point.child("navlabel")
                let title = BooksText.collapse(label?.child("text")?.text ?? label?.text ?? "")
                let src = point.child("content")?.attr("src")
                var added = false
                if let src, !title.isEmpty, let target = resolveTarget(src, base: path, indexByPath: indexByPath) {
                    entries.append(TOCEntry(id: entries.count, title: title, level: level, index: target.index, fragment: target.fragment))
                    added = true
                }
                walk(point, level: added ? level + 1 : level, depth: depth + 1)
            }
        }
        walk(navMap, level: 0, depth: 0)
        return entries
    }

    private func fallbackTOC(archive: ZipArchive, chapters: [ReflowChapter]) -> [TOCEntry] {
        var entries: [TOCEntry] = []
        let bookTitle = metadata.title?.lowercased()
        for chapter in chapters where chapter.isLinear {
            guard let data = archive.data(at: chapter.href) else { continue }
            if let title = BooksEPUBPackage.documentTitle(data), title.lowercased() != bookTitle {
                entries.append(TOCEntry(id: entries.count, title: title, level: 0, index: chapter.index))
            }
        }
        if entries.isEmpty && chapters.count > 1 {
            for chapter in chapters where chapter.isLinear {
                entries.append(TOCEntry(id: entries.count, title: String(localized: "Chapter \(entries.count + 1)"), level: 0, index: chapter.index))
            }
        }
        return entries
    }

    static func documentTitle(_ data: Data) -> String? {
        let text = String(decoding: data.prefix(131_072), as: UTF8.self)
        for tag in ["h1", "h2", "h3", "title"] {
            let pattern = "<\(tag)(\\s[^>]*)?>([\\s\\S]*?)</\(tag)>"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let ns = text as NSString
            guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)), match.numberOfRanges >= 3 else { continue }
            let inner = ns.substring(with: match.range(at: 2))
            let stripped = inner.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            let title = BooksText.collapse(HTMLTextExtractor.decodeEntities(stripped))
            if !title.isEmpty { return String(title.prefix(200)) }
        }
        return nil
    }
}
