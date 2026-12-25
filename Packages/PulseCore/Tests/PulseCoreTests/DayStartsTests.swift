import Foundation
import Testing
@testable import PulseCore

private let manila = TimeZone(identifier: "Asia/Manila")!

private func at(_ text: String, _ zone: TimeZone = manila) -> Date {
    let style = Date.ISO8601FormatStyle(timeZone: zone).year().month().day().time(includingFractionalSeconds: false)
    return try! style.parse(text + ":00")
}

private func sleep(_ start: String, _ end: String, asleep: Double? = nil, nap: Bool = false, _ zone: TimeZone = manila) -> SleepSession {
    let from = at(start, zone), to = at(end, zone)
    let stages = [SleepStageInterval(stage: .core, start: from, end: asleep.map { from + $0 * 60 } ?? to)]
    return SleepSession(start: from, end: to, isNap: nap, origin: .imported, sourceID: "test", timeZoneIdentifier: zone.identifier, stages: stages)
}

private func timeline(_ sessions: [SleepSession], wake: Int = 420, _ zone: TimeZone = manila) -> TimeZoneTimeline {
    let calendar = TimeZoneTimeline(timeZone: zone)
    return TimeZoneTimeline(timeZone: zone, dayStarts: DayStarts(nights: DayStarts.nights(in: sessions, calendar: calendar, usualWakeMinutes: wake), usualWakeMinutes: wake))
}

struct DayStartsTests {
    private let monday = LocalDay("2026-12-21")!

    @Test func `a workout after midnight belongs to the day before, until the night is known and after it`() {
        let before = timeline([sleep("2026-12-20T23:00", "2026-12-21T07:00")])
        #expect(before.day(for: at("2026-12-22T00:30")) == monday)
        #expect(before.day(for: at("2026-12-22T03:59")) == monday)
        #expect(before.day(for: at("2026-12-22T04:00")) == monday + 1, "nobody stays in yesterday for ever")

        let after = timeline([sleep("2026-12-20T23:00", "2026-12-21T07:00"), sleep("2026-12-22T02:10", "2026-12-22T09:00")])
        #expect(after.day(for: at("2026-12-22T00:30")) == monday)
        #expect(after.start(of: monday + 1) == at("2026-12-22T02:10"))
        #expect(after.interval(for: monday) == DateInterval(start: at("2026-12-20T23:00"), end: at("2026-12-22T02:10")))
    }

    @Test func `a night after the usual start moves the start back`() {
        let late = timeline([sleep("2026-12-22T05:20", "2026-12-22T11:40")])
        #expect(late.day(for: at("2026-12-22T04:40")) == monday)
        #expect(late.day(for: at("2026-12-22T05:20")) == monday + 1)
    }

    @Test func `the start without a night follows the usual wake time`() {
        #expect(timeline([], wake: 420).start(of: monday) == at("2026-12-21T04:00"))
        #expect(timeline([], wake: 600).start(of: monday) == at("2026-12-21T07:00"))
        #expect(timeline([], wake: 60).start(of: monday) == at("2026-12-21T00:00"))
        #expect(timeline([], wake: 1_200).start(of: monday) == at("2026-12-21T17:00"))
    }

    @Test func `dozing off, naps and an evening on the sofa start no day`() {
        let sessions = [
            sleep("2026-12-21T00:10", "2026-12-21T00:50"), sleep("2026-12-21T14:00", "2026-12-21T16:00", nap: true),
            sleep("2026-12-21T20:00", "2026-12-21T23:00"),
        ]
        #expect(DayStarts.nights(in: sessions, calendar: TimeZoneTimeline(timeZone: manila), usualWakeMinutes: 420).isEmpty)
        // Hours in bed without sleep are not a night either.
        #expect(timeline([sleep("2026-12-20T23:00", "2026-12-21T06:00", asleep: 20)]).start(of: monday) == at("2026-12-21T04:00"))
    }

