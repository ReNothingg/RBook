import Foundation

nonisolated enum DocsLegacyParser: DocumentParser {
    static let supportedFormats: Set<BookFormat> = [.doc, .chm]

    enum Flavor {
        case wordBinary
        case rtf
        case html
        case ooxml
        case other
    }

    static func flavor(of url: URL) throws -> Flavor {
        let head = try DocsFile.readPrefix(url, maxBytes: 2048)
        if DocsFile.isCompoundFile(head) { return .wordBinary }
        if DocsRTFInfo.isRTF(head) { return .rtf }
        if ZipArchive.isZip(head) { return .ooxml }
        let text = String(decoding: head.prefix(1024), as: UTF8.self).lowercased()
        if text.contains("<html") || text.contains("<!doctype html") || (text.contains("<body") && text.contains("<p")) {
            return .html
        }
        return .other
    }

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentError.notFound }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw DocumentError.accessDenied }
        guard format == .doc else { return BookMetadata() }
        switch try flavor(of: url) {
        case .rtf:
            var meta = (try? DocsRTFParser.readMetadata(from: url, format: .rtf)) ?? BookMetadata()
            meta.title = nil
            return meta
        case .ooxml:
            var meta = (try? DocsDOCXParser.readMetadata(from: url, format: .docx)) ?? BookMetadata()
            meta.title = nil
            return meta
        default:
            return BookMetadata()
        }
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentError.notFound }
        guard FileManager.default.isReadableFile(atPath: url.path) else { throw DocumentError.accessDenied }
        guard format == .doc else { return .quickLook(url) }
        let kind = try flavor(of: url)
        do {
            switch kind {
            case .wordBinary:
                return .reflowable(try DocsWordBinary.document(url: url))
            case .rtf:
                return try DocsRTFParser.open(url: url, format: .rtf)
            case .ooxml:
                return try DocsDOCXParser.open(url: url, format: .docx)
            case .html:
                return try DocsHTMLParser.open(url: url, format: .html)
            case .other:
                return .quickLook(url)
            }
        } catch DocumentError.encrypted {
            throw DocumentError.encrypted
        } catch {
            return .quickLook(url)
        }
    }
}
