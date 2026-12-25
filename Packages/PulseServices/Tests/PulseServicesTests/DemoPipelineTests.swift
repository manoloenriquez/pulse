import Foundation
import PulseCore
import PulseMetrics
import PulseStore
import Testing
@testable import PulseServices

private let manila = TimeZone(identifier: "Asia/Manila")!
/// A Wednesday, 20:30 in Manila.
private let evening = try! Date("2026-06-10T12:30:00Z", strategy: .iso8601)

/// One seeded and fully computed demo database, shared because building it is the expensive part.
private actor Demo {
    static let shared = Demo()
    private var task: Task<(PulseDatabase, [DailySummary]), any Error>?

    func value() async throws -> (database: PulseDatabase, summaries: [DailySummary]) {
        if task == nil {
            task = Task {
                let database = try PulseDatabase.inMemory()
                try await DemoSeeder(database: database).seedIfNeeded(now: evening, timeZone: manila)
                try await RollupCoordinator(database: database, now: { evening }).refresh()
                let today = LocalDay(evening, in: manila)
                return (database, try await database.summaries(in: DayRange(endingAt: today, count: 120)))
            }
        }
        return try await task!.value
    }
}

struct DemoPipelineTests {
    @Test func `raw demo inputs are deterministic`() async throws {
        func fingerprint() async -> [Double] {
            var values: [Double] = []
            await DemoPhysiology(now: evening, homeTimeZone: manila).forEachDay { _, day in
                values.append(day.heartRate.reduce(0) { $0 + $1.bpm } + day.quantities.reduce(0) { $0 + $1.value })
                values.append(Double(day.rr.first?.milliseconds.first ?? 0))
            }
            return values
        }
        let first = await fingerprint()
        #expect(first == (await fingerprint()))
        #expect(first.count == 240)
    }

    @Test func `the engine scores the whole history from raw data`() async throws {
        let (_, summaries) = try await Demo.shared.value()
        #expect(summaries.count == 120)
        let recovery = summaries.compactMap { $0.recovery.value?.score }
        #expect(recovery.count > 90)
        #expect(recovery.contains { $0 < 40 })
        #expect(recovery.contains { $0 > 75 })
        // Calibration comes first, and says so.
        #expect(summaries[4].recovery.reason.map { if case .calibrating = $0 { true } else { false } } == true)
        // Nights the band was not worn stay missing rather than becoming zero.
        for ago in [97, 53, 52, 20] { #expect(summaries[119 - ago].values[.sleepDuration] == nil) }
    }

    @Test func `measured RMSSD tracks what the simulator intended and is not derived from heart rate`() async throws {
        let (_, summaries) = try await Demo.shared.value()
        let values = summaries.compactMap { $0.values[.hrvRMSSD] }
        #expect(values.allSatisfy { (15...110).contains($0) })
        #expect(summaries.prefix(7).allSatisfy { $0.values[.hrvRMSSD] == nil }, "The first week's sensor had no R-R intervals")
    }

    @Test func `illness and travel leave their mark`() async throws {
        let (database, summaries) = try await Demo.shared.value()
        let ill = summaries[(119 - 62)...(119 - 60)].compactMap { $0.recovery.value?.score }
        let usual = summaries.suffix(30).compactMap { $0.recovery.value?.score }
        #expect(ill.reduce(0, +) / Double(ill.count) < usual.reduce(0, +) / Double(usual.count) - 15)
        #expect(try await database.timeZoneTimeline().changes.count == 3)
    }

    @Test func `the built-in relationship between alcohol and recovery is discoverable`() async throws {
        let (database, summaries) = try await Demo.shared.value()
        let answers = try await database.answers(in: DayRange(summaries[0].day, summaries[119].day))
        let withAlcohol = Set(answers.filter { $0.questionID == "alcohol" && $0.value == .yesNo(true) }.map { $0.day + 1 })
        let without = Set(answers.filter { $0.questionID == "alcohol" && $0.value == .yesNo(false) }.map { $0.day + 1 })
        func mean(_ days: Set<LocalDay>) -> Double {
            let scores = summaries.filter { days.contains($0.day) }.compactMap { $0.recovery.value?.score }
            return scores.reduce(0, +) / Double(max(scores.count, 1))
        }
        #expect(withAlcohol.count >= 10)
        #expect(mean(withAlcohol) < mean(without) - 8)
    }

    @Test func `every logged exercise exists in the library and records improve`() async throws {
        let (database, _) = try await Demo.shared.value()
        let known = Set(try await database.exercises().map(\.id))
        for lift in DemoPhysiology.lifts.values.joined() { #expect(known.contains(lift.exercise), "\(lift.exercise)") }
        let sets = try await database.sets(exerciseID: "bench-press", limit: 500)
        #expect(StrengthMath.personalRecords(sets: sets).count > 3)
    }

    @Test func `nothing is recorded in the future`() async throws {
        let (database, _) = try await Demo.shared.value()
        let future = DateInterval(start: evening.addingTimeInterval(1), duration: 7 * 86_400)
        #expect(try await database.heartRateMinutes(in: future).isEmpty)
        #expect(try await database.workouts(in: future).isEmpty)
        #expect(try await database.sleepSessions(in: future).isEmpty)
    }

    @Test func `a second refresh only touches today`() async throws {
        let (database, _) = try await Demo.shared.value()
        #expect(try await database.dirtyDays().isEmpty)
        let clock = ContinuousClock()
        let elapsed = try await clock.measure { try await RollupCoordinator(database: database, now: { evening }).refresh() }
        #expect(elapsed < .seconds(1))
    }
}
