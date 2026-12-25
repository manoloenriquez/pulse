import XCTest

extension XCUIApplication {
    /// The app with its own preferences and files. `reset` starts from nothing.
    static func pulse(demo: Bool = false, reset: Bool = false, appearance: String = "dark", open link: String? = nil,
                      textSize: String? = nil, scenario: String? = nil, stage: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-appearance", appearance]
        if demo { app.launchArguments.append("-demo") }
        if reset { app.launchArguments.append("-resetState") }
        if let link { app.launchArguments += ["-open", link] }
        if let scenario { app.launchArguments += ["-sensor", scenario] }
        if let textSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", textSize] }
        app.launchArguments += stage
        app.launch()
        return app
    }

    /// Scrolls until the element can be tapped.
    func reveal(_ element: XCUIElement, limit: Int = 12) {
        var count = 0
        while !(element.exists && element.isHittable), count < limit {
            swipeUp(velocity: .slow)
            count += 1
        }
    }
}

extension XCTestCase {
    /// Keeps a screenshot in the results, and as a file when `SCREENSHOTS` names a folder.
    @MainActor func capture(_ app: XCUIApplication, _ name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["SCREENSHOTS"] {
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: URL(filePath: folder).appending(path: "\(name).png"))
        }
    }
}
