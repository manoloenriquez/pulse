import XCTest

/// Measurements, not limits. Compare runs on the same machine, and use a physical iPhone for real numbers.
@MainActor final class PerformanceTests: XCTestCase {
    private var options: XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        return options
    }

    func testLaunchWithFourMonthsOfData() {
        let app = XCUIApplication.pulse(demo: true)
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 120))
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) { app.launch() }
    }

    func testScrollingAYearOfCharts() {
        let app = XCUIApplication.pulse(demo: true, open: "pulse://tab/trends")
        XCTAssertTrue(app.buttons["trends.weekReport"].waitForExistence(timeout: 120))
        measure(metrics: [XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            for _ in 0..<4 { app.swipeUp(velocity: .fast) }
            for _ in 0..<4 { app.swipeDown(velocity: .fast) }
        }
    }

    /// Today stays open with a sensor delivering a reading every second.
    func testIdleWithALiveSensor() {
        let app = XCUIApplication.pulse(demo: true)
        XCTAssertTrue(app.buttons["today.recovery"].waitForExistence(timeout: 120))
        measure(metrics: [XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            Thread.sleep(forTimeInterval: 10)
        }
    }
}
