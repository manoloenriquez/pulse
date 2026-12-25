import Foundation

/// A civil calendar day, independent of any time zone.
///
/// Physiological data is stored in absolute time. A `LocalDay` only acquires a concrete
/// interval through a ``TimeZoneTimeline``, which knows where the user was.
public struct LocalDay: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Fails if the components do not name a real Gregorian date (for example 30 February).
    public init?(year: Int, month: Int, day: Int) {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        let candidate = LocalDay(unchecked: year, month, day)
        guard LocalDay(ordinal: candidate.ordinal) == candidate else { return nil }
        self = candidate
    }

    private init(unchecked year: Int, _ month: Int, _ day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The civil day containing `date` in `timeZone`.
    public init(_ date: Date, in timeZone: TimeZone) {
        let seconds = date.timeIntervalSince1970 + Double(timeZone.secondsFromGMT(for: date))
        self.init(ordinal: Int((seconds / 86_400).rounded(.down)))
    }

    /// Days since 1970-01-01. Proleptic Gregorian; pure arithmetic, so it is cheap and time-zone free.
    public var ordinal: Int {
        // Howard Hinnant's public-domain "days_from_civil".
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let shiftedMonth = month > 2 ? month - 3 : month + 9
        let dayOfYear = (153 * shiftedMonth + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    public init(ordinal: Int) {
        let z = ordinal + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let shiftedMonth = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * shiftedMonth + 2) / 5 + 1
        let month = shiftedMonth < 10 ? shiftedMonth + 3 : shiftedMonth - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        self.init(unchecked: year, month, day)
    }

    /// Parses `yyyy-MM-dd`.
    public init?(_ text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public var description: String {
        func pad(_ value: Int, _ width: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    /// 1 = Monday … 7 = Sunday (ISO 8601).
    public var isoWeekday: Int {
        let remainder = (ordinal + 3) % 7
        return (remainder < 0 ? remainder + 7 : remainder) + 1
    }

    /// The Monday that starts this day's ISO week.
    public var startOfWeek: LocalDay { self - (isoWeekday - 1) }
    public var startOfMonth: LocalDay { LocalDay(unchecked: year, month, 1) }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.ordinal < rhs.ordinal }
    public static func + (day: Self, offset: Int) -> Self { LocalDay(ordinal: day.ordinal + offset) }
    public static func - (day: Self, offset: Int) -> Self { LocalDay(ordinal: day.ordinal - offset) }
    public static func - (lhs: Self, rhs: Self) -> Int { lhs.ordinal - rhs.ordinal }

    /// Midnight (or the first instant that exists, on a DST gap) of this day in `timeZone`.
    public func start(in timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
        return calendar.startOfDay(for: noon ?? Date(timeIntervalSince1970: Double(ordinal) * 86_400))
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = LocalDay(text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid day \(text)")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

/// An inclusive span of days.
public struct DayRange: Hashable, Sendable, Codable {
    public let first: LocalDay
    public let last: LocalDay

    public init(_ first: LocalDay, _ last: LocalDay) {
        self.first = min(first, last)
        self.last = max(first, last)
    }

    /// The `count` days ending with `last`.
    public init(endingAt last: LocalDay, count: Int) {
        self.init(last - (max(1, count) - 1), last)
    }

    public var count: Int { last - first + 1 }
    public var days: [LocalDay] { (0..<count).map { first + $0 } }
    public func contains(_ day: LocalDay) -> Bool { first <= day && day <= last }
    /// The equally long range immediately before this one.
    public var preceding: DayRange { DayRange(first - count, first - 1) }
}
