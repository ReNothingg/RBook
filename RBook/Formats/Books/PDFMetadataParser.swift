import Foundation
import PDFKit
import CoreGraphics

nonisolated enum BooksPDFParser: DocumentParser {
    static var supportedFormats: Set<BookFormat> { [.pdf] }

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        try BooksExtraction.ensureReadable(url)
        guard let document = PDFDocument(url: url) else {
            throw DocumentError.corrupted(String(localized: "The PDF cannot be read."))
        }
        var unlocked = !document.isLocked
        if document.isLocked { unlocked = document.unlock(withPassword: "") }
        var metadata = BooksPDFMetadata.read(document, fileName: url.lastPathComponent, unlocked: unlocked)
        if unlocked, document.pageCount > 0, let page = document.page(at: 0),
           let image = BooksPDFRender.render(page: page, fitting: CGSize(width: 600, height: 850)) {
            metadata.coverImageData = ImageDownscaler.jpegData(from: image, quality: 0.85)
        }
        return metadata
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        try BooksExtraction.ensureReadable(url)
        let head = BooksExtraction.fileHead(url, count: 1024)
        if head.range(of: Data("%PDF".utf8)) == nil && PDFDocument(url: url) == nil {
            throw DocumentError.corrupted(String(localized: "The PDF cannot be read."))
        }
        return .pdf(url)
    }
}

