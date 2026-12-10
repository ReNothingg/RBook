import XCTest
import UIKit
import PDFKit
@testable import RBook

@MainActor
final class PDFSpreadLayoutTests: XCTestCase {
    func testTypicalExtentIgnoresOversizedPages() {
        XCTAssertEqual(PDFReaderPageSizing.typicalExtent([600, 600, 1200, 600, 610], spread: 0.04), 610)
        XCTAssertEqual(PDFReaderPageSizing.typicalExtent([550, 1000, 1000] + Array(repeating: 480, count: 40), spread: 0.04), 480)
        XCTAssertEqual(PDFReaderPageSizing.typicalExtent([550, 1000, 1000] + Array(repeating: 480, count: 40), spread: 0.3), 550)
        XCTAssertEqual(PDFReaderPageSizing.typicalExtent([600], spread: 0.04), 600)
        XCTAssertNil(PDFReaderPageSizing.typicalExtent([], spread: 0.04))
    }

    func testWidePageDoesNotShrinkTwoPageVerticalLayout() async throws {
        let frames = try await layout(size: CGSize(width: 1376, height: 1032), paging: .vertical, page: 4)
        try assertFills(frames, leading: 4, trailing: 5, width: 1376)
    }

    func testWidePageKeepsBookScaleAndStaysOnSpine() async throws {
        let frames = try await layout(size: CGSize(width: 1376, height: 1032), paging: .horizontal, page: 0)
        let cover = try XCTUnwrap(frames[0])
        let wide = try XCTUnwrap(frames[1])
        XCTAssertEqual(cover.minX, 0, accuracy: 3)
        XCTAssertEqual(cover.maxX, 688, accuracy: 3)
        XCTAssertEqual(wide.minX, 688, accuracy: 3)
        XCTAssertEqual(wide.width, 1376, accuracy: 6)
    }

    func testChemistryLikeBookFitPage() async throws {
        let frames = try await layout(size: CGSize(width: 1180, height: 820), paging: .vertical, page: 4, zoom: .fitPage, widths: [550, 1000, 1000, 480] + Array(repeating: 480, count: 40), height: 620)
        let left = try XCTUnwrap(frames[4])
        let right = try XCTUnwrap(frames[5])
        XCTAssertEqual(left.maxX, 590, accuracy: 3)
        XCTAssertEqual(right.minX, 590, accuracy: 3)
        XCTAssertEqual(right.maxX - left.minX, 1180, accuracy: 4)
    }

    func testMarkupModeKeepsScale() async throws {
        let frames = try await layout(size: CGSize(width: 1180, height: 820), paging: .vertical, page: 4, zoom: .fitPage, widths: [550, 1000, 1000, 480] + Array(repeating: 480, count: 40), height: 620, markup: true)
        let left = try XCTUnwrap(frames[4])
        let right = try XCTUnwrap(frames[5])
        XCTAssertEqual(right.maxX - left.minX, 1180, accuracy: 4)
    }

    func testDoubleTapReturnsToFullScreenZoom() async throws {
        let frames = try await layout(size: CGSize(width: 1180, height: 820), paging: .vertical, page: 4, zoom: .fitPage, widths: [550, 1000, 1000, 480] + Array(repeating: 480, count: 40), height: 620, doubleTap: true)
        let left = try XCTUnwrap(frames[4])
        let right = try XCTUnwrap(frames[5])
        XCTAssertEqual(left.maxX, 590, accuracy: 3)
        XCTAssertEqual(right.maxX - left.minX, 1180, accuracy: 4)
    }

    func testWidePageDoesNotShrinkTwoPageHorizontalLayout() async throws {
        let frames = try await layout(size: CGSize(width: 1376, height: 1032), paging: .horizontal, page: 4, zoom: .fitWidth)
        try assertFills(frames, leading: 4, trailing: 5, width: 1376)
    }

    func testWidePageDoesNotShrinkSingleColumnLayout() async throws {
        let frames = try await layout(size: CGSize(width: 1032, height: 1376), paging: .vertical, page: 4)
        let page = try XCTUnwrap(frames[4])
        XCTAssertEqual(page.minX, 5, accuracy: 3)
        XCTAssertEqual(page.maxX, 1032 - 5, accuracy: 3)
    }

    func testSinglePageHorizontalLayoutStopsAtFitWidth() async throws {
        let frames = try await layout(size: CGSize(width: 820, height: 1180), paging: .horizontal, page: 4)
        let page = try XCTUnwrap(frames[4])
        XCTAssertEqual(page.width, 820 - 12, accuracy: 3)
    }

