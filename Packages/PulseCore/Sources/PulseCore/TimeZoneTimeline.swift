import Foundation

/// Where the user has been, as a list of time-zone changes.
///
/// Days are contiguous and never overlap, including across travel: day `D` begins at the first
/// instant at which the user's local calendar had reached `D`, and ends when `D + 1` begins.
/// A westward flight therefore produces one long day, an eastward one a short day.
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

    public init(changes: [Change], fallback: TimeZone = .current) {
        var merged: [Change] = []
        for change in changes.sorted(by: { $0.from < $1.from })
        where merged.last?.timeZoneIdentifier != change.timeZoneIdentifier {
            merged.append(change)
        }
        self.changes = merged.isEmpty
            ? [Change(from: .distantPast, timeZoneIdentifier: fallback.identifier)]
            : merged
    }

    public init(timeZone: TimeZone) {
        self.init(changes: [], fallback: timeZone)
    }

    public func timeZone(at date: Date) -> TimeZone {
        (changes.last { $0.from <= date } ?? changes[0]).timeZone
    }

    /// The first instant at which the local calendar had reached `day`.
    public func start(of day: LocalDay) -> Date {
        for (index, change) in changes.enumerated() {
            let segmentStart = index == 0 ? Date.distantPast : change.from
            let segmentEnd = index + 1 < changes.count ? changes[index + 1].from : .distantFuture
            let candidate = max(day.start(in: change.timeZone), segmentStart)
            if candidate < segmentEnd { return candidate }
        }
        return day.start(in: changes[changes.count - 1].timeZone)
    }

    public func interval(for day: LocalDay) -> DateInterval {
        let start = start(of: day)
        return DateInterval(start: start, end: max(start, self.start(of: day + 1)))
    }

    public func interval(for range: DayRange) -> DateInterval {
        let start = start(of: range.first)
        return DateInterval(start: start, end: max(start, self.start(of: range.last + 1)))
    }

    /// The day `date` belongs to; always consistent with ``interval(for:)``.
    public func day(for date: Date) -> LocalDay {
        var day = LocalDay(date, in: timeZone(at: date))
        while start(of: day + 1) <= date { day = day + 1 }
        while start(of: day) > date { day = day - 1 }
        return day
    }
}