nonisolated enum BooksPDFMetadata {
    static func read(_ document: PDFDocument, fileName: String, unlocked: Bool) -> BookMetadata {
        var metadata = BookMetadata()
        let attributes = document.documentAttributes ?? [:]
        func value(_ key: PDFDocumentAttribute) -> Any? {
            attributes[AnyHashable(key)] ?? attributes[AnyHashable(key.rawValue)]
        }
        func string(_ key: PDFDocumentAttribute) -> String? {
            if let s = value(key) as? String { return BooksText.nonEmpty(s.replacingOccurrences(of: "\u{0}", with: "")) }
            if let list = value(key) as? [String] { return BooksText.nonEmpty(list.joined(separator: ", ")) }
            return nil
        }
        if let title = string(.titleAttribute), !isJunkTitle(title, fileName: fileName) {
            metadata.title = title
        }
        if let author = string(.authorAttribute) {
            metadata.authors = splitAuthors(author)
        }
        if let subject = string(.subjectAttribute), subject.lowercased() != metadata.title?.lowercased(), !isJunkTitle(subject, fileName: fileName) {
            metadata.summary = subject
        }
        if let list = value(.keywordsAttribute) as? [String] {
            metadata.genres = BooksText.uniqueOrdered(list.flatMap { BooksText.splitList($0) })
        } else if let keywords = string(.keywordsAttribute) {
            metadata.genres = BooksText.uniqueOrdered(BooksText.splitList(keywords))
        }
        if let date = value(.creationDateAttribute) as? Date {
            let year = Calendar(identifier: .gregorian).component(.year, from: date)
            if year >= 1000 && year <= 2200 { metadata.year = String(year) }
        }
        let count = document.pageCount
        metadata.pageCount = count > 0 ? count : nil
        if unlocked { metadata.language = language(of: document) }
        return metadata
    }

    static func language(of document: PDFDocument) -> String? {
        guard let catalog = document.documentRef?.catalog else { return nil }
        var langRef: CGPDFStringRef?
        guard CGPDFDictionaryGetString(catalog, "Lang", &langRef), let langRef,
              let text = CGPDFStringCopyTextString(langRef) as String? else { return nil }
        return BooksText.nonEmpty(text)
    }

    static func splitAuthors(_ raw: String) -> [String] {
        var separators: Set<Character> = [";"]
        if !raw.contains(";") { separators.insert(",") }
        var parts: [String] = []
        for piece in raw.split(whereSeparator: { separators.contains($0) }) {
            for sub in String(piece).components(separatedBy: "&") {
                let andParts = sub.replacingOccurrences(of: "\\s+and\\s+", with: "\u{1}", options: [.regularExpression, .caseInsensitive])
                    .components(separatedBy: "\u{1}")
                parts.append(contentsOf: andParts)
            }
        }
        return BooksText.uniqueOrdered(parts).filter { !isJunkAuthor($0) }
    }

    static let junkAuthors: Set<String> = [
        "administrator", "admin", "user", "owner", "unknown", "author", "windows user", "microsoft", "microsoft office user",
        "default", "pc", "dell", "hp", "hp inc.", "lenovo", "acer", "asus", "pdf", "acrobat", "adobe", "anonymous", "test",
        "guest", "staff", "root", "local", "office", "компьютер", "пользователь", "администратор", "home", "customer", "client",
        "unregistered", "your name", "name", "me", "x"
    ]

    static func isJunkAuthor(_ author: String) -> Bool {
        let lower = author.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.count < 2 { return true }
        if junkAuthors.contains(lower) { return true }
        if lower.contains("@") || lower.contains("http") || lower.contains("www.") { return true }
        if lower.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace }) { return true }
        return false
    }

    static let junkTitles: Set<String> = [
        "untitled", "untitled document", "no title", "notitle", "title", "unknown", "document", "doc", "book", "pdf",
        "anonymous", "(anonymous)", "blank", "none", "new document", "powerpoint presentation", "presentation", "slide 1",
        "microsoft word", "word document", "print", "printout", "scan", "scanned document", "default", "draft", "file", "temp",
        "без названия", "документ", "новый документ"
    ]

    static let fileExtensions: Set<String> = [
        "doc", "docx", "pdf", "indd", "qxd", "qxp", "tex", "dvi", "ps", "rtf", "odt", "txt", "htm", "html", "wpd", "pages",
        "ppt", "pptx", "xls", "xlsx", "p65", "pm6", "fm", "eps", "cdr", "ai", "dot", "dotx", "xml", "tif", "tiff", "jpg",
        "jpeg", "png", "djvu", "epub", "mobi", "fb2", "key", "numbers", "psd", "lyx", "md", "mp", "pmd", "fdf", "xps", "wps"
    ]

    static func isJunkTitle(_ title: String, fileName: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.count < 2 { return true }
        if junkTitles.contains(lower) { return true }
        for prefix in ["microsoft word - ", "microsoft powerpoint - ", "microsoft excel - ", "microsoft word-", "word - ", "untitled-", "untitled ", "document "] where lower.hasPrefix(prefix) {
            return true
        }
        if lower.range(of: "^(untitled|document|doc|dokument|scan|img|image|page|file)[-_ ]?\\d*$", options: .regularExpression) != nil { return true }
        if lower.allSatisfy({ $0.isNumber || $0.isPunctuation || $0.isWhitespace || $0.isSymbol }) { return true }
        if lower.contains("\\") || lower.hasPrefix("/") || lower.range(of: "^[a-z]:", options: .regularExpression) != nil { return true }
        let ext = (lower as NSString).pathExtension
        if !ext.isEmpty, fileExtensions.contains(ext), !lower.contains(" ") || lower.hasSuffix(".\(ext)") {
            return true
        }
        if !lower.contains(" "), lower.count > 12, lower.contains("_") || lower.range(of: "^[a-z0-9]+[-_][a-z0-9-_]+$", options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-", options: .regularExpression) != nil { return true }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") { return true }
        let fileBase = (fileName as NSString).deletingPathExtension.lowercased()
        if !fileBase.isEmpty && lower == fileName.lowercased() { return true }
        return false
    }
}

nonisolated enum BooksPDFRender {
    static func displaySize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        let rotation = ((page.rotation % 360) + 360) % 360
        if rotation == 90 || rotation == 270 { return CGSize(width: box.height, height: box.width) }
        return box.size
    }

    static func render(page: PDFPage, fitting target: CGSize) -> CGImage? {
        guard let cgPage = page.pageRef else { return nil }
        let size = displaySize(of: page)
        guard size.width > 0, size.height > 0, target.width > 0, target.height > 0 else { return nil }
        let scale = min(target.width / size.width, target.height / size.height)
        let width = max(1, min(Int((size.width * scale).rounded()), 8192))
        let height = max(1, min(Int((size.height * scale).rounded()), 8192))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(true)
        context.scaleBy(x: CGFloat(width) / size.width, y: CGFloat(height) / size.height)
        let transform = cgPage.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true)
        context.concatenate(transform)
        context.clip(to: cgPage.getBoxRect(.cropBox))
        context.drawPDFPage(cgPage)
        return context.makeImage()
    }
}
