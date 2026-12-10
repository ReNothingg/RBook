import XCTest
import UIKit
import PDFKit
import PencilKit
@testable import RBook

@MainActor
final class PDFInkSpreadTests: XCTestCase {
    func testTwoUpSpreadUsesOneCanvasAcrossBothPages() async throws {
        let url = try TestBooks.pdf()
        let host = TestReaderHost()
        host.appearance.fixed.paging = .horizontal
        host.appearance.fixed.twoPagesInLandscape = true
        host.appearance.fixed.skipCover = false
        host.appearance.pencil.pencilOnlyDrawing = false
        let engine = PDFReaderEngine(url: url, book: TestBooks.book(format: .pdf), host: host, appearance: host.appearance)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let controller = engine.controller
        controller.container.frame = CGRect(x: 0, y: 0, width: 1366, height: 1024)
        root.view.addSubview(controller.container)
        defer {
            engine.prepareForClose()
            window.isHidden = true
        }
        let configured = await TestBooks.until { controller.isConfigured }
        XCTAssertTrue(configured)
        controller.navigate(to: controller.makeLocator(index: 2, offset: 0), animated: false)
        controller.setMarkupActive(true)
        let linked = await TestBooks.until { controller.markup.spreadCanvases.count == 1 }
        XCTAssertTrue(linked)
        let canvas = try XCTUnwrap(controller.markup.spreadCanvases.first as? PKCanvasView)
        let document = try XCTUnwrap(controller.document)
        let visible = controller.pdfView.visiblePages.compactMap { controller.pageIndex(of: $0) }.sorted()
        XCTAssertEqual(visible.count, 2)
        let pages = try visible.map { index in
            try XCTUnwrap(document.page(at: index))
        }
        func pageFrames() -> [CGRect] {
            zip(visible, pages).map { index, page in
                controller.pdfView.convert(controller.originalBox(for: page, index: index), from: page)
            }
        }
        let frames = pageFrames()
        let spread = frames[0].union(frames[1])
        let canvasFrame = canvas.convert(canvas.bounds, to: controller.pdfView)
        XCTAssertEqual(canvasFrame.minX, spread.minX, accuracy: 2)
        XCTAssertEqual(canvasFrame.maxX, spread.maxX, accuracy: 2)
        XCTAssertEqual(canvas.zoomScale, controller.pdfView.scaleFactor, accuracy: 0.001)

        let left = frames.min { $0.minX < $1.minX }!
        let right = frames.max { $0.minX < $1.minX }!
        let gutterY = left.midY
        let startInView = CGPoint(x: left.midX, y: gutterY)
        let startPage = try XCTUnwrap(controller.pdfView.page(for: startInView, nearest: false))
        let startInPage = controller.pdfView.convert(startInView, to: startPage)
        let startInCanvas = canvas.convert(startInView, from: controller.pdfView)
        let endInCanvas = canvas.convert(CGPoint(x: right.midX, y: gutterY), from: controller.pdfView)
        let start = CGPoint(x: startInCanvas.x / canvas.zoomScale, y: startInCanvas.y / canvas.zoomScale)
        let end = CGPoint(x: endInCanvas.x / canvas.zoomScale, y: endInCanvas.y / canvas.zoomScale)
        let points = (0...10).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 10
            return PKStrokePoint(location: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y), timeOffset: TimeInterval(t), size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        canvas.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        controller.markup.canvasViewDrawingDidChange(canvas)
        for index in visible {
            XCTAssertEqual(controller.markup.store.cachedDrawing(index)?.strokes.count, 1, "page \(index)")
        }

        let probe = CGPoint(x: right.midX, y: right.midY)
        let hit = controller.pdfView.hitTest(probe, with: nil)
        XCTAssertTrue(hit === canvas || hit?.isDescendant(of: canvas) == true)

        let auto = try XCTUnwrap(controller.lastAutoScale)
        controller.pdfView.scaleFactor = auto * 3
        let zoomed = await TestBooks.until { abs(canvas.zoomScale - auto * 3) < 0.001 }
        XCTAssertTrue(zoomed)
        let zoomedFrame = canvas.convert(canvas.bounds, to: controller.pdfView)
        let zoomedSpread = pageFrames().reduce(CGRect.null) { $0.union($1) }
        XCTAssertEqual(canvas.contentSize.width, zoomedSpread.width, accuracy: 2)
        XCTAssertLessThanOrEqual(canvas.bounds.width, controller.pdfView.bounds.width * 2 + 1)
        XCTAssertEqual(canvas.bounds.width, zoomedFrame.width, accuracy: 1)
        XCTAssertEqual(canvas.drawing.strokes.count, 1)
        let zoomedStart = canvas.convert(CGPoint(x: start.x * canvas.zoomScale, y: start.y * canvas.zoomScale), to: controller.pdfView)
        let expectedStart = controller.pdfView.convert(startInPage, from: startPage)
        XCTAssertEqual(zoomedStart.x, expectedStart.x, accuracy: 1)
        XCTAssertEqual(zoomedStart.y, expectedStart.y, accuracy: 1)

        controller.setMarkupActive(false)
        host.appearance.fixed.twoPagesInLandscape = false
        controller.apply(host.appearance)
        let unlinked = await TestBooks.until { controller.markup.spreadCanvases.isEmpty }
        XCTAssertTrue(unlinked)
    }
}
