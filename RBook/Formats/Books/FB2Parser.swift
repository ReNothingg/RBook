import Foundation

nonisolated enum BooksFB2Parser: DocumentParser {
    static var supportedFormats: Set<BookFormat> { [.fb2] }

    static func readMetadata(from url: URL, format: BookFormat) throws -> BookMetadata {
        try BooksExtraction.ensureReadable(url)
        guard let raw = try loadFB2Data(url) else {
            return try BooksZipParser.readMetadata(from: url, format: .zip)
        }
        return BooksFB2Metadata.read(raw)
    }

    static func open(url: URL, format: BookFormat) throws -> OpenedDocument {
        try BooksExtraction.ensureReadable(url)
        guard let raw = try loadFB2Data(url) else {
            return try BooksZipParser.open(url: url, format: .zip)
        }
        return .reflowable(try BooksFB2Converter.makeDocument(from: raw))
    }

    static func loadFB2Data(_ url: URL) throws -> Data? {
        if ZipArchive.isZip(url) {
            let archive: ZipArchive
            do {
                archive = try ZipArchive(url: url)
            } catch {
                throw DocumentError.corrupted(String(localized: "The FB2 archive cannot be read."))
            }
            return try fb2Data(in: archive)
        }
        do {
            return try Data(contentsOf: url, options: .alwaysMapped)
        } catch {
            throw DocumentError.notFound
        }
    }

    static func fb2Data(in archive: ZipArchive) throws -> Data? {
        let files = archive.entries.filter { !$0.isDirectory && !BooksArchivePaths.isJunk($0.path) }
        let fb2 = files.filter { $0.path.lowercased().hasSuffix(".fb2") }
        if let entry = fb2.max(by: { $0.uncompressedSize < $1.uncompressedSize }) {
            return try archive.extract(entry)
        }
        if files.count == 1, let data = try? archive.extract(files[0]), looksLikeFB2(data) {
            return data
        }
        return nil
    }

    static func looksLikeFB2(_ data: Data) -> Bool {
        let head = data.prefix(4096)
        if BooksTextEncoding.isUTF16Family(head) {
            return BooksTextEncoding.decode(head, declared: nil).contains("FictionBook")
        }
        return String(decoding: head, as: UTF8.self).contains("FictionBook")
    }
}

nonisolated enum BooksFB2Metadata {
    static func read(_ raw: Data) -> BookMetadata {
        let source: Data = BooksTextEncoding.isUTF16Family(raw) ? BooksTextEncoding.utf8XMLData(raw) : raw
        let declared = BooksTextEncoding.declaredEncodingName(source).flatMap(BooksTextEncoding.encoding(named:))
        let endTag = Data("</description>".utf8)
        var descriptionEnd: Data.Index?
        let prefix: Data
        if let r = source.range(of: endTag) {
            descriptionEnd = r.upperBound
            var p = source.subdata(in: source.startIndex..<r.upperBound)
            p.append(Data("</FictionBook>".utf8))
            prefix = p
        } else {
            prefix = source
        }
        let xml = BooksTextEncoding.utf8XMLData(prefix)
        let builder = BooksFB2Converter.run(xml, mode: .metadata)
        var metadata = builder.metadata
        if !builder.descriptionCompleted {
            let sanitized = BooksXML.sanitize(xml)
            let retry = BooksFB2Converter.run(sanitized, mode: .metadata)
            if retry.descriptionCompleted || (retry.metadata.title != nil && metadata.title == nil) {
                metadata = retry.metadata
            }
        }
        if let coverID = builder.coverID {
            metadata.coverImageData = findBinary(id: coverID, in: source, from: descriptionEnd ?? source.startIndex, encoding: declared)
        }
        return metadata
    }

    static func findBinary(id: String, in source: Data, from start: Data.Index, encoding: String.Encoding?) -> Data? {
        let open = Data("<binary".utf8)
        let close = Data("</binary>".utf8)
        let target = id.lowercased()
        let decodedTarget = (id.removingPercentEncoding ?? id).lowercased()
        var searchStart = start
        while searchStart < source.endIndex, let r = source.range(of: open, in: searchStart..<source.endIndex) {
            let limit = source.index(r.upperBound, offsetBy: 2048, limitedBy: source.endIndex) ?? source.endIndex
            guard let gt = source[r.upperBound..<limit].firstIndex(of: UInt8(ascii: ">")) else {
                searchStart = r.upperBound
                continue
            }
            let tagBytes = source.subdata(in: r.lowerBound..<gt)
            let tag = encoding.flatMap { String(data: tagBytes, encoding: $0) } ?? String(decoding: tagBytes, as: UTF8.self)
            if let tagID = attributeValue("id", in: tag) {
                let lower = tagID.lowercased()
                if lower == target || lower == decodedTarget {
                    let contentStart = source.index(after: gt)
                    let end = source.range(of: close, in: contentStart..<source.endIndex)?.lowerBound ?? source.endIndex
                    let payload = source.subdata(in: contentStart..<end)
                    return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
                }
            }
            searchStart = gt
        }
        return nil
    }

    static func attributeValue(_ name: String, in tag: String) -> String? {
        guard let r = tag.range(of: "(^|\\s)\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*')", options: .regularExpression) else { return nil }
        let part = tag[r]
        guard let eq = part.firstIndex(of: "=") else { return nil }
        let value = part[part.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard value.count >= 2 else { return nil }
        return HTMLTextExtractor.decodeEntities(String(value.dropFirst().dropLast()))
    }
}
