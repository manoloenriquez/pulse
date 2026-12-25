import XCTest

/// The iPhone's half of a workout shared with a paired Apple Watch. Needs a connected pair, with Pulse on both and access to
/// Apple Health already granted on the watch, so it only runs when `WATCH` is set.
@MainActor final class WatchLinkTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["WATCH"] != nil, "Needs a connected watch")
    }

    func testAWorkoutStartedHereRunsOnTheWatch() {
        let app = XCUIApplication.pulse(reset: true)
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 60))
        app.buttons["onboarding.start"].tap()
        while app.buttons["onboarding.continue"].waitForExistence(timeout: 3) { app.buttons["onboarding.skip"].tap() }
        app.buttons["onboarding.finish"].tap()
        app.tabBars.buttons["Train"].firstMatch.tap()
        app.buttons["train.start"].tap()
        XCTAssertTrue(app.buttons["start.indoorRun"].waitForExistence(timeout: 5))
        capture(app, "link-start")
        XCTAssertTrue(app.switches["start.watch"].waitForExistence(timeout: 10), "The watch app was not found")
        app.buttons["start.indoorRun"].tap()
        XCTAssertTrue(app.buttons["active.pause"].waitForExistence(timeout: 10))
        let rate = app.descendants(matching: .any).matching(NSPredicate(format: "label MATCHES '.*[0-9]+ (bpm|beats per minute).*' OR value MATCHES '.*[0-9]+ (bpm|beats per minute).*'")).firstMatch
        let arrived = rate.waitForExistence(timeout: 60)
        capture(app, "link-active")
        XCTAssertTrue(arrived, "No heart rate from the watch")
        app.buttons["active.pause"].tap()
        XCTAssertTrue(app.buttons["active.resume"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 3)
        app.buttons["active.resume"].tap()
        Thread.sleep(forTimeInterval: 3)
        app.buttons["active.finish"].tap()
        XCTAssertTrue(app.buttons["finish.save"].waitForExistence(timeout: 10))
        app.buttons["finish.save"].tap()
        XCTAssertTrue(app.buttons["finish.save"].waitForNonExistence(timeout: 15))
        capture(app, "link-saved")
    }
}