    private func assertFills(_ frames: [Int: CGRect], leading: Int, trailing: Int, width: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws {
        let left = try XCTUnwrap(frames[leading], file: file, line: line)
        let right = try XCTUnwrap(frames[trailing], file: file, line: line)
        XCTAssertEqual(left.maxX, width / 2, accuracy: 3, file: file, line: line)
        XCTAssertEqual(right.minX, width / 2, accuracy: 3, file: file, line: line)
        XCTAssertEqual(right.maxX - left.minX, width, accuracy: 3, file: file, line: line)
    }

    private func layout(size: CGSize, paging: PagingMode, page: Int, zoom: FixedZoomMode = .fitWidth, widths: [CGFloat]? = nil, height: CGFloat = 800, markup: Bool = false, doubleTap: Bool = false) async throws -> [Int: CGRect] {
        let widths = widths ?? (0..<10).map { $0 == 1 ? 1200 : 600 }
        let url = TestBooks.directory().appendingPathComponent("spread.pdf")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, CGRect(x: 0, y: 0, width: 600, height: 800), nil)
        for width in widths {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            UIGraphicsBeginPDFPageWithInfo(bounds, nil)
            UIColor.systemBlue.setFill()
            UIRectFill(bounds.insetBy(dx: 2, dy: 2))
        }
        UIGraphicsEndPDFContext()
        try (data as Data).write(to: url)
        let host = TestReaderHost()
        host.appearance.fixed.paging = paging
        host.appearance.fixed.zoomMode = zoom
        host.appearance.fixed.twoPagesInLandscape = true
        host.appearance.fixed.skipCover = false
        let engine = PDFReaderEngine(url: url, book: TestBooks.book(format: .pdf), host: host, appearance: host.appearance)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let controller = engine.controller
        controller.container.frame = CGRect(origin: .zero, size: size)
        root.view.addSubview(controller.container)
        defer {
            engine.prepareForClose()
            window.isHidden = true
        }
        let configured = await TestBooks.until { controller.isConfigured }
        XCTAssertTrue(configured)
        try await Task.sleep(for: .milliseconds(300))
        controller.navigate(to: controller.makeLocator(index: page, offset: 0), animated: false)
        try await Task.sleep(for: .milliseconds(500))
        let auto = try XCTUnwrap(controller.lastAutoScale)
        XCTAssertEqual(controller.pdfView.minScaleFactor, auto, accuracy: 0.001)
        XCTAssertEqual(controller.pdfView.scaleFactor, auto, accuracy: 0.001)
        controller.pdfView.scaleFactor = auto / 2
        XCTAssertEqual(controller.pdfView.scaleFactor, auto, accuracy: 0.001)
        let zoomScrollViews = PDFReaderViewTree.allScrollViews(in: controller.pdfView).filter {
            $0.maximumZoomScale > $0.minimumZoomScale
        }
        XCTAssertFalse(zoomScrollViews.isEmpty)
        for scrollView in zoomScrollViews {
            XCTAssertFalse(scrollView.bouncesZoom)
        }
        if doubleTap {
            let recognizer = try XCTUnwrap(PDFReaderViewTree.gestureRecognizers(in: controller.pdfView).first { $0.name == "com.apple.PDFKit.DoubleTap" })
            let targets = String(recognizer.description.prefix { $0 != "\n" })
            XCTAssertTrue(targets.contains("action=handleZoomDoubleTap:"))
            XCTAssertFalse(targets.contains("action=handleGesture:"))
            let point = CGPoint(x: 300, y: 300)
            controller.toggleZoom(at: point)
            XCTAssertEqual(controller.pdfView.scaleFactor, auto * 2, accuracy: 0.001)
            controller.toggleZoom(at: point)
            XCTAssertEqual(controller.pdfView.scaleFactor, auto, accuracy: 0.001)
            try await Task.sleep(for: .milliseconds(300))
        }
        if markup {
            let before = controller.pdfView.scaleFactor
            controller.pdfView.isInMarkupMode = true
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertEqual(controller.pdfView.scaleFactor, before, accuracy: 0.001)
        }
        controller.pdfView.layoutIfNeeded()
        let document = try XCTUnwrap(controller.document)
        var frames: [Int: CGRect] = [:]
        for index in 0..<document.pageCount {
            guard let pdfPage = document.page(at: index) else { continue }
            let content = controller.originalBox(for: pdfPage, index: index)
            frames[index] = controller.container.convert(controller.pdfView.convert(content, from: pdfPage), from: controller.pdfView)
        }
        return frames
    }
}
