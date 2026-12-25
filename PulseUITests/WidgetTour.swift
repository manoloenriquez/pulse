import XCTest

/// Shows Pulse's widgets in the system's widget gallery, drawn from the demo snapshot.
@MainActor final class WidgetTour: XCTestCase {
    func testWidgetGallery() {
        let app = XCUIApplication.pulse(demo: true)
        XCTAssertTrue(app.buttons["today.recovery"].waitForExistence(timeout: 90))
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1.5)
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        home.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.62)).press(forDuration: 2)
        let edit = home.buttons["Edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        home.buttons["Add Widget"].firstMatch.tap()
        let search = home.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("Pulse")
        let row = home.collectionViews.cells.matching(NSPredicate(format: "label BEGINSWITH 'Pulse'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        for page in 1...6 {
            Thread.sleep(forTimeInterval: 1.5)
            capture(home, "widget-\(page)")
            home.swipeLeft()
        }
        XCUIDevice.shared.press(.home)
    }
}
