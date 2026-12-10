import Foundation
import UIKit
import PencilKit
import XCTest
@testable import RBook

@MainActor
enum TestBooks {
    static func directory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func book(format: BookFormat) -> Book {
        Book(source: .documents(relativePath: "test.\(format.fileExtensions[0])"), origin: .imported, fileName: "test.\(format.fileExtensions[0])", format: format, fileSize: 10, fileModifiedAt: nil, fingerprint: "test")
    }

    static func pdf() throws -> URL {
        let url = directory().appendingPathComponent("stability.pdf")
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 600, height: 800))
        let data = renderer.pdfData { context in
            for page in 0..<12 {
                context.beginPage()
                let text = "PDF stability page \(page + 1)\n" + String(repeating: "Text for stability testing. ", count: 70)
                (text as NSString).draw(in: CGRect(x: 40, y: 40, width: 520, height: 720), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        try data.write(to: url)
        return url
    }

    static func drawing(y: CGFloat) -> PKDrawing {
        let points = [CGPoint(x: 10, y: y), CGPoint(x: 100, y: y)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) / 10, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: .now))])
    }

    static func until(timeout: Double = 12, _ predicate: () -> Bool) async -> Bool {
        let deadline = CACurrentMediaTime() + timeout
        while CACurrentMediaTime() < deadline {
            if predicate() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return predicate()
    }

    nonisolated static func drain(_ queue: DispatchQueue) async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    @concurrent nonisolated static func wait(_ semaphore: DispatchSemaphore) async -> Bool {
        waitSynchronously(semaphore)
    }

    nonisolated private static func waitSynchronously(_ semaphore: DispatchSemaphore) -> Bool {
        semaphore.wait(timeout: .now() + 5) == .success
    }

    static func liveReflow() async throws -> (ReflowReaderEngine, TestReaderHost, UIWindow) {
        let host = TestReaderHost()
        var files: [String: Data] = [:]
        let chapters = (0..<3).map { index in
            let href = "chapter-\(index).html"
            files[href] = Data(html(index: index).utf8)
            return ReflowChapter(index: index, href: href, title: "Chapter \(index + 1)")
        }
        let document = ReflowableDocument(metadata: BookMetadata(), chapters: chapters, toc: [], resources: InMemoryResourceProvider(files))
        let engine = ReflowReaderEngine(document: document, book: book(format: .epub), host: host, appearance: host.appearance)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        engine.container.frame = window.bounds
        engine.container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.addSubview(engine.container)
        controller.view.layoutIfNeeded()
        engine.container.layoutIfNeeded()
        guard await until({ engine.isLoaded && engine.status.isReady }) else {
            engine.prepareForClose()
            window.isHidden = true
            throw NSError(domain: "ReflowTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "The generated chapter did not become ready"])
        }
        return (engine, host, window)
    }

    static func html(index: Int) -> String {
        let paragraphs = (0..<50).map { "<p>Paragraph \($0), chapter \(index + 1). " + String(repeating: "Book stability and page navigation. ", count: 8) + "</p>" }.joined()
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"/><title>Stability</title></head><body><h1>Chapter \(index + 1)</h1>\(paragraphs)</body></html>"
    }

    static func corpus() throws -> [(BookFormat, URL)] {
        let root = directory()
        let text = String(repeating: "Chapter one\n\nA book for stability testing.\n\n", count: 80)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
            ("Comic stability page" as NSString).draw(at: CGPoint(x: 40, y: 80), withAttributes: [.font: UIFont.systemFont(ofSize: 30), .foregroundColor: UIColor.black])
        }
        let epub = zip([
            ("mimetype", Data("application/epub+zip".utf8)),
            ("META-INF/container.xml", Data("<?xml version=\"1.0\"?><container xmlns=\"urn:oasis:names:tc:opendocument:xmlns:container\" version=\"1.0\"><rootfiles><rootfile full-path=\"book.opf\" media-type=\"application/oebps-package+xml\"/></rootfiles></container>".utf8)),
            ("book.opf", Data("<?xml version=\"1.0\"?><package xmlns=\"http://www.idpf.org/2007/opf\" version=\"2.0\" unique-identifier=\"id\"><metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>Stability</dc:title><dc:language>en</dc:language><dc:identifier id=\"id\">test</dc:identifier></metadata><manifest><item id=\"c1\" href=\"chapter.html\" media-type=\"text/html\"/></manifest><spine><itemref idref=\"c1\"/></spine></package>".utf8)),
            ("chapter.html", Data(html(index: 0).utf8))
        ])
        let fb2 = "<?xml version=\"1.0\"?><FictionBook xmlns=\"http://www.gribuser.ru/xml/fictionbook/2.0\"><description><title-info><book-title>Stability</book-title><lang>en</lang></title-info></description><body><section><title><p>Chapter</p></title><p>Book stability text.</p></section></body></FictionBook>"
        let docx = zip([("word/document.xml", Data("<?xml version=\"1.0\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body><w:p><w:r><w:t>Book stability text.</w:t></w:r></w:p></w:body></w:document>".utf8))])
        let odt = zip([("mimetype", Data("application/vnd.oasis.opendocument.text".utf8)), ("content.xml", Data("<?xml version=\"1.0\"?><office:document-content xmlns:office=\"urn:oasis:names:tc:opendocument:xmlns:office:1.0\" xmlns:text=\"urn:oasis:names:tc:opendocument:xmlns:text:1.0\"><office:body><office:text><text:p>Book stability text.</text:p></office:text></office:body></office:document-content>".utf8))])
        var djvu = Data("AT&TFORM".utf8)
        djvu.append(contentsOf: [0, 0, 0, 22])
        djvu.append(Data("DJVUINFO".utf8))
        djvu.append(contentsOf: [0, 0, 0, 10, 2, 88, 3, 32, 26, 0, 44, 1, 22, 1])
        let entries: [(BookFormat, String, Data)] = [
            (.txt, "txt", Data(text.utf8)), (.html, "html", Data(html(index: 0).utf8)),
            (.markdown, "md", Data(("# Stability\n\n" + text).utf8)),
            (.fb2, "fb2", Data(fb2.utf8)), (.epub, "epub", epub),
            (.docx, "docx", docx), (.odt, "odt", odt),
            (.rtf, "rtf", Data("{\\rtf1\\ansi Book stability text.\\par Another paragraph.}".utf8)),
            (.cbz, "cbz", zip([("001.png", image), ("002.png", image), ("003.png", image)])),
            (.djvu, "djvu", djvu)
        ]
        var result: [(BookFormat, URL)] = []
        for (format, ext, data) in entries {
            let url = root.appendingPathComponent("stability.\(ext)")
            try data.write(to: url)
            result.append((format, url))
        }
        result.append((.pdf, try pdf()))
        return result
    }

    static func zip(_ entries: [(String, Data)]) -> Data {
        var output = Data()
        var directory = Data()
        for (name, body) in entries {
            let encoded = Data(name.utf8)
            let offset = output.count
            var crc: UInt32 = .max
            for byte in body {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xEDB88320) }
            }
            crc = ~crc
            append(0x04034B50, to: &output)
            append16(20, to: &output)
            append16(0x800, to: &output)
            for _ in 0..<3 { append16(0, to: &output) }
            append(crc, to: &output)
            append(UInt32(body.count), to: &output)
            append(UInt32(body.count), to: &output)
            append16(UInt16(encoded.count), to: &output)
            append16(0, to: &output)
            output.append(encoded)
            output.append(body)
            append(0x02014B50, to: &directory)
            append16(20, to: &directory)
            append16(20, to: &directory)
            append16(0x800, to: &directory)
            for _ in 0..<3 { append16(0, to: &directory) }
            append(crc, to: &directory)
            append(UInt32(body.count), to: &directory)
            append(UInt32(body.count), to: &directory)
            append16(UInt16(encoded.count), to: &directory)
            for _ in 0..<4 { append16(0, to: &directory) }
            append(0, to: &directory)
            append(UInt32(offset), to: &directory)
            directory.append(encoded)
        }
        let offset = output.count
        output.append(directory)
        append(0x06054B50, to: &output)
        append16(0, to: &output)
        append16(0, to: &output)
        append16(UInt16(entries.count), to: &output)
        append16(UInt16(entries.count), to: &output)
        append(UInt32(directory.count), to: &output)
        append(UInt32(offset), to: &output)
        append16(0, to: &output)
        return output
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        var value = value.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }

    private static func append16(_ value: UInt16, to data: inout Data) {
        var value = value.littleEndian
        withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
    }
}

nonisolated final class TestImageLoader: ImagePageLoader, Sendable {
    let pageCount = 1
    func pageSize(at index: Int) -> CGSize? { CGSize(width: 600, height: 800) }
    func image(at index: Int, maxPixelSize: CGFloat) -> CGImage? { nil }
}
