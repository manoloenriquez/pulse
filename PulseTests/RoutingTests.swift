import Foundation
import PulseCore
import Testing
@testable import Pulse

@Suite struct RoutingTests {
    @Test(arguments: [
        ("pulse://tab/trends", DeepLink.tab(.trends)),
        ("pulse://metric/recovery", .metric(.recovery, day: nil)),
        ("pulse://metric/hrvRMSSD?day=2026-03-01", .metric(.hrvRMSSD, day: LocalDay("2026-03-01"))),
        ("pulse://workout/active", .activeWorkout),
        ("pulse://workout/start", .startWorkout),
        ("pulse://journal?day=2026-03-01", .journal(LocalDay("2026-03-01"))),
        ("pulse://device", .device),
    ])
    func `known links open`(text: String, expected: DeepLink) throws {
        #expect(DeepLink(try #require(URL(string: text))) == expected)
    }

    @Test(arguments: ["pulse://metric/unknown", "pulse://tab/", "https://metric/recovery", "pulse://workout/123", "pulse://"])
    func `unknown links are ignored`(text: String) throws {
        #expect(DeepLink(try #require(URL(string: text))) == nil)
    }

    @Test func `each tab keeps its own path`() {
        let router = Router()
        router.push(.insights)
        router.tab = .health
        router.push(.metric(.steps))
        router.tab = .today
        #expect(router.path(for: .today) == [.insights])
        #expect(router.path(for: .health) == [.metric(.steps, day: nil)])
        #expect(router.path(for: .train).isEmpty)
    }

    @Test func `a link closes the open sheet`() {
        let router = Router()
        router.sheet = .settings
        router.open(.metric(.steps, day: nil))
        #expect(router.sheet == nil && router.tab == .health)
    }

    @Test func `launch arguments`() {
        let arguments = LaunchArguments(["Pulse", "-uiTesting", "-demo", "-appearance", "light", "-open", "pulse://device"])
        #expect(arguments.isDemo && arguments.isUITesting && !arguments.resetsState)
        #expect(arguments.appearance == .light && arguments.link == .device)
        #expect(LaunchArguments(["Pulse", "-open"]).link == nil)
    }
}
