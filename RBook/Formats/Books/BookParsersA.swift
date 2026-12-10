import Foundation

nonisolated enum BookParsersA {
    static let all: [any DocumentParser.Type] = [
        BooksEPUBParser.self,
        BooksFB2Parser.self,
        BooksComicParser.self,
        BooksZipParser.self,
        BooksPDFParser.self
    ]

    static var claimedFormats: Set<BookFormat> {
        all.reduce(into: Set<BookFormat>()) { $0.formUnion($1.supportedFormats) }
    }
}
