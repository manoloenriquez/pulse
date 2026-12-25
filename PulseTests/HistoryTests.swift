import Foundation
import PulseCore
import PulseDevices
import PulseServices
import PulseStore
import Testing
@testable import Pulse

@Suite struct HistoryTests {
    private let now = Date(timeIntervalSince1970: 1_780_000_000)

    private func store(_ database: PulseDatabase) -> HistoryStore { HistoryStore(database: database, now: { now }) }

    @Test func `an empty store offers nothing invented`() async throws {
        let history = store(try .inMemory())
        await history.start()
        #expect(history.isLoaded && history.summaries.isEmpty && history.firstDay == nil)
        #expect(history.trend(.recovery, endingAt: history.today, count: 7) == Array(repeating: nil, count: 7))
        #expect(history.typicalRange(.recovery, before: history.today) == nil)
        #expect(Coach.recommendations(history: history).isEmpty)
        let snapshot = WidgetSnapshot(history: history, isDemo: false, showsOnLockScreen: false)
        #expect(snapshot.recovery.value == nil && snapshot.sleep.value == nil && snapshot.strain.value == nil)
    }

    @Test func `the typical range needs two weeks and ignores the day itself`() async throws {
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(.gmt, at: now.addingTimeInterval(-100 * 86_400))
        let today = LocalDay(now, in: .gmt)
        for offset in 0...13 {
            _ = try await database.commit(summary: DailySummary(day: today - offset, values: [.recovery: offset == 0 ? 99 : 50 + Double(offset % 2)]), generation: nil)
        }
        let history = store(database)
        await history.start()
        #expect(history.typicalRange(.recovery, before: history.today) == nil, "thirteen earlier days are too few")
        _ = try await database.commit(summary: DailySummary(day: today - 14, values: [.recovery: 50]), generation: nil)
        try await waitUntil { history.summary(for: today - 14) != nil }
        let range = try #require(history.typicalRange(.recovery, before: history.today))
        #expect(range.lower >= 50 && range.upper <= 51 && range.count == 14)
    }

    @Test func `today lasts until the night is over, on screens and widgets`() async throws {
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(.gmt, at: now.addingTimeInterval(-100 * 86_400))
        try await database.upsert(source: .manual)
        let monday = LocalDay("2026-12-21")!, midnight = (monday + 1).start(in: .gmt)
        nonisolated(unsafe) var clock = midnight + 1800
        let history = HistoryStore(database: database, now: { clock })
        await history.start()
        #expect(history.today == monday)
        #expect(history.todayEnds == midnight + 4 * 3600)
        let snapshot = WidgetSnapshot(history: history, isDemo: false, showsOnLockScreen: false)
        #expect(snapshot.day == "2026-12-21" && !snapshot.isOutdated(at: midnight + 3600) && snapshot.isOutdated(at: midnight + 4 * 3600))

        clock = midnight + 9 * 3600
        try await database.upsert(sleep: SleepSession(start: midnight + 2 * 3600, end: clock - 60, origin: .manual, sourceID: .manual, timeZoneIdentifier: "GMT"))
        try await waitUntil { history.today == monday + 1 }
        #expect(history.timeline.start(of: monday + 1) == midnight + 2 * 3600)
    }

    @Test func `changes in the store reach the screens`() async throws {
        let database = try PulseDatabase.inMemory()
        let history = store(database)
        await history.start()
        let revision = history.revision
        try await history.save(profile: UserProfile(name: "Sam"))
        #expect(history.profile.name == "Sam")
        try await waitUntil { history.revision > revision }
        #expect(try await database.setting(.profile).name == "Sam")
    }

    @Test func `demo and own data use different files and only the demo is simulated`() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let preferences = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let own = try AppServices(isDemo: false, directory: folder, preferences: preferences)
        let demo = try AppServices(isDemo: true, directory: folder, preferences: preferences)
        #expect(own.databaseURL != demo.databaseURL)
        #expect(demo.provider is SimulatedWearableProvider && !(own.provider is SimulatedWearableProvider))
        #expect(demo.health.status == .unavailable, "the demo has no way to reach Apple Health")
        try await demo.database.upsert(source: DataSource(id: SourceID("demo"), kind: .simulated, name: "Demo"))
        #expect(try await own.database.sources().allSatisfy { $0.kind != .simulated })
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(30)) }
        #expect(condition())
    }
}
