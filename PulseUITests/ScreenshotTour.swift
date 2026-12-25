import XCTest

/// Walks through the main screens in the demo and captures each one, top to bottom.
/// Set `TEST_RUNNER_SCREENSHOTS` to a folder and `TEST_RUNNER_APPEARANCE` to `light` or `dark`.
@MainActor final class ScreenshotTour: XCTestCase {
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    private func tour(_ screens: [(name: String, link: String, pages: Int)]) {
        let appearance = environment["APPEARANCE"] ?? "dark"
        for screen in screens {
            let app = XCUIApplication.pulse(demo: true, appearance: appearance, open: screen.link, textSize: environment["TEXT_SIZE"])
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 90), screen.name)
            Thread.sleep(forTimeInterval: 1.6)
            for page in 1...screen.pages {
                if page > 1 { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 0.5) }
                capture(app, "\(appearance)-\(screen.name)-\(page)")
            }
        }
    }

    func testOverview() { tour([("today", "pulse://tab/today", 4), ("health", "pulse://tab/health", 3), ("recovery", "pulse://metric/recovery", 3)]) }
    func testSleepAndStrain() { tour([("sleep", "pulse://metric/sleep", 4), ("strain", "pulse://metric/strain", 3)]) }
    func testMetrics() {
        tour([("heartrate", "pulse://metric/heartRate", 2), ("hrv", "pulse://metric/hrvRMSSD", 2), ("energy", "pulse://metric/energy", 2),
              ("stress", "pulse://metric/stress", 2), ("steps", "pulse://metric/steps", 1)])
    }
    /// Workouts in progress and stored ones, opened with the arguments of `TrainStage`.
    func testWorkouts() {
        let appearance = environment["APPEARANCE"] ?? "dark"
        let stages: [(name: String, link: String, stage: [String], pages: Int)] = [
            ("start", "pulse://workout/start", [], 3),
            ("active-run", "pulse://workout/active", ["-workout", "run"], 2),
            ("active-ski", "pulse://workout/active", ["-workout", "ski"], 2),
            ("active-strength", "pulse://workout/active", ["-workout", "rest"], 2),
            ("review", "pulse://workout/active", ["-workout", "run", "-review"], 1),
            ("workout-run", "pulse://tab/train", ["-train", "run"], 3),
            ("workout-ski", "pulse://tab/train", ["-train", "ski"], 3),
            ("workout-imported", "pulse://tab/train", ["-train", "imported"], 1),
            ("workout-strength", "pulse://tab/train", ["-train", "strength"], 2),
            ("history", "pulse://tab/train", ["-train", "history"], 1),
            ("records", "pulse://tab/train", ["-train", "records"], 1),
        ]
        for stage in stages {
            let app = XCUIApplication.pulse(demo: true, appearance: appearance, open: stage.link, textSize: environment["TEXT_SIZE"], stage: stage.stage)
            XCTAssertTrue(app.buttons.firstMatch.waitForExistence(timeout: 90), stage.name)
            Thread.sleep(forTimeInterval: 2.5)
            for page in 1...stage.pages {
                if page > 1 { app.swipeUp(velocity: .slow); Thread.sleep(forTimeInterval: 0.5) }
                capture(app, "\(appearance)-\(stage.name)-\(page)")
            }
        }
    }

    func testDevice() { tour([("device", "pulse://device", 2)]) }
    func testTabs() { tour([("train", "pulse://tab/train", 2), ("trends", "pulse://tab/trends", 3), ("journal", "pulse://tab/journal", 2)]) }

    func testSettings() {
        let appearance = environment["APPEARANCE"] ?? "dark"
        let app = XCUIApplication.pulse(demo: true, appearance: appearance)
        XCTAssertTrue(app.buttons["toolbar.settings"].waitForExistence(timeout: 90))
        app.buttons["toolbar.settings"].tap()
        XCTAssertTrue(app.buttons["settings.profile"].waitForExistence(timeout: 5))
        capture(app, "\(appearance)-settings-1")
        for name in ["Profile and units", "Goals and sleep", "Heart rate zones", "Connect your wearable", "Sources and priority", "Export and backup", "Notifications",
                     "How the numbers are made", "Privacy", "Acknowledgements"] {
            let row = app.buttons[name].firstMatch
            app.reveal(row, limit: 4)
            guard row.exists else { XCTFail(name); continue }
            row.tap()
            Thread.sleep(forTimeInterval: 0.7)
            capture(app, "\(appearance)-settings-\(name.lowercased().replacingOccurrences(of: " ", with: "-"))")
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }
    }

    func testOnboarding() {
        let appearance = environment["APPEARANCE"] ?? "dark"
        let app = XCUIApplication.pulse(reset: true, appearance: appearance)
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 20))
        capture(app, "\(appearance)-onboarding-1")
        app.buttons["onboarding.start"].tap()
        for index in 2...5 {
            XCTAssertTrue(app.buttons["onboarding.continue"].waitForExistence(timeout: 5))
            Thread.sleep(forTimeInterval: 0.6)
            capture(app, "\(appearance)-onboarding-\(index)")
            app.buttons["onboarding.continue"].tap()
        }
        XCTAssertTrue(app.buttons["onboarding.finish"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        capture(app, "\(appearance)-onboarding-6")
        app.buttons["onboarding.finish"].tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        capture(app, "\(appearance)-firstday-1")
    }
}
