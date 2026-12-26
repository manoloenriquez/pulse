import Foundation

/// Where the user has been, as a list of time-zone changes.
///
/// Days are contiguous and never overlap, including across travel: day `D` begins at the first
/// instant at which the user's local calendar had reached `D`, and ends when `D + 1` begins.
/// A westward flight therefore produces one long day, an eastward one a short day.
///
/// With ``dayStarts`` a day begins with its night's sleep instead of at midnight. Scores and screens use that kind of day.
/// Without it, days are calendar days, which is what Apple Health's hourly totals are aligned to.
public struct TimeZoneTimeline: Sendable, Hashable, Codable {
    public struct Change: Sendable, Hashable, Codable {
        public let from: Date
        public let timeZoneIdentifier: String

        public init(from: Date, timeZoneIdentifier: String) {
            self.from = from
            self.timeZoneIdentifier = timeZoneIdentifier
        }

        public var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .gmt }
    }

    /// Ascending by `from`. The first change also covers all earlier time.
    public let changes: [Change]
    public var dayStarts: DayStarts?

    public init(changes: [Change], fallback: TimeZone = .current, dayStarts: DayStarts? = nil) {
        self.dayStarts = dayStarts
        var merged: [Change] = []
        for change in changes.sorted(by: { $0.from < $1.from })
        where merged.last?.timeZoneIdentifier != change.timeZoneIdentifier {
            merged.append(change)
        }
        self.changes = merged.isEmpty
            ? [Change(from: .distantPast, timeZoneIdentifier: fallback.identifier)]
            : merged
    }

    public init(timeZone: TimeZone, dayStarts: DayStarts? = nil) {
        self.init(changes: [], fallback: timeZone, dayStarts: dayStarts)
    }

    public func timeZone(at date: Date) -> TimeZone {
        (changes.last { $0.from <= date } ?? changes[0]).timeZone
    }

    /// The first instant of `day`: when its night began, or midnight for calendar days.
    public func start(of day: LocalDay) -> Date {
        guard let dayStarts else { return calendarStart(of: day) }
        if let night = dayStarts.nights[day] { return night }
        // The next night ends the day, even if it began before the usual time. Travel can leave out a date, so look past one.
        let next = (1...Self.reach).lazy.compactMap { dayStarts.nights[day + $0] }.first
        return min(instant(of: day, minutes: dayStarts.fallbackMinutes), next ?? .distantFuture)
    }

    /// A night can move the start of this many days before its own.
    public static let reach = 3

    /// The first instant at which the local calendar had reached `day`.
    public func calendarStart(of day: LocalDay) -> Date { instant(of: day, minutes: 0) }

    /// The first instant at which the local calendar and clock had reached this time on `day`.
    public func instant(of day: LocalDay, minutes: Int) -> Date {
        func local(_ zone: TimeZone) -> Date {
            let midnight = day.start(in: zone)
            guard minutes > 0 else { return midnight }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            return calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: midnight) ?? midnight
        }
        for (index, change) in changes.enumerated() {
            let segmentStart = index == 0 ? Date.distantPast : change.from
            let segmentEnd = index + 1 < changes.count ? changes[index + 1].from : .distantFuture
            let candidate = max(local(change.timeZone), segmentStart)
            if candidate < segmentEnd { return candidate }
        }
        return local(changes[changes.count - 1].timeZone)
    }

    public func interval(for day: LocalDay) -> DateInterval {
        let start = start(of: day)
        return DateInterval(start: start, end: max(start, self.start(of: day + 1)))
    }

    public func interval(for range: DayRange) -> DateInterval {
        let start = start(of: range.first)
        return DateInterval(start: start, end: max(start, self.start(of: range.last + 1)))
    }

    /// The date on the calendar at `date`, whatever a day means here.
    public func calendarDay(for date: Date) -> LocalDay {
        guard dayStarts != nil else { return day(for: date) }
        return TimeZoneTimeline(changes: changes).day(for: date)
    }

    /// From the first midnight to the last, for charts with one mark per day.
    public func calendarInterval(for range: DayRange) -> DateInterval {
        let start = calendarStart(of: range.first)
        return DateInterval(start: start, end: max(start, calendarStart(of: range.last + 1)))
    }

    /// The day `date` belongs to; always consistent with ``interval(for:)``.
    public func day(for date: Date) -> LocalDay {
        var day = LocalDay(date, in: timeZone(at: date))
        while start(of: day + 1) <= date { day = day + 1 }
        while start(of: day) > date { day = day - 1 }
        return day
    }
}
