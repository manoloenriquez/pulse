import Foundation
import GRDB
import PulseCore
import PulseDevices
import Testing
@testable import PulseServices
@testable import PulseStore

@Suite struct RecordingTests {
    @Test func `an hour from a simulated sensor is stored without loss`() async throws {
        let database = try PulseDatabase.inMemory()
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let provider = SimulatedWearableProvider(scenario: .steady, seed: 4, startDate: start, pace: .manual)
        let service = RecordingService(database: database, provider: provider)
        await service.start()
        await provider.connect(to: provider.deviceID)
        await provider.advance(by: 3_600)
        await service.flush()
        try await eventually { try await database.heartRateMinutes(in: DateInterval(start: start, duration: 3_600)).count >= 58 }

        let span = DateInterval(start: start, duration: 3_700)
        let minutes = try await database.heartRateMinutes(in: span)
        #expect(minutes.reduce(0) { $0 + $1.count } > 3_400)
        let beats = try await database.rrRuns(in: span).reduce(0) { $0 + $1.milliseconds.count }
        #expect(beats > 3_000)
        #expect(try await database.devices().first?.capabilities.contains(.heartbeatIntervals) == true)
        #expect(await service.isSaving)
    }

    @Test func `readings that cannot be stored are reported, kept and stored later`() async throws {
        let database = try PulseDatabase.inMemory()
        let provider = SimulatedWearableProvider(scenario: .steady, seed: 4, startDate: .now, pace: .manual)
        let (changes, continuation) = AsyncStream.makeStream(of: Bool.self)
        let service = RecordingService(database: database, provider: provider) { continuation.yield($0) }
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        func reading(_ seconds: Double) -> WearableUpdate {
            .heartRate(HeartRateSample(timestamp: start + seconds, bpm: 60, sourceID: SourceID("sensor"), origin: .liveBluetooth))
        }
        // Refuses writes the way a full disk does.
        try await database.writer.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only=1") }
        await service.handle(reading(0))
        #expect(await !service.isSaving)
        try await database.writer.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only=0") }
        await service.handle(reading(20))
        #expect(await service.isSaving)
        let minutes = try await database.heartRateMinutes(in: DateInterval(start: start - 60, duration: 180))
        #expect(minutes.reduce(0) { $0 + $1.count } == 2)
        continuation.finish()
        var seen: [Bool] = []
        for await change in changes { seen.append(change) }
        #expect(seen == [false, true])
    }

    @Test func `streaming refreshes are rate limited and edits are not`() async throws {
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(.gmt, at: .distantPast)
        let refresher = SummaryRefresher(database: database, coordinator: RollupCoordinator(database: database),
                                         streamingInterval: .seconds(600), editDelay: .milliseconds(10))
        await refresher.start()
        let today = LocalDay(Date(), in: .gmt)
        try await database.upsert(source: .manual)
        _ = try await database.insert(heartRate: [HeartRateSample(timestamp: Date(), bpm: 60, sourceID: .manual, origin: .liveBluetooth)])
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await database.summary(for: today) == nil)
        try await database.setSetting(.profile, UserProfile(name: "A"))
        try await eventually { try await database.summary(for: today) != nil }
    }

    private func eventually(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<200 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Condition was never met")
    }
}
