import Foundation
import CoreGraphics

nonisolated final class DjVuDocument: @unchecked Sendable {
    private enum PageSource {
        case form(DjVuFileBytes, DjVuChunk)
        case component(Int)
    }

    let url: URL
    private let mainFile: DjVuFileBytes
    private let directory: DjVuDirectory?
    private let baseURL: URL
    private let pages: [PageSource]
    private let navigation: DjVuChunkRef?
    private let componentIndexByID: [String: Int]
    private let pageIndexByName: [String: Int]
    private let lock = NSLock()
    private var sideFiles: [String: DjVuFileBytes?] = [:]
    private var infoCache: [Int: DjVuPageInfo?] = [:]
    private var dictionaryCache: [String: DjVuJB2Dictionary] = [:]
    private var dictionaryOrder: [String] = []
    private var dictionaryBytes = 0
    private var dictionaryLocks: [String: NSLock] = [:]
    private var pageCache: [Int: DjVuDecodedPage] = [:]
    private var pageOrder: [Int] = []
    private var pageBytes = 0
    private var pageLocks: [Int: NSLock] = [:]
    private static let dictionaryBudget = 96 * 1024 * 1024
    private static let pageBudget = 80 * 1024 * 1024

    var pageCount: Int { pages.count }

    private init(url: URL, mainFile: DjVuFileBytes, directory: DjVuDirectory?, pages: [PageSource], navigation: DjVuChunkRef?) {
        self.url = url
        self.mainFile = mainFile
        self.directory = directory
        self.baseURL = url.deletingLastPathComponent()
        self.pages = pages
        self.navigation = navigation
        var index: [String: Int] = [:]
        if let directory {
            for (i, component) in directory.components.enumerated() {
                if index[component.id] == nil { index[component.id] = i }
            }
            for (i, component) in directory.components.enumerated() where index[component.name] == nil {
                index[component.name] = i
            }
        }
        self.componentIndexByID = index
        var names: [String: Int] = [:]
        if let directory {
            var pageNumber = 0
            for component in directory.components where component.kind == .page {
                for key in [component.id, component.name, component.title] where names[key] == nil {
                    names[key] = pageNumber
                }
                pageNumber += 1
            }
        }
        self.pageIndexByName = names
    }

    static func open(url: URL) throws -> DjVuDocument {
        let file = try DjVuFileBytes(url: url)
        guard let top = DjVuIFF.topForm(in: file) else {
            throw DocumentError.corrupted("This is not a DjVu file.")
        }
        switch top.formType {
        case "DJVU", "PM44", "BM44":
            return DjVuDocument(url: url, mainFile: file, directory: nil, pages: [.form(file, top)], navigation: nil)
        case "DJVM":
            let children = DjVuIFF.children(of: top, in: file)
            let navigation = children.first { $0.id == "NAVM" }.map { DjVuChunkRef(file: file, chunk: $0) }
            if let dirm = children.first(where: { $0.id == "DIRM" }) {
                let directory = try DjVuDirectory.parse(file.bytes(dirm.start, dirm.length))
                var pages: [PageSource] = []
                for (i, component) in directory.components.enumerated() where component.kind == .page {
                    pages.append(.component(i))
                }
                return DjVuDocument(url: url, mainFile: file, directory: directory, pages: pages, navigation: navigation)
            }
            let pages = children.filter { $0.id == "FORM" && $0.formType == "DJVU" }.map { PageSource.form(file, $0) }
            return DjVuDocument(url: url, mainFile: file, directory: nil, pages: pages, navigation: navigation)
        default:
            throw DocumentError.unsupportedFormat("DjVu \(top.formType ?? "")")
        }
    }

    private func sideFile(named name: String) -> DjVuFileBytes? {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.contains("/"), !cleaned.contains("\\"), cleaned != "..", cleaned != "." else { return nil }
        lock.lock()
        if let cached = sideFiles[cleaned] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let fileURL = baseURL.appendingPathComponent(cleaned)
        let loaded = try? DjVuFileBytes(url: fileURL)
        lock.lock()
        sideFiles[cleaned] = loaded
        lock.unlock()
        return loaded
    }

    private func componentForm(_ index: Int) -> (DjVuFileBytes, DjVuChunk)? {
        guard let directory, directory.components.indices.contains(index) else { return nil }
        let component = directory.components[index]
        if directory.isBundled {
            guard let form = DjVuIFF.topForm(in: mainFile, at: component.offset) ?? DjVuIFF.topForm(in: mainFile, at: component.offset + 4) else { return nil }
            return (mainFile, form)
        }
        guard let file = sideFile(named: component.id), let form = DjVuIFF.topForm(in: file) else { return nil }
        return (file, form)
    }

    private func includeForm(_ id: String) -> (DjVuFileBytes, DjVuChunk)? {
        if let index = componentIndexByID[id] {
            return componentForm(index)
        }
        guard let file = sideFile(named: id), let form = DjVuIFF.topForm(in: file) else { return nil }
        return (file, form)
    }

    private func pageForm(_ index: Int) -> (DjVuFileBytes, DjVuChunk)? {
        guard pages.indices.contains(index) else { return nil }
        switch pages[index] {
        case .form(let file, let chunk): return (file, chunk)
        case .component(let i): return componentForm(i)
        }
    }

    func parts(forPage index: Int) -> DjVuPageParts? {
        guard let (file, form) = pageForm(index) else { return nil }
        var parts = DjVuPageParts()
        if form.formType == "PM44" || form.formType == "BM44" {
            parts.isPhotoForm = true
            for chunk in DjVuIFF.children(of: form, in: file) where chunk.id == "PM44" || chunk.id == "BM44" {
                parts.background44.append(DjVuChunkRef(file: file, chunk: chunk))
            }
            return parts
        }
        var visited = Set<String>()
        collect(file: file, form: form, into: &parts, visited: &visited, depth: 0)
        return parts
    }

    private func collect(file: DjVuFileBytes, form: DjVuChunk, into parts: inout DjVuPageParts, visited: inout Set<String>, depth: Int) {
        for chunk in DjVuIFF.children(of: form, in: file) {
            let ref = DjVuChunkRef(file: file, chunk: chunk)
            switch chunk.id {
            case "INFO":
                if parts.info == nil { parts.info = DjVuPageInfo.parse(file.bytes(chunk.start, min(chunk.length, 10))) }
            case "Sjbz":
                if parts.mask == nil { parts.mask = ref }
            case "Smmr":
                if parts.mmrMask == nil { parts.mmrMask = ref }
            case "Djbz":
                if parts.dictionary == nil { parts.dictionary = ref }
            case "BG44":
                parts.background44.append(ref)
            case "FG44":
                parts.foreground44.append(ref)
            case "BGjp":
                if parts.backgroundJPEG == nil { parts.backgroundJPEG = ref }
            case "FGjp":
                if parts.foregroundJPEG == nil { parts.foregroundJPEG = ref }
            case "BG2k":
                if parts.backgroundJ2K == nil { parts.backgroundJ2K = ref }
            case "FG2k":
                if parts.foregroundJ2K == nil { parts.foregroundJ2K = ref }
            case "FGbz":
                if parts.foregroundPalette == nil { parts.foregroundPalette = ref }
            case "TXTa", "TXTz":
                if parts.text == nil { parts.text = ref }
            case "ANTa", "ANTz", "METa", "METz":
                parts.annotations.append(ref)
            case "INCL":
                guard depth < 8 else { continue }
                let id = DjVuText.decodeString(file.bytes(chunk.start, min(chunk.length, 1024)))
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
                guard !id.isEmpty, !visited.contains(id) else { continue }
                visited.insert(id)
                if let (includeFile, includeForm) = includeForm(id) {
                    collect(file: includeFile, form: includeForm, into: &parts, visited: &visited, depth: depth + 1)
                }
            default:
                continue
            }
        }
    }

    func info(forPage index: Int) -> DjVuPageInfo? {
        lock.lock()
        if let cached = infoCache[index] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let info = computeInfo(index)
        lock.lock()
        infoCache[index] = info
        lock.unlock()
        return info
    }

    private func computeInfo(_ index: Int) -> DjVuPageInfo? {
        guard let (file, form) = pageForm(index) else { return nil }
        var firstIW44: DjVuChunk?
        for chunk in DjVuIFF.children(of: form, in: file) {
            if chunk.id == "INFO" {
                return DjVuPageInfo.parse(file.bytes(chunk.start, min(chunk.length, 10)))
            }
            if firstIW44 == nil && (chunk.id == "BG44" || chunk.id == "PM44" || chunk.id == "BM44") {
                firstIW44 = chunk
            }
        }
        if let chunk = firstIW44, let size = DjVuIW44Image.headerSize(file.bytes(chunk.start, min(chunk.length, 16))) {
            return DjVuPageInfo(width: size.width, height: size.height)
        }
        return nil
    }

    func dictionary(for ref: DjVuChunkRef) throws -> DjVuJB2Dictionary {
        let key = ref.cacheKey
        lock.lock()
        if let cached = dictionaryCache[key] {
            if let position = dictionaryOrder.firstIndex(of: key) {
                dictionaryOrder.remove(at: position)
                dictionaryOrder.append(key)
            }
            lock.unlock()
            return cached
        }
        let keyLock: NSLock
        if let existing = dictionaryLocks[key] {
            keyLock = existing
        } else {
            keyLock = NSLock()
            dictionaryLocks[key] = keyLock
        }
        lock.unlock()
        keyLock.lock()
        defer { keyLock.unlock() }
        lock.lock()
        if let cached = dictionaryCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let dictionary = try DjVuJB2Decoder.decodeDictionary(ref.payload(), dictionary: { nil })
        lock.lock()
        dictionaryCache[key] = dictionary
        dictionaryOrder.append(key)
        dictionaryBytes += dictionary.byteCost
        while dictionaryBytes > Self.dictionaryBudget && dictionaryOrder.count > 1 {
            let evicted = dictionaryOrder.removeFirst()
            if let removed = dictionaryCache.removeValue(forKey: evicted) {
                dictionaryBytes -= removed.byteCost
            }
        }
        lock.unlock()
        return dictionary
    }

    func decodedPage(at index: Int) -> DjVuDecodedPage? {
        guard pages.indices.contains(index) else { return nil }
        lock.lock()
        if let cached = pageCache[index] {
            touchPage(index)
            lock.unlock()
            return cached
        }
        let keyLock: NSLock
        if let existing = pageLocks[index] {
            keyLock = existing
        } else {
            keyLock = NSLock()
            pageLocks[index] = keyLock
        }
        lock.unlock()
        keyLock.lock()
        defer { keyLock.unlock() }
        lock.lock()
        if let cached = pageCache[index] {
            touchPage(index)
            lock.unlock()
            return cached
        }
        lock.unlock()
        guard let parts = parts(forPage: index),
              let page = DjVuRenderer.decode(parts: parts, dictionaryProvider: { try self.dictionary(for: $0) }) else {
            return nil
        }
        guard page.byteCost <= Self.pageBudget / 2 else { return page }
        lock.lock()
        pageCache[index] = page
        pageOrder.append(index)
        pageBytes += page.byteCost
        while pageBytes > Self.pageBudget, pageOrder.count > 1 {
            let evicted = pageOrder.removeFirst()
            if let removed = pageCache.removeValue(forKey: evicted) {
                pageBytes -= removed.byteCost
            }
        }
        lock.unlock()
        return page
    }

    func purgeDecodedPages() {
        lock.lock()
        pageCache.removeAll()
        pageOrder.removeAll()
        pageBytes = 0
        dictionaryCache.removeAll()
        dictionaryOrder.removeAll()
        dictionaryBytes = 0
        lock.unlock()
    }

    private func touchPage(_ index: Int) {
        if let position = pageOrder.firstIndex(of: index), position != pageOrder.count - 1 {
            pageOrder.remove(at: position)
            pageOrder.append(index)
        }
    }

    func pageIndex(forLink link: String) -> Int? {
        var target = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = target.firstIndex(of: "#") {
            target = String(target[target.index(after: hash)...])
        }
        target = target.removingPercentEncoding ?? target
        guard !target.isEmpty, pageCount > 0 else { return nil }
        if let page = pageIndexByName[target] {
            return page
        }
        if target.hasPrefix("+") || target.hasPrefix("-"), let delta = Int(target.dropFirst()) {
            let value = target.hasPrefix("+") ? delta : -delta
            return max(0, min(pageCount - 1, value))
        }
        if let number = Int(target) {
            return max(0, min(pageCount - 1, number - 1))
        }
        return nil
    }

    func tableOfContents() -> [TOCEntry] {
        guard let navigation else { return [] }
        let bookmarks = DjVuNavigation.bookmarks(from: navigation)
        var entries: [TOCEntry] = []
        entries.reserveCapacity(bookmarks.count)
        var lastPage = 0
        for bookmark in bookmarks {
            let page = pageIndex(forLink: bookmark.url) ?? lastPage
            lastPage = page
            let title = bookmark.title.isEmpty ? String(localized: "Page \(page + 1)") : bookmark.title
            entries.append(TOCEntry(id: entries.count, title: title, level: bookmark.level, index: page))
        }
        return entries
    }

    func pageTitle(at index: Int) -> String? {
        guard let directory, pages.indices.contains(index), case .component(let i) = pages[index] else { return nil }
        let component = directory.components[i]
        return component.title != component.id ? component.title : nil
    }

    func metadataDictionary() -> [String: String] {
        var refs: [DjVuChunkRef] = []
        if let directory {
            for (i, component) in directory.components.enumerated() where component.kind == .sharedAnnotations {
                guard let (file, form) = componentForm(i) else { continue }
                for chunk in DjVuIFF.children(of: form, in: file) where ["ANTa", "ANTz", "METa", "METz"].contains(chunk.id) {
                    refs.append(DjVuChunkRef(file: file, chunk: chunk))
                }
            }
        }
        if pageCount > 0, let parts = parts(forPage: 0) {
            refs.append(contentsOf: parts.annotations)
        }
        return DjVuAnnotations.metadata(from: refs)
    }
}
