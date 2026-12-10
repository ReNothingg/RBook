import Foundation
import CoreGraphics

nonisolated enum DocumentError: LocalizedError, Sendable {
    case unsupportedFormat(String)
    case corrupted(String)
    case encrypted
    case notFound
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let name):
            return String(localized: "This format is not supported: \(name)")
        case .corrupted(let reason):
            return String(localized: "The file appears to be damaged. \(reason)")
        case .encrypted:
            return String(localized: "The document is protected with DRM or a password.")
        case .notFound:
            return String(localized: "The file could not be found. It may have been moved or deleted.")
        case .accessDenied:
            return String(localized: "RBook has no permission to read this file.")
        }
    }
}

nonisolated protocol ResourceProvider: Sendable {
    func data(at path: String) -> Data?
    func mimeType(at path: String) -> String
}

nonisolated extension ResourceProvider {
    func mimeType(at path: String) -> String {
        MimeTypes.mimeType(forPath: path)
    }
}

nonisolated enum MimeTypes {
    static func mimeType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "html", "htm": return "text/html"
        case "xhtml", "xht", "xml": return "application/xhtml+xml"
        case "css": return "text/css"
        case "js": return "application/javascript"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "bmp": return "image/bmp"
        case "tif", "tiff": return "image/tiff"
        case "heic": return "image/heic"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "woff": return "font/woff"
        case "woff2": return "font/woff2"
        case "mp3": return "audio/mpeg"
        case "mp4", "m4v": return "video/mp4"
        case "m4a": return "audio/mp4"
        case "txt": return "text/plain"
        case "ncx": return "application/x-dtbncx+xml"
        case "opf": return "application/oebps-package+xml"
        default: return "application/octet-stream"
        }
    }
}

nonisolated final class InMemoryResourceProvider: ResourceProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data]
    private var types: [String: String]

    init(_ storage: [String: Data] = [:], types: [String: String] = [:]) {
        self.storage = storage
        self.types = types
    }

    func set(_ data: Data, at path: String, mimeType: String? = nil) {
        lock.lock()
        storage[path] = data
        if let mimeType { types[path] = mimeType }
        lock.unlock()
    }

    func data(at path: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[path]
    }

    func mimeType(at path: String) -> String {
        lock.lock()
        let t = types[path]
        lock.unlock()
        return t ?? MimeTypes.mimeType(forPath: path)
    }
}

nonisolated struct ReflowChapter: Sendable, Hashable, Identifiable {
    let index: Int
    let href: String
    let title: String?
    let isLinear: Bool

    var id: Int { index }

    init(index: Int, href: String, title: String? = nil, isLinear: Bool = true) {
        self.index = index
        self.href = href
        self.title = title
        self.isLinear = isLinear
    }
}

nonisolated struct TOCEntry: Sendable, Hashable, Identifiable {
    let id: Int
    let title: String
    let level: Int
    let index: Int
    let fragment: String?

    init(id: Int, title: String, level: Int, index: Int, fragment: String? = nil) {
        self.id = id
        self.title = title
        self.level = level
        self.index = index
        self.fragment = fragment
    }
}

nonisolated final class ReflowableDocument: Sendable {
    let metadata: BookMetadata
    let chapters: [ReflowChapter]
    let toc: [TOCEntry]
    let resources: any ResourceProvider
    let extraCSS: String?
    let isRightToLeft: Bool
    let language: String?

    init(metadata: BookMetadata, chapters: [ReflowChapter], toc: [TOCEntry], resources: any ResourceProvider, extraCSS: String? = nil, isRightToLeft: Bool = false, language: String? = nil) {
        self.metadata = metadata
        self.chapters = chapters
        self.toc = toc
        self.resources = resources
        self.extraCSS = extraCSS
        self.isRightToLeft = isRightToLeft
        self.language = language ?? metadata.language
    }

    func chapterHTML(_ index: Int) -> Data? {
        guard chapters.indices.contains(index) else { return nil }
        return resources.data(at: chapters[index].href)
    }
}

nonisolated protocol ImagePageLoader: Sendable {
    var pageCount: Int { get }
    func pageSize(at index: Int) -> CGSize?
    func image(at index: Int, maxPixelSize: CGFloat) -> CGImage?
    func text(at index: Int) -> String?
    func trimMemory()
}

nonisolated extension ImagePageLoader {
    func text(at index: Int) -> String? { nil }
    func trimMemory() {}
}

nonisolated final class ImagePageDocument: Sendable {
    let metadata: BookMetadata
    let loader: any ImagePageLoader
    let toc: [TOCEntry]
    let isRightToLeft: Bool

    init(metadata: BookMetadata, loader: any ImagePageLoader, toc: [TOCEntry] = [], isRightToLeft: Bool = false) {
        self.metadata = metadata
        self.loader = loader
        self.toc = toc
        self.isRightToLeft = isRightToLeft
    }

    var pageCount: Int { loader.pageCount }
}

