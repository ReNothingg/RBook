import Foundation

nonisolated enum BookParsersB {
    static let all: [any DocumentParser.Type] = [
        DocsTXTParser.self,
        DocsHTMLParser.self,
        DocsMarkdownParser.self,
        DocsRTFParser.self,
        DocsDOCXParser.self,
        DocsODTParser.self,
        DocsMOBIParser.self,
        DocsLegacyParser.self
    ]
}