    @Test func `a broken night is one night, a workout between two sleeps is not`() {
        let broken = timeline([sleep("2026-12-20T22:30", "2026-12-21T01:30"), sleep("2026-12-21T03:00", "2026-12-21T07:00")])
        #expect(broken.start(of: monday) == at("2026-12-20T22:30"))
        let early = timeline([sleep("2026-12-20T20:00", "2026-12-20T23:00"), sleep("2026-12-21T02:30", "2026-12-21T08:00")])
        #expect(early.start(of: monday) == at("2026-12-21T02:30"))
        #expect(early.day(for: at("2026-12-21T00:30")) == monday - 1)
    }

    @Test func `the first part of a broken night is not also the night of the day before`() {
        let line = timeline([sleep("2026-12-21T20:00", "2026-12-21T23:00"), sleep("2026-12-22T00:00", "2026-12-22T07:00")], wake: 1_200)
        #expect(line.dayStarts?.nights == [monday + 1: at("2026-12-21T20:00")])
        #expect(line.day(for: at("2026-12-22T08:00")) == monday + 1)
    }

    @Test func `lying awake in bed still belongs to the evening`() {
        var night = sleep("2026-12-20T23:00", "2026-12-21T07:00")
        night.hasInBedTimes = true
        night.stages = [.init(stage: .awake, start: night.start, end: at("2026-12-21T01:30")),
                        .init(stage: .core, start: at("2026-12-21T01:30") + 42, end: night.end)]
        #expect(timeline([night]).start(of: monday) == at("2026-12-21T01:30"), "whole minutes")
        night.stages = [.init(stage: .awake, start: night.start, end: night.end)]
        #expect(timeline([night]).start(of: monday) == at("2026-12-21T04:00"), "awake all night is no night")
        night.stages = []
        #expect(timeline([night]).start(of: monday) == at("2026-12-20T23:00"), "time in bed is all this source knows")
    }

    @Test func `someone who always sleeps in the afternoon has a day too, and a normal night on a day off`() {
        let sessions = [sleep("2026-12-21T13:00", "2026-12-21T20:00"), sleep("2026-12-22T23:00", "2026-12-23T07:00")]
        #expect(timeline(sessions, wake: 1_200).start(of: monday) == at("2026-12-21T13:00"))
        #expect(timeline(sessions, wake: 1_200).start(of: monday + 2) == at("2026-12-22T23:00"))
        #expect(timeline(sessions, wake: 420).start(of: monday) == at("2026-12-21T04:00"))
    }

    @Test func `sleeping through the morning after a night shift starts the day`() {
        let shift = timeline([sleep("2026-12-21T09:00", "2026-12-21T16:30")], wake: 1_020)
        #expect(shift.start(of: monday) == at("2026-12-21T09:00"))
        #expect(shift.day(for: at("2026-12-21T06:00")) == monday - 1)
    }

    @Test func `crossing the date line leaves no time in two days`() {
        let auckland = "Pacific/Auckland", utc = TimeZone.gmt
        let changes = [TimeZoneTimeline.Change(from: .distantPast, timeZoneIdentifier: "Pacific/Honolulu"),
                       .init(from: at("2026-12-21T23:30", utc) + 30, timeZoneIdentifier: auckland)]
        let calendar = TimeZoneTimeline(changes: changes)
        var asleep = sleep("2026-12-21T23:30", "2026-12-22T11:30", utc)
        asleep.start += 45
        asleep.stages[0].start += 45
        let nights = DayStarts.nights(in: [asleep], calendar: calendar, usualWakeMinutes: 1_200)
        #expect(nights == [monday + 2: at("2026-12-21T23:30", utc)])
        let line = TimeZoneTimeline(changes: changes, dayStarts: DayStarts(nights: nights, usualWakeMinutes: 1_200))
        let starts = DayRange(monday - 3, monday + 4).days.map(line.start)
        #expect(starts == starts.sorted())
        #expect(line.start(of: monday) == at("2026-12-21T23:30", utc), "the night ends Monday, although a date lies in between")
        let moment = at("2026-12-22T02:00", utc)
        #expect(DayRange(monday - 3, monday + 4).days.filter { line.interval(for: $0).start <= moment && moment < line.interval(for: $0).end } == [line.day(for: moment)])
    }

