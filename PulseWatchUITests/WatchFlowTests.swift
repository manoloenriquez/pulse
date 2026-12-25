import XCTest

/// A whole workout on the watch, in the simulator. Heart rate there is invented by watchOS, so this proves the flow, not the sensor.
@MainActor final class WatchFlowTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// The first start asks for Apple Health and location. Later ones do not. The questions belong to the watch face process.
    private func allowAccess(until element: XCUIElement) {
        let system = XCUIApplication(bundleIdentifier: "com.apple.Carousel")
        var hasChosenPeriod = false
        for _ in 0..<24 where !element.exists {
            let all = system.cells["UIA.Health.WatchAuthSheet.SwitchCellALL_REQUESTED_DATA"].switches.firstMatch
            let next = system.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'UIA.Health.WatchAuthSheet.' AND identifier ENDSWITH '.Button'")).firstMatch
            let button = ([next] + ["Allow While Using App", "Review"].map { system.buttons[$0].firstMatch }).first { $0.exists && $0.isEnabled && $0.isHittable }
            let period = system.cells.matching(NSPredicate(format: "label BEGINSWITH 'All Recorded Data'")).firstMatch
            if all.exists, all.isHittable, all.value as? String == "0" { all.tap() }
            else if period.exists, period.isHittable, !hasChosenPeriod { period.tap(); hasChosenPeriod = true }
            else if let button { button.tap() }
            else if system.alerts.firstMatch.exists { system.swipeUp() }
            Thread.sleep(forTimeInterval: 0.7)
        }
    }

    private func capture(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOTS"] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: URL(filePath: folder).appending(path: "watch-\(name).png"))
        }
    }

    func testARunIsMeasuredPausedAndSaved() {
        let app = XCUIApplication()
        app.launch()
        let run = app.buttons["watch.start.outdoorRun"]
        XCTAssertTrue(run.waitForExistence(timeout: 30))
        capture("start")
        run.tap()
        let time = app.staticTexts["watch.time"]
        allowAccess(until: time)
        XCTAssertTrue(time.waitForExistence(timeout: 20), app.debugDescription)
        let hasRate = NSPredicate(format: "value MATCHES '[0-9]+ bpm'")
        let rate = app.descendants(matching: .any).matching(identifier: "watch.heartRate").matching(hasRate).firstMatch
        XCTAssertTrue(rate.waitForExistence(timeout: 45), "No heart rate arrived")
        Thread.sleep(forTimeInterval: Double(ProcessInfo.processInfo.environment["SECONDS"] ?? "") ?? 8)
        capture("live")
        app.swipeRight()
        let pause = app.buttons["watch.pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        capture("controls")
        pause.tap()
        XCTAssertTrue(app.staticTexts["Paused"].waitForExistence(timeout: 5))
        capture("paused")
        app.swipeRight()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        pause.tap()
        XCTAssertTrue(app.staticTexts["Paused"].waitForNonExistence(timeout: 5))
        app.swipeRight()
        app.buttons["watch.end"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved'")).firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        capture("summary")
        app.swipeUp()
        app.buttons["watch.done"].tap()
        XCTAssertTrue(run.waitForExistence(timeout: 5))
    }

    func testEveryActivityIsOffered() {
        let app = XCUIApplication()
        app.launch()
        let all = app.buttons["watch.all"]
        for _ in 0..<6 where !(all.exists && all.isHittable) { app.swipeUp() }
        all.tap()
        let skiing = app.buttons["watch.start.downhillSkiing"]
        for _ in 0..<20 where !(skiing.exists && skiing.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(skiing.exists)
        capture("activities")
    }
}
