import Foundation
import PulseCore

/// Pure rules behind the journal screens.
nonisolated enum JournalLogic {
    static let maximumNumber = 100_000.0
    static let maximumTextLength = 2_000

    /// Accepts the user's decimal separator or a point. `nil` for anything that is not a sensible amount.
    static func number(from text: String, locale: Locale = .current) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let separator = locale.decimalSeparator ?? "."
        let normalized = trimmed.replacingOccurrences(of: separator, with: ".")
        guard normalized.allSatisfy({ $0.isWholeNumber || $0 == "." }),
              let value = Double(normalized), value.isFinite, value >= 0, value <= maximumNumber else { return nil }
        return value
    }

    static func text(from input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(maximumTextLength))
    }

    static func step(forUnit unit: String?) -> Double { unit == "min" ? 15 : 1 }

    /// The first tap on either button starts at zero or one step, so nothing is assumed beforehand.
    static func stepped(_ value: Double?, by delta: Double) -> Double {
        min(maximumNumber, max(0, (value ?? 0) + delta))
    }

    /// Whether a stored value still fits the question's type.
    static func matches(_ value: JournalValue, _ type: JournalAnswerType) -> Bool {
        switch (value, type) {
        case (.yesNo, .yesNo), (.number, .number), (.rating, .rating), (.time, .time), (.text, .text): true
        default: false
        }
    }

    static func ordered(_ questions: [JournalQuestion]) -> [JournalQuestion] {
        questions.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
    }

    static func enabled(_ questions: [JournalQuestion], _ moment: JournalMoment) -> [JournalQuestion] {
        ordered(questions.filter { $0.isEnabled && $0.moment == moment })
    }

    /// Free text is optional, so it does not count towards a complete day.
    static func completeness(questions: [JournalQuestion], answered: Set<String>) -> (done: Int, total: Int) {
        let counted = questions.filter { $0.isEnabled && $0.answerType != .text }
        return (counted.filter { answered.contains($0.id) }.count, counted.count)
    }

    static func unansweredYesNo(questions: [JournalQuestion], answered: Set<String>) -> [JournalQuestion] {
        ordered(questions.filter { $0.isEnabled && $0.answerType == .yesNo && !answered.contains($0.id) })
    }

    /// True when the evening needs no reminder: there is nothing to ask, or all of it is answered.
    static func isEveningDone(questions: [JournalQuestion], answered: Set<String>) -> Bool {
        enabled(questions, .evening).filter { $0.answerType != .text }.allSatisfy { answered.contains($0.id) }
    }

    /// Words for 1…5.
    static func ratingWords(for questionID: String) -> [String] {
        switch questionID {
        case "mood": ["Very low", "Low", "Okay", "Good", "Great"]
        case "soreness": ["Not sore", "Slightly", "Moderately", "Very", "Extremely"]
        case "stress": ["Calm", "Slight", "Moderate", "High", "Very high"]
        default: ["Very low", "Low", "Medium", "High", "Very high"]
        }
    }

    static func clockDate(minutes: Int, calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: 2001, month: 1, day: 15, hour: minutes / 60 % 24, minute: minutes % 60)) ?? .now
    }

    static func clockMinutes(_ date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}