    @Test func `after a flight the usual time is that of the place of arrival`() {
        let changes = [TimeZoneTimeline.Change(from: .distantPast, timeZoneIdentifier: "GMT"), .init(from: at("2026-12-21T01:00", .gmt), timeZoneIdentifier: "Asia/Tokyo")]
        let line = TimeZoneTimeline(changes: changes, dayStarts: DayStarts())
        #expect(line.start(of: monday) == at("2026-12-21T01:00", .gmt), "it is ten in the morning there")
        #expect(line.start(of: monday + 1) == at("2026-12-22T04:00", TimeZone(identifier: "Asia/Tokyo")!))
    }

    @Test(arguments: ["2026-11-01", "2026-03-08"])
    func `noon is noon when the clocks change`(date: String) throws {
        let york = TimeZone(identifier: "America/New_York")!, day = try #require(LocalDay(date))
        #expect(timeline([sleep("\(date)T11:30", "\(date)T18:00", york)], york).start(of: day) == at("\(date)T11:30", york))
        #expect(timeline([sleep("\(date)T12:30", "\(date)T18:00", york)], york).start(of: day) == at("\(date)T04:00", york))
        #expect(timeline([sleep("\(day - 1)T12:30", "\(date)T00:30", york)], york).start(of: day) == at("\(day - 1)T12:30", york))
    }

    @Test func `ten years of nights are worked out quickly`() {
        let calendar = TimeZoneTimeline(timeZone: manila)
        let sessions = (0..<3650).map { offset in
            let start = calendar.calendarStart(of: monday - offset) - 3600
            return SleepSession(start: start, end: start + 28_800, origin: .manual, sourceID: .manual, timeZoneIdentifier: manila.identifier)
        }
        var nights: [LocalDay: Date] = [:]
        let time = ContinuousClock().measure { nights = DayStarts.nights(in: sessions, calendar: calendar, usualWakeMinutes: 420) }
        print("ten years of nights: \(time)")
        #expect(nights.count == 3650)
        #expect(time < .seconds(3))
    }

    @Test(arguments: [("Pacific/Honolulu", "Pacific/Auckland"), ("Pacific/Auckland", "Pacific/Honolulu"), ("Asia/Manila", "America/Los_Angeles"), ("America/Los_Angeles", "Asia/Manila"), ("America/New_York", "America/New_York")])
    func `days follow one another without gaps, across travel and clock changes`(from: String, to: String) {
        let start = LocalDay("2026-03-04")!, zone = TimeZone(identifier: from)!
        var random = SystemRandomNumberGenerator()
        for wake in stride(from: 0, to: 1440, by: 72) {
            let changes = [TimeZoneTimeline.Change(from: .distantPast, timeZoneIdentifier: from),
                           .init(from: at("2026-03-07T13:20", zone), timeZoneIdentifier: to)]
            let calendar = TimeZoneTimeline(changes: changes)
            let sessions = (0..<9).filter { _ in Bool.random(using: &random) }.map { offset in
                let bed = calendar.calendarStart(of: start + offset) + Double.random(in: -5 * 3600...6 * 3600, using: &random)
                return SleepSession(start: bed, end: bed + Double.random(in: 5400...30_000, using: &random), origin: .manual, sourceID: .manual,
                                    timeZoneIdentifier: from)
            }
            let line = TimeZoneTimeline(changes: changes, dayStarts: DayStarts(nights: DayStarts.nights(in: sessions, calendar: calendar, usualWakeMinutes: wake), usualWakeMinutes: wake))
            for day in DayRange(start - 1, start + 9).days {
                let interval = line.interval(for: day)
                #expect(interval.end == line.start(of: day + 1))
                for step in stride(from: 0, to: interval.duration, by: 1800) { #expect(line.day(for: interval.start + step) == day) }
            }
        }
    }
}
