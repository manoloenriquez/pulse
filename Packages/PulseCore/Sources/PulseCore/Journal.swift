import Foundation

public enum JournalAnswerType: String, Sendable, Codable, CaseIterable, Hashable {
    case yesNo, number, rating, time, text
}

public enum JournalMoment: String, Sendable, Codable, CaseIterable, Hashable {
    /// About how the day started: mood, soreness.
    case morning
    /// About what the day contained: alcohol, caffeine.
    case evening
}

public struct JournalQuestion: Hashable, Sendable, Codable, Identifiable {
    /// Built-in questions use a readable slug; custom ones use `custom.<uuid>`.
    public let id: String
    public var prompt: String
    public var shortName: String
    public var answerType: JournalAnswerType
    public var moment: JournalMoment
    public var unit: String?
    public var symbolName: String
    public var isEnabled: Bool
    public var sortOrder: Int
    public var isCustom: Bool

    public init(id: String, prompt: String, shortName: String, answerType: JournalAnswerType, moment: JournalMoment,
                unit: String? = nil, symbolName: String, isEnabled: Bool = true, sortOrder: Int, isCustom: Bool = false) {
        self.id = id
        self.prompt = prompt
        self.shortName = shortName
        self.answerType = answerType
        self.moment = moment
        self.unit = unit
        self.symbolName = symbolName
        self.isEnabled = isEnabled
        self.sortOrder = sortOrder
        self.isCustom = isCustom
    }
}

public enum JournalValue: Hashable, Sendable, Codable {
    case yesNo(Bool)
    case number(Double)
    /// 1…5
    case rating(Int)
    /// Minutes after local midnight.
    case time(minutes: Int)
    case text(String)

    /// Numeric form for analysis. Free text has none.
    public var numeric: Double? {
        switch self {
        case .yesNo(let value): value ? 1 : 0
        case .number(let value): value
        case .rating(let value): Double(value)
        case .time(let minutes): Double(minutes)
        case .text: nil
        }
    }
}

public struct JournalAnswer: Hashable, Sendable, Codable {
    public var day: LocalDay
    public var questionID: String
    public var value: JournalValue
    public var updatedAt: Date

    public init(day: LocalDay, questionID: String, value: JournalValue, updatedAt: Date = Date()) {
        self.day = day
        self.questionID = questionID
        self.value = value
        self.updatedAt = updatedAt
    }
}