nonisolated enum OpenedDocument: Sendable {
    case pdf(URL)
    case reflowable(ReflowableDocument)
    case imagePages(ImagePageDocument)
    case quickLook(URL)

    var renderer: RendererKind {
        switch self {
        case .pdf: .pdf
        case .reflowable: .reflowable
        case .imagePages: .imagePages
        case .quickLook: .quickLook
        }
    }
}

nonisolated protocol DocumentParser {
    static var supportedFormats: Set<BookFormat> { get }
    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata
    static func open(url: URL, format: BookFormat) throws -> OpenedDocument
}

nonisolated enum ParserRegistry {
    nonisolated(unsafe) static var parsers: [any DocumentParser.Type] = []

    static func parser(for format: BookFormat) -> (any DocumentParser.Type)? {
        parsers.first { $0.supportedFormats.contains(format) }
    }
}

nonisolated enum DocumentLoader {
    static func metadata(for url: URL, format: BookFormat) throws -> BookMetadata {
        guard let parser = ParserRegistry.parser(for: format) else {
            return BookMetadata()
        }
        return try parser.readMetadata(from: url, format: format)
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        if let parser = ParserRegistry.parser(for: format) {
            return try parser.open(url: url, format: format)
        }
        switch format.renderer {
        case .pdf: return .pdf(url)
        case .quickLook: return .quickLook(url)
        default: throw DocumentError.unsupportedFormat(format.displayName)
        }
    }

    @concurrent static func openAsync(url: URL, format: BookFormat) async throws -> OpenedDocument {
        try Task.checkCancellation()
        let document = try open(url: url, format: format)
        try Task.checkCancellation()
        return document
    }

    @concurrent static func metadataAsync(for url: URL, format: BookFormat) async throws -> BookMetadata {
        try metadata(for: url, format: format)
    }
}

nonisolated enum HTMLTextExtractor {
    static func plainText(fromHTML data: Data) -> String {
        let html = String(decoding: data, as: UTF8.self)
        return plainText(fromHTML: html)
    }

    static func plainText(fromHTML html: String) -> String {
        var s = html
        if let bodyStart = s.range(of: "<body", options: .caseInsensitive) {
            s = String(s[bodyStart.lowerBound...])
        }
        let patterns = [
            "<script[\\s\\S]*?</script>",
            "<style[\\s\\S]*?</style>",
            "<head[\\s\\S]*?</head>",
            "<!--[\\s\\S]*?-->"
        ]
        for p in patterns {
            s = s.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        s = s.replacingOccurrences(of: "<(br|/p|/div|/h[1-6]|/li|/tr|/section|/blockquote)[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "[ \\t\\u00A0]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ string: String) -> String {
        guard string.contains("&") else { return string }
        var result = ""
        result.reserveCapacity(string.count)
        var i = string.startIndex
        let named: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
            "mdash": "\u{2014}", "ndash": "\u{2013}", "laquo": "\u{00AB}", "raquo": "\u{00BB}",
            "hellip": "\u{2026}", "copy": "\u{00A9}", "reg": "\u{00AE}", "shy": "\u{00AD}",
            "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
            "bdquo": "\u{201E}", "middot": "\u{00B7}", "bull": "\u{2022}", "times": "\u{00D7}",
            "deg": "\u{00B0}", "euro": "\u{20AC}", "thinsp": "\u{2009}", "ensp": "\u{2002}", "emsp": "\u{2003}"
        ]
        while i < string.endIndex {
            let c = string[i]
            if c == "&", let semi = string[i...].prefix(12).firstIndex(of: ";") {
                let entity = String(string[string.index(after: i)..<semi])
                var replacement: String?
                if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                    if let code = UInt32(entity.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(code) {
                        replacement = String(Character(scalar))
                    }
                } else if entity.hasPrefix("#") {
                    if let code = UInt32(entity.dropFirst()), let scalar = Unicode.Scalar(code) {
                        replacement = String(Character(scalar))
                    }
                } else {
                    replacement = named[entity]
                }
                if let replacement {
                    result += replacement
                    i = string.index(after: semi)
                    continue
                }
            }
            result.append(c)
            i = string.index(after: i)
        }
        return result
    }

    static func escapeHTML(_ string: String) -> String {
        var s = string.replacingOccurrences(of: "&", with: "&amp;")
        s = s.replacingOccurrences(of: "<", with: "&lt;")
        s = s.replacingOccurrences(of: ">", with: "&gt;")
        s = s.replacingOccurrences(of: "\"", with: "&quot;")
        return s
    }
}
