import XCTest

@MainActor
final class ReaderLifecycleTests: XCTestCase {
    func testReadersRemainInteractiveAfterRepeatedBackgrounding() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let reader = app.otherElements["reader.screen"]
        if reader.waitForExistence(timeout: 2) {
            closeReader(app, reader: reader)
        }
        for format in ["PDF", "EPUB", "CBZ"] {
            let title = "Regression \(format)"
            let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            XCTAssertTrue(book.waitForExistence(timeout: 15))
            XCTAssertTrue(book.isHittable)
            book.tap()
            XCTAssertTrue(reader.waitForExistence(timeout: 15))
            for _ in 0..<5 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.6)).tap()
                XCUIDevice.shared.press(.home)
                XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
                app.activate()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            }
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "\(format) after five background cycles"
            attachment.lifetime = .keepAlways
            add(attachment)
            closeReader(app, reader: reader)
            XCTAssertTrue(book.waitForExistence(timeout: 10))
        }
    }

    private func closeReader(_ app: XCUIApplication, reader: XCUIElement) {
        let close = app.buttons["Close Book"]
        if !close.isHittable {
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: reader)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 10), .completed)
    }
}
