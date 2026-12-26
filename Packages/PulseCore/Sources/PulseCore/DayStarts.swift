import Foundation

/// When each day begins for someone who does not live by midnight.
///
/// Day `D` begins with the night that ends on `D`, so a workout after midnight and before bed still belongs to the day before,
/// and everything measured overnight belongs to the day of waking. A night is only known once it is over. Until then, and for
/// days without one, the day begins a few hours before the usual wake time.
public struct DayStarts: Hashable, Sendable, Codable {
    /// When the person fell asleep for the night that ended on this day, in whole minutes.
    public var nights: [LocalDay: Date]
    /// Minutes after local midnight.
    public var usualWakeMinutes: Int

    public init(nights: [LocalDay: Date] = [:], usualWakeMinutes: Int = UserProfile().typicalWakeMinutes) {
        self.nights = nights
        self.usualWakeMinutes = usualWakeMinutes
    }

    /// Shorter sleep is dozing off, not the end of a day.
    public static let shortestNight: TimeInterval = 90 * 60
    /// Awake for no longer than this between two stretches of sleep is still the same night.
    static let longestBreak: TimeInterval = 2 * 3600

    /// Minutes after midnight at which a day begins without a recorded night.
    public var fallbackMinutes: Int { min(max(usualWakeMinutes - 180, 0), 1439) }

    /// - Parameter sessions: Already resolved to one source at any moment.
    public static func nights(in sessions: [SleepSession], calendar: TimeZoneTimeline, usualWakeMinutes: Int) -> [LocalDay: Date] {
        // Without measured sleep, hours in bed are the best there is. Hours recorded as awake are not.
        let long = sessions.filter { !$0.isNap && $0.end > $0.start && ($0.asleepDuration ?? ($0.stages.isEmpty ? $0.interval.duration : 0)) >= shortestNight }
            .sorted { $0.start < $1.start }
        func instant(_ day: LocalDay, _ minutes: Int) -> Date {
            minutes < 1440 ? calendar.instant(of: day, minutes: minutes) : calendar.instant(of: day + 1, minutes: minutes - 1440)
        }
        let usualEnd = usualWakeMinutes + 5 * 60
        var candidates: [LocalDay: [Int]] = [:]
        for (index, session) in long.enumerated() {
            let day = calendar.calendarDay(for: session.end)
            // From noon to noon, or around the usual wake time of someone who sleeps through the afternoon.
            // Falling asleep on the sofa at eight in the evening has not started a new day.
            guard (instant(day - 1, 720)...instant(day, 720)).contains(session.start)
                    || (instant(day - 1, usualEnd)..<instant(day, usualEnd)).contains(session.start) else { continue }
            candidates[day, default: []].append(index)
        }
        var result: [LocalDay: Date] = [:]
        for day in candidates.keys.sorted() {
            guard let indexes = candidates[day], let main = indexes.map({ long[$0] }).mainNight,
                  let index = indexes.first(where: { long[$0].id == main.id }) else { continue }
            let noon = instant(day - 1, 720)
            var night = main
            for session in long[..<index].reversed() {
                guard session.start >= noon else { break }
                if night.start.timeIntervalSince(session.end) <= longestBreak { night = session }
            }
            // Lying awake in bed still belongs to the evening. Heart rate is kept by the minute, so no minute is ever divided.
            let onset = night.stages.first { $0.stage.isAsleep }?.start ?? night.start
            let start = Date(timeIntervalSince1970: (onset.timeIntervalSince1970 / 60).rounded(.down) * 60)
            // Sleep that turned out to be the first part of this night is not also the night of the day before.
            for earlier in 1...TimeZoneTimeline.reach where result[day - earlier].map({ $0 >= start }) == true { result[day - earlier] = nil }
            result[day] = start
        }
        return result
    }
}

extension Sequence<SleepSession> {
    /// The night that counts: the one with the most measured sleep. Time in bed only decides between equals.
    public var mainNight: SleepSession? {
        filter { !$0.isNap }.max { ($0.asleepDuration ?? 0, $0.interval.duration) < ($1.asleepDuration ?? 0, $1.interval.duration) }
    }
}
