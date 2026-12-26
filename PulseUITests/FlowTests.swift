import XCTest

/// What people do every day, from tap to stored result.
@MainActor final class FlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func tab(_ app: XCUIApplication, _ name: String) { app.tabBars.buttons[name].firstMatch.tap() }

    /// Skips the introduction and lands on an empty Today screen.
    private func firstLaunch() -> XCUIApplication {
        let app = XCUIApplication.pulse(reset: true)
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 60))
        app.buttons["onboarding.start"].tap()
        while app.buttons["onboarding.continue"].waitForExistence(timeout: 3) { app.buttons["onboarding.skip"].tap() }
        app.buttons["onboarding.finish"].tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        return app
    }

    func testTabsKeepTheirPlaceAndDaysCanBeBrowsed() {
        let app = XCUIApplication.pulse(demo: true)
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 90))
        tab(app, "Health")
        let row = app.buttons["health.restingHeartRate"].firstMatch
        app.reveal(row)
        row.tap()
        XCTAssertTrue(app.navigationBars["Resting heart rate"].waitForExistence(timeout: 5))

        app.buttons["Previous day"].firstMatch.tap()
        XCTAssertEqual(app.buttons["date-title"].firstMatch.label, "Yesterday")
        XCTAssertTrue(app.buttons["Next day"].firstMatch.isEnabled)

        tab(app, "Today")
        XCTAssertTrue(app.buttons["today.recovery"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Next day"].firstMatch.isEnabled, "The future must not be reachable")

        tab(app, "Health")
        XCTAssertTrue(app.navigationBars["Resting heart rate"].waitForExistence(timeout: 5), "The tab lost its place")
        XCTAssertEqual(app.buttons["date-title"].firstMatch.label, "Yesterday")
    }

    func testLinksOpenTheRightScreen() {
        let app = XCUIApplication.pulse(demo: true, open: "pulse://metric/hrvRMSSD")
        XCTAssertTrue(app.navigationBars["HRV (RMSSD)"].waitForExistence(timeout: 90))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Health"].waitForExistence(timeout: 5), "A link must leave a way back")
    }

    func testAnEmptyAppNeverShowsNumbers() {
        let app = firstLaunch()
        XCTAssertFalse(app.descendants(matching: .any)["demo.banner"].exists)
        tab(app, "Health")
        XCTAssertTrue(app.navigationBars["Health"].waitForExistence(timeout: 5))
        capture(app, "empty-health")
        let bpm = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "\\d+ ?bpm"))
        XCTAssertEqual(bpm.count, 0)
    }

    func testANightWithoutARecordingIsEstimatedAndSaysSo() {
        let app = XCUIApplication.pulse(demo: true, open: "pulse://metric/sleep")
        let edit = app.buttons["sleep.edit"], estimate = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Pulse estimated this night")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 90))
        XCTAssertFalse(estimate.exists)
        // The demo's sensor recorded both heart rate and sleep. Without its sleep, the heart rate is still there.
        edit.tap()
        app.buttons["Hide this recording"].firstMatch.tap()
        app.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(estimate.waitForExistence(timeout: 30))
        // The scores follow a moment later.
        func shows(_ text: String, _ identifier: String) -> Bool {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", identifier, text)).firstMatch.waitForExistence(timeout: 30)
        }
        XCTAssertTrue(shows("Estimated from your heart rate", "metric.headline"))
        capture(app, "sleep-estimated")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(shows("About", "today.sleep"))
        capture(app, "today-estimated")

        // Removing the estimate as well leaves the night empty.
        let again = XCUIApplication.pulse(demo: true, open: "pulse://metric/sleep")
        XCTAssertTrue(edit.waitForExistence(timeout: 90))
        edit.tap()
        XCTAssertTrue(again.buttons["Remove this estimate"].waitForExistence(timeout: 5))
        again.buttons["Remove this estimate"].firstMatch.tap()
        again.buttons["Delete"].firstMatch.tap()
        XCTAssertTrue(again.buttons["Add sleep"].waitForExistence(timeout: 30))
        capture(again, "sleep-removed")
        // The other tests expect a demo in which nothing is missing.
        _ = XCUIApplication.pulse(demo: true, reset: true)
    }

    func testSleepIsKeptAcrossRelaunchAndDeletedWithEverythingElse() {
        var app = firstLaunch()
        app.terminate()

        app = XCUIApplication.pulse(open: "pulse://metric/sleep")
        XCTAssertTrue(app.buttons["Add sleep"].waitForExistence(timeout: 30))
        app.buttons["Add sleep"].tap()
        XCTAssertTrue(app.buttons["sleep.save"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["sleep.save"].isEnabled)
        app.buttons["sleep.save"].tap()
        XCTAssertTrue(app.buttons["sleep.edit"].waitForExistence(timeout: 15))
        app.terminate()

        app = XCUIApplication.pulse(open: "pulse://metric/sleep")
        XCTAssertTrue(app.buttons["sleep.edit"].waitForExistence(timeout: 30), "The night was lost")
        capture(app, "sleep-after-relaunch")
        app.terminate()

        app = XCUIApplication.pulse()
        XCTAssertTrue(app.buttons["toolbar.settings"].waitForExistence(timeout: 30))
        app.buttons["toolbar.settings"].tap()
        let delete = app.buttons["settings.deleteAll"]
        app.reveal(delete)
        delete.tap()
        app.alerts.buttons["Delete everything"].tap()
        // Everything includes the introduction, so the app starts over.
        XCTAssertTrue(app.buttons["onboarding.start"].waitForExistence(timeout: 20))
        app.terminate()

        app = XCUIApplication.pulse(open: "pulse://metric/sleep")
        XCTAssertFalse(app.buttons["sleep.edit"].waitForExistence(timeout: 6))
    }

    func testJournalAnswersAreKept() {
        var app = firstLaunch()
        tab(app, "Journal")
        XCTAssertTrue(app.staticTexts["0 of 14 answered"].firstMatch.waitForExistence(timeout: 10))
        let yes = app.buttons["Yes"].firstMatch
        app.reveal(yes)
        yes.tap()
        XCTAssertTrue(app.staticTexts["1 of 14 answered"].firstMatch.waitForExistence(timeout: 5))
        app.terminate()

        app = XCUIApplication.pulse(open: "pulse://tab/journal")
        XCTAssertTrue(app.staticTexts["1 of 14 answered"].firstMatch.waitForExistence(timeout: 30), "The answer was lost")
    }

    func testReportsAndInsightsOpen() {
        let app = XCUIApplication.pulse(demo: true, open: "pulse://tab/trends")
        XCTAssertTrue(app.buttons["trends.weekReport"].waitForExistence(timeout: 90))
        app.buttons["trends.weekReport"].tap()
        XCTAssertTrue(app.buttons["report.share"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let insights = app.buttons["trends.insights"]
        app.reveal(insights, limit: 25)
        insights.tap()
        XCTAssertTrue(app.staticTexts["Findings"].waitForExistence(timeout: 15))
    }

    func testSensorCanBeDisconnectedAndFoundAgain() {
        let app = XCUIApplication.pulse(demo: true, open: "pulse://device")
        XCTAssertTrue(app.buttons["Disconnect"].waitForExistence(timeout: 90))
        app.buttons["Disconnect"].tap()
        XCTAssertTrue(app.buttons["Connect"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Connect"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Disconnect"].waitForExistence(timeout: 20))
    }

    func testBluetoothProblemsAreExplained() {
        for (scenario, text) in [("accessDenied", "Bluetooth access is off"), ("bluetoothOff", "Bluetooth is off")] {
            let app = XCUIApplication.pulse(demo: true, open: "pulse://device", scenario: scenario)
            XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 90), scenario)
            capture(app, "device-\(scenario)")
        }
    }

    func testDemoCanBeLeftFromTheBanner() {
        let app = XCUIApplication.pulse(demo: true)
        let leave = app.buttons["Leave demo"].firstMatch
        XCTAssertTrue(leave.waitForExistence(timeout: 90))
        leave.tap()
        XCTAssertTrue(app.buttons["Use my own data"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Use my own data"].firstMatch.tap()
        XCTAssertTrue(leave.waitForNonExistence(timeout: 20))
    }

    func testAWorkoutSurvivesARelaunchAndIsStored() {
        var app = firstLaunch()
        tab(app, "Train")
        app.buttons["train.start"].tap()
        XCTAssertTrue(app.buttons["start.indoorRun"].waitForExistence(timeout: 5))
        app.buttons["start.indoorRun"].tap()
        XCTAssertTrue(app.buttons["active.pause"].waitForExistence(timeout: 10))
        app.buttons["active.pause"].tap()
        XCTAssertTrue(app.buttons["active.resume"].waitForExistence(timeout: 5))
        app.buttons["active.resume"].tap()
        app.terminate()

        app = .pulse(open: "pulse://tab/train")
        XCTAssertTrue(app.buttons["train.start"].waitForExistence(timeout: 30))
        XCTAssertEqual(app.buttons["train.start"].label, "Open workout", "The running workout was lost")
        app.buttons["train.start"].tap()
        XCTAssertTrue(app.buttons["active.finish"].waitForExistence(timeout: 10))
        app.buttons["active.finish"].tap()
        XCTAssertTrue(app.buttons["finish.save"].waitForExistence(timeout: 10))
        capture(app, "review-empty")
        app.buttons["finish.save"].tap()
        XCTAssertTrue(app.buttons["finish.save"].waitForNonExistence(timeout: 15))
        app.terminate()

        app = .pulse(open: "pulse://tab/train")
        XCTAssertTrue(app.buttons["train.history"].waitForExistence(timeout: 30), "The workout was not stored")
        XCTAssertEqual(app.buttons["train.start"].label, "Start workout")
        capture(app, "train-first-workout")
    }

    func testStrengthSetsAreLogged() {
        let app = firstLaunch()
        tab(app, "Train")
        app.buttons["train.start"].tap()
        XCTAssertTrue(app.navigationBars["Start"].waitForExistence(timeout: 10))
        app.reveal(app.buttons["start.strength"])
        app.buttons["start.strength"].tap()
        XCTAssertTrue(app.buttons["strength.add"].waitForExistence(timeout: 10))
        app.buttons["strength.add"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("back squat")
        let squat = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'back squat'")).firstMatch
        XCTAssertTrue(squat.waitForExistence(timeout: 5))
        squat.tap()
        app.buttons["exercises.add"].tap()
        let done = app.buttons["set.complete.1"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        app.buttons["Increase weight"].firstMatch.tap()
        app.buttons["Increase repetitions"].firstMatch.tap()
        capture(app, "strength-set")
        app.reveal(done)
        done.tap()
        XCTAssertTrue(app.buttons["rest.skip"].waitForExistence(timeout: 5), "No rest timer after a set")
        app.buttons["rest.skip"].tap()
        app.buttons["active.finish"].tap()
        XCTAssertTrue(app.buttons["finish.save"].waitForExistence(timeout: 10))
        app.buttons["finish.save"].tap()
        XCTAssertTrue(app.buttons["finish.save"].waitForNonExistence(timeout: 15))
        tab(app, "Train")
        let records = app.buttons["train.records"]
        app.reveal(records)
        records.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'back squat'")).firstMatch.waitForExistence(timeout: 10)
            || squat.exists, "The set did not reach the records")
        capture(app, "records-first")
    }

    func testAnOldWorkoutAsksWhatToDo() {
        let app = XCUIApplication.pulse(demo: true, stage: ["-workout", "stale"])
        XCTAssertTrue(app.buttons["recovery.finish"].waitForExistence(timeout: 90) || app.buttons["workout.banner"].exists)
        capture(app, "workout-stale")
    }

    func testAWorkoutThatDoesNotOpenIsKeptUntilDiscarded() {
        let app = XCUIApplication.pulse(demo: true, stage: ["-workout", "unreadable"])
        if !app.buttons["recovery.retry"].waitForExistence(timeout: 90) { app.buttons["workout.banner"].firstMatch.tap() }
        XCTAssertTrue(app.buttons["recovery.retry"].waitForExistence(timeout: 5))
        app.buttons["recovery.retry"].tap()
        XCTAssertTrue(app.buttons["recovery.retry"].waitForExistence(timeout: 5))
        capture(app, "workout-unreadable")
        app.buttons["Decide later"].firstMatch.tap()
        XCTAssertTrue(app.buttons["workout.banner"].firstMatch.waitForExistence(timeout: 5))
        capture(app, "workout-unreadable-banner")
        app.buttons["workout.banner"].firstMatch.tap()
        app.buttons["recovery.discard"].firstMatch.tap()
        app.buttons["Discard workout"].firstMatch.tap()
        XCTAssertTrue(app.buttons["workout.banner"].firstMatch.waitForNonExistence(timeout: 10))
    }

    func testSettingsAreKept() {
        var app = firstLaunch()
        app.buttons["toolbar.settings"].firstMatch.tap()
        app.buttons["settings.profile"].firstMatch.tap()
        let name = app.textFields["profile.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Sam")
        app.reveal(app.buttons["Distance, Kilometers"])
        app.buttons["Distance, Kilometers"].tap()
        app.buttons["Miles"].tap()
        XCTAssertTrue(app.buttons["Distance, Miles"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons["settings.profile"].waitForExistence(timeout: 5))
        capture(app, "settings")
        for link in ["settings.policy", "settings.support"] {
            let row = app.descendants(matching: .any)[link].firstMatch
            app.reveal(row)
            XCTAssertTrue(row.exists, link)
        }
        capture(app, "settings-about")
        app.buttons["Done"].firstMatch.tap()
        app.terminate()

        app = .pulse()
        XCTAssertTrue(app.buttons["toolbar.settings"].firstMatch.waitForExistence(timeout: 30))
        app.buttons["toolbar.settings"].firstMatch.tap()
        app.buttons["settings.profile"].firstMatch.tap()
        XCTAssertTrue(app.textFields["profile.name"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["profile.name"].value as? String, "Sam")
        app.reveal(app.buttons["Distance, Miles"])
        XCTAssertTrue(app.buttons["Distance, Miles"].exists, "The unit was lost")
    }

    func testAccessibilityAudit() throws {
        for link in ["pulse://tab/today", "pulse://tab/health", "pulse://metric/recovery", "pulse://metric/sleep",
                     "pulse://tab/train", "pulse://tab/trends", "pulse://tab/journal"] {
            let app = XCUIApplication.pulse(demo: true, open: link)
            XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 90))
            Thread.sleep(forTimeInterval: 1.5)
            // Segments of a system picker are lower by design.
            let segments = Set(app.segmentedControls.buttons.allElementsBoundByIndex.map(\.label))
            for button in app.scrollViews.firstMatch.buttons.allElementsBoundByIndex where button.isHittable && !segments.contains(button.label) {
                XCTAssertGreaterThanOrEqual(button.frame.height.rounded(), 44, "\(button.label) is hard to tap in \(link)")
            }
            try app.performAccessibilityAudit(for: [.sufficientElementDescription, .hitRegion, .trait, .elementDetection]) { issue in
                // The system tab bar and status bar are not ours to change.
                guard let element = issue.element else { return true }
                print("AUDIT", link, issue.compactDescription, element.debugDescription.prefix(160))
                return element.elementType == .tabBar
            }
        }
    }
}
