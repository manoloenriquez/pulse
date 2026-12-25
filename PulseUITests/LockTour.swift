import XCTest

/// Needs a simulator with Face ID enrolled and a match sent after each `lock-…` screenshot. See docs/TESTING.md.
@MainActor final class LockTour: XCTestCase {
    func testTheLockCoversSheetsAndANewLaunch() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["FACE_ID"] == "1", "Face ID is not set up for this run")
        var app = XCUIApplication.pulse(demo: true)
        let cover = { app.staticTexts["Pulse is locked"] }
        XCTAssertTrue(app.buttons["toolbar.settings"].firstMatch.waitForExistence(timeout: 90))
        app.buttons["toolbar.settings"].firstMatch.tap()
        let lock = app.switches["settings.lock"].firstMatch
        app.reveal(lock)
        lock.switches.firstMatch.tap()
        XCTAssertEqual(lock.value as? String, "1")
        XCTAssertFalse(cover().exists, "Turning the lock on must not lock at once")

        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1)
        app.activate()
        XCTAssertTrue(cover().waitForExistence(timeout: 10), "An open sheet stayed readable")
        capture(app, "lock-return")
        XCTAssertTrue(cover().waitForNonExistence(timeout: 30))
        XCTAssertTrue(lock.isHittable, "The sheet should still be there")

        app.terminate()
        app = .pulse(demo: true)
        XCTAssertTrue(cover().waitForExistence(timeout: 30), "A new launch was not locked")
        XCTAssertFalse(app.buttons["today.recovery"].exists, "Health data is readable behind the lock")
        capture(app, "lock-launch")
        XCTAssertTrue(cover().waitForNonExistence(timeout: 30))
        XCTAssertTrue(app.buttons["today.recovery"].waitForExistence(timeout: 30))

        app.buttons["toolbar.settings"].firstMatch.tap()
        app.reveal(app.switches["settings.lock"].firstMatch)
        app.switches["settings.lock"].firstMatch.switches.firstMatch.tap()
    }
}
