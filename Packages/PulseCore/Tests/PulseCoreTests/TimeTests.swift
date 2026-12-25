import Foundation
import Testing
@testable import PulseCore

private let manila = TimeZone(identifier: "Asia/Manila")!
private let losAngeles = TimeZone(identifier: "America/Los_Angeles")!
private let newYork = TimeZone(identifier: "America/New_York")!

private func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

struct LocalDayTests {
    @Test func `ordinals round-trip across four centuries`() {
        for ordinal in stride(from: -80_000, through: 80_000, by: 37) {
            #expect(LocalDay(ordinal: ordinal).ordinal == ordinal)
        }
        #expect(LocalDay("1970-01-01")?.ordinal == 0)
    }

    @Test func `rejects impossible dates`() {
        #expect(LocalDay("2026-02-30") == nil)
        #expect(LocalDay("2024-02-29") != nil)
        #expect(LocalDay("2026-13-01") == nil)
        #expect(LocalDay("nonsense") == nil)
    }

    @Test func `weekdays follow ISO 8601`() throws {
        #expect(try #require(LocalDay("2026-12-25")).isoWeekday == 5)
        #expect(try #require(LocalDay("2026-12-25")).startOfWeek == LocalDay("2026-12-21"))
        #expect(try #require(LocalDay("1969-12-28")).isoWeekday == 7)
    }

    @Test func `encodes as a plain date string`() throws {
        let day = try #require(LocalDay("2026-03-08"))
        let data = try JSONEncoder().encode([day])
        #expect(String(decoding: data, as: UTF8.self) == "[\"2026-03-08\"]")
        #expect(try JSONDecoder().decode([LocalDay].self, from: data) == [day])
    }
}

struct TimeZoneTimelineTests {
    @Test(arguments: [("2026-03-08", 23.0), ("2026-11-01", 25.0), ("2026-06-01", 24.0)])
    func `daylight saving changes the length of a day`(text: String, hours: Double) throws {
        let interval = TimeZoneTimeline(timeZone: newYork).interval(for: try #require(LocalDay(text)))
        #expect(interval.duration == hours * 3600)
    }

    @Test(arguments: [(manila, losAngeles), (losAngeles, manila), (newYork, losAngeles)])
    func `days stay contiguous and consistent across travel`(from: TimeZone, to: TimeZone) throws {
        let timeline = TimeZoneTimeline(changes: [
            .init(from: .distantPast, timeZoneIdentifier: from.identifier),
            .init(from: date("2026-05-10T03:20:00Z"), timeZoneIdentifier: to.identifier),
        ])
        let first = try #require(LocalDay("2026-05-06"))
        for offset in 0..<9 {
            let interval = timeline.interval(for: first + offset)
            #expect(interval.end == timeline.interval(for: first + offset + 1).start)
            guard interval.duration > 0 else { continue }
            for step in stride(from: 0, to: interval.duration, by: 1800) {
                #expect(timeline.day(for: interval.start + step) == first + offset)
            }
        }
    }

    @Test func `merges repeated zones and falls back when empty`() {
        let timeline = TimeZoneTimeline(changes: [
            .init(from: date("2026-01-01T00:00:00Z"), timeZoneIdentifier: "Asia/Manila"),
            .init(from: date("2026-02-01T00:00:00Z"), timeZoneIdentifier: "Asia/Manila"),
        ])
        #expect(timeline.changes.count == 1)
        #expect(TimeZoneTimeline(changes: [], fallback: manila).timeZone(at: .now).identifier == "Asia/Manila")
    }
}

struct ModelTests {
    @Test func `R-R ticks survive Float storage exactly`() {
        for ticks in stride(from: UInt16(1), to: .max, by: 7) {
            let milliseconds = Float(Double(ticks) * 1000 / 1024)
            #expect(Double(milliseconds) * 1024 / 1000 == Double(ticks))
        }
    }

    @Test func `source priority is stable and honours overrides`() {
        let whoop = DataSource(id: "ble.w", kind: .whoop, name: "WHOOP")
        let watch = DataSource(id: "hk.w", kind: .appleWatch, name: "Watch")
        #expect(SourcePriority().ranked([watch, whoop], for: .heartRate).map(\.id) == [whoop.id, watch.id])
        let overridden = SourcePriority(overrides: [.heartRate: [.appleWatch]])
        #expect(overridden.ranked([whoop, watch], for: .heartRate).first?.id == watch.id)
        #expect(overridden.ranked([whoop, watch], for: .restingHeartRate).first?.id == whoop.id)
        #expect(SourcePriority(disabled: [whoop.id]).ranked([whoop, watch], for: .heartRate).map(\.id) == [watch.id])
    }

    @Test func `manual sleep subtracts reported awake time`() {
        let start = date("2026-05-10T15:00:00Z")
        let session = SleepSession(start: start, end: start + 8 * 3600, origin: .manual, sourceID: .manual,
                                   timeZoneIdentifier: "Asia/Manila", reportedAwakeMinutes: 30)
        #expect(session.asleepDuration == 7.5 * 3600)
        #expect(!session.hasStages)
    }

    @Test func `time in bed alone is not sleep`() {
        let start = date("2026-05-10T15:00:00Z")
        let session = SleepSession(start: start, end: start + 8 * 3600, origin: .imported, sourceID: "hk",
                                   timeZoneIdentifier: "Asia/Manila",
                                   stages: [.init(stage: .inBed, start: start, end: start + 8 * 3600)], hasInBedTimes: true)
        #expect(session.asleepDuration == nil)
    }
}

extension SourceID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(value) }
}
