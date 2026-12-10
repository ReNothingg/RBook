import Foundation
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

nonisolated enum FileLocations {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var applicationSupport: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("RBook", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var libraryFile: URL { applicationSupport.appendingPathComponent("library.json") }

    static var covers: URL {
        let url = applicationSupport.appendingPathComponent("Covers", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static func cover(for bookID: UUID) -> URL {
        covers.appendingPathComponent(bookID.uuidString + ".jpg")
    }

    static var drawings: URL {
        let url = applicationSupport.appendingPathComponent("Drawings", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static func drawingsDirectory(for bookID: UUID) -> URL {
        let url = drawings.appendingPathComponent(bookID.uuidString, isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static func pageDrawingURL(bookID: UUID, pageIndex: Int) -> URL {
        drawingsDirectory(for: bookID).appendingPathComponent("page-\(pageIndex).drawing")
    }

    static func notebookDirectory(for bookID: UUID) -> URL {
        let url = drawingsDirectory(for: bookID).appendingPathComponent("Notebook", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var books: URL {
        let url = documents.appendingPathComponent("Books", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var downloads: URL {
        let url = documents.appendingPathComponent("Downloads", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var inbox: URL { documents.appendingPathComponent("Inbox", isDirectory: true) }

    static var backups: URL {
        let url = documents.appendingPathComponent("Backups", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static var cache: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("RBook", isDirectory: true)
        ensureDirectory(url)
        return url
    }

    static let excludedDocumentFolders: Set<String> = ["Backups", ".Trash", ".RBook"]

    static func ensureDirectory(_ url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }

    static func relativePath(of url: URL, inside root: URL) -> String? {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard path == rootPath || path.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else { return nil }
        var rel = String(path.dropFirst(rootPath.count))
        while rel.hasPrefix("/") { rel.removeFirst() }
        return rel
    }

    static func uniqueURL(for fileName: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let lower = fileName.lowercased()
        var base = (fileName as NSString).deletingPathExtension
        var ext = (fileName as NSString).pathExtension
        for compound in [".fb2.zip", ".epub.zip"] where lower.hasSuffix(compound) {
            base = String(fileName.dropLast(compound.count))
            ext = String(compound.dropFirst())
        }
        var n = 2
        repeat {
            candidate = directory.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        } while FileManager.default.fileExists(atPath: candidate.path)
        return candidate
    }

    static func fingerprint(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        var hasher = SHA256()
        try? handle.seek(toOffset: 0)
        if let head = try? handle.read(upToCount: 65536) { hasher.update(data: head) }
        if size > 131072 {
            try? handle.seek(toOffset: size - 65536)
            if let tail = try? handle.read(upToCount: 65536) { hasher.update(data: tail) }
        }
        let digest = hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
        return "\(size)-\(digest)"
    }
}

nonisolated final class ScopedFileAccess: @unchecked Sendable {
    let url: URL
    private let scopedURLs: [URL]

    init(url: URL, scopedURLs: [URL]) {
        self.url = url
        self.scopedURLs = scopedURLs
    }

    deinit {
        for scoped in scopedURLs {
            scoped.stopAccessingSecurityScopedResource()
        }
    }
}

nonisolated enum ImageDownscaler {
    static func jpegThumbnail(from data: Data, maxPixelSize: Int = 900, quality: Double = 0.82) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return jpegThumbnail(source: source, maxPixelSize: maxPixelSize, quality: quality)
    }

    static func jpegThumbnail(source: CGImageSource, maxPixelSize: Int, quality: Double) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return jpegData(from: image, quality: quality)
    }

    static func jpegData(from image: CGImage, quality: Double = 0.82) -> Data? {
        let output = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return output as Data
    }
}
