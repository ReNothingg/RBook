import XCTest
import UIKit
import PencilKit
@testable import RBook

@MainActor
final class InkSpreadTests: XCTestCase {
    private func stroke(from start: CGPoint, to end: CGPoint, date: Date = Date()) -> PKStroke {
        let points = (0...20).map { i -> PKStrokePoint in
            let t = CGFloat(i) / 20
            let location = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            return PKStrokePoint(location: location, timeOffset: TimeInterval(t), size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: date))
    }

    private func spreadParts() -> [InkSpreadPart] {
        InkSpreadComposer.parts(pages: [
            (page: 4, frame: CGRect(x: 0, y: 0, width: 500, height: 700), transform: .identity),
            (page: 5, frame: CGRect(x: 500, y: 0, width: 500, height: 700), transform: CGAffineTransform(translationX: 500, y: 0))
        ])
    }

    private func assertClose(_ a: CGRect, _ b: CGRect, accuracy: CGFloat = 0.5, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.minX, b.minX, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.minY, b.minY, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.width, b.width, accuracy: accuracy, file: file, line: line)
        XCTAssertEqual(a.height, b.height, accuracy: accuracy, file: file, line: line)
    }

    func testStrokeInsideOnePageStaysOnThatPage() {
        let parts = spreadParts()
        let drawing = PKDrawing(strokes: [stroke(from: CGPoint(x: 600, y: 100), to: CGPoint(x: 900, y: 300))])
        let pages = InkSpreadComposer.decompose(drawing, parts: parts)
        XCTAssertEqual(pages[4]?.strokes.count, 0)
        XCTAssertEqual(pages[5]?.strokes.count, 1)
        XCTAssertNil(pages[5]?.strokes.first?.mask)
        assertClose(pages[5]!.bounds, drawing.bounds.offsetBy(dx: -500, dy: 0))
    }

    func testStrokeAcrossGutterSplitsAndRejoins() {
        let parts = spreadParts()
        let original = PKDrawing(strokes: [stroke(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 800, y: 250))])
        let pages = InkSpreadComposer.decompose(original, parts: parts)
        XCTAssertEqual(pages[4]?.strokes.count, 1)
        XCTAssertEqual(pages[5]?.strokes.count, 1)
        XCTAssertNotNil(pages[4]?.strokes.first?.mask)
        XCTAssertNotNil(pages[5]?.strokes.first?.mask)
        XCTAssertLessThan(pages[4]!.bounds.maxX, 502)
        XCTAssertGreaterThan(pages[5]!.bounds.minX, -2)
        let rejoined = InkSpreadComposer.compose(pages, parts: parts)
        XCTAssertEqual(rejoined.strokes.count, 1)
        XCTAssertNil(rejoined.strokes.first?.mask)
        assertClose(rejoined.bounds, original.bounds)
    }

    func testPartiallyErasedStrokeKeepsItsMaskThroughRoundTrip() {
        let parts = spreadParts()
        var erased = stroke(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 800, y: 200))
        erased.mask = UIBezierPath(rect: CGRect(x: 300, y: 0, width: 300, height: 400))
        let pages = InkSpreadComposer.decompose(PKDrawing(strokes: [erased]), parts: parts)
        let rejoined = InkSpreadComposer.compose(pages, parts: parts)
        XCTAssertEqual(rejoined.strokes.count, 1)
        let mask = try! XCTUnwrap(rejoined.strokes.first?.mask)
        assertClose(mask.bounds, CGRect(x: 300, y: 0, width: 300, height: 400))
    }

    func testSeparateStrokesWithSameShapeAreNotMerged() {
        let parts = spreadParts()
        let date = Date()
        let left = stroke(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100), date: date)
        let right = stroke(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 100), date: date)
        let composed = InkSpreadComposer.compose([4: PKDrawing(strokes: [left]), 5: PKDrawing(strokes: [right])], parts: parts)
        XCTAssertEqual(composed.strokes.count, 2)
    }

    func testImageSpreadPlacementMapsPagesSideBySide() {
        let placement = ImagePagesCanvasPlacement(spread: [
            (page: 2, displayFrame: CGRect(x: 0, y: 0, width: 400, height: 600), source: CGRect(x: 0, y: 0, width: 1, height: 1)),
            (page: 3, displayFrame: CGRect(x: 400, y: 0, width: 400, height: 600), source: CGRect(x: 0, y: 0, width: 1, height: 1))
        ])
        XCTAssertEqual(placement.surface, [2, 3])
        let right = try! XCTUnwrap(placement.parts.first { $0.page == 3 })
        let corner = CGPoint(x: 0, y: 0).applying(right.transform)
        XCTAssertEqual(corner.x, 500, accuracy: 0.001)
        let far = CGPoint(x: ImagePagesMarkupController.canvasWidth, y: 0).applying(right.transform)
        XCTAssertEqual(far.x, 1000, accuracy: 0.001)
        XCTAssertEqual(right.territory.minX, 500, accuracy: 0.001)
    }
}
