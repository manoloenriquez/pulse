import Foundation
import Observation
import OSLog
import PulseCore
import PulseStore

/// Questions and answers for one day, saved one at a time as they are given.
@Observable
final class JournalStore {
    private static let log = Logger(subsystem: "Pulse", category: "journal")

    private(set) var day: LocalDay?
    private(set) var questions: [JournalQuestion] = []
    private(set) var answers: [String: JournalValue] = [:]
    private(set) var workouts: [Workout] = []
    /// Questions answered "No" by the last bulk action, so that it can be undone.
    private(set) var filled: [String] = []
    private(set) var loadFailed = false
    var saveError: String?

    @ObservationIgnored private var database: PulseDatabase?
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var mutations = 0

    var completeness: (done: Int, total: Int) {
        JournalLogic.completeness(questions: questions, answered: Set(answers.keys))
    }

    func load(day requested: LocalDay, database: PulseDatabase, timeline: TimeZoneTimeline) async {
        self.database = database
        if day != requested {
            day = nil
            filled = []
        }
        await tail?.value
        let before = mutations
        do {
            let questions = try await database.questions()
            let stored = try await database.answers(for: requested)
            let workouts = try await database.workouts(in: timeline.interval(for: requested))
                .filter { timeline.day(for: $0.start) == requested }
            guard !Task.isCancelled else { return }
            // An answer given while reading wins; the change it makes triggers another load.
            if before != mutations, day == requested { return }
            let types = Dictionary(questions.map { ($0.id, $0.answerType) }, uniquingKeysWith: { first, _ in first })
            self.questions = questions
            answers = Dictionary(stored.filter { answer in
                types[answer.questionID].map { JournalLogic.matches(answer.value, $0) } ?? false
            }.map { ($0.questionID, $0.value) }, uniquingKeysWith: { _, new in new })
            self.workouts = workouts
            day = requested
            loadFailed = false
        } catch {
            Self.log.error("Load failed: \(error.localizedDescription, privacy: .public)")
            loadFailed = true
        }
    }

    /// `nil` clears the answer.
    func set(_ value: JournalValue?, for questionID: String, on target: LocalDay) {
        if day == target {
            guard answers[questionID] != value else { return }
            answers[questionID] = value
            filled.removeAll { $0 == questionID }
        }
        write { database in
            if let value {
                try await database.save(answer: JournalAnswer(day: target, questionID: questionID, value: value))
            } else {
                try await database.deleteAnswer(day: target, questionID: questionID)
            }
        }
    }

    func answerRemainingNo() {
        guard let day else { return }
        let remaining = JournalLogic.unansweredYesNo(questions: questions, answered: Set(answers.keys)).map(\.id)
        for id in remaining { set(.yesNo(false), for: id, on: day) }
        filled = remaining
    }

    func undoFill() {
        guard let day else { return }
        for id in filled { set(nil, for: id, on: day) }
        filled = []
    }

    private func write(_ operation: @escaping @Sendable (PulseDatabase) async throws -> Void) {
        guard let database else { return }
        mutations += 1
        let previous = tail
        tail = Task { [weak self] in
            // Writes run in the order the user made them.
            await previous?.value
            do {
                try await operation(database)
            } catch {
                Self.log.error("Save failed: \(error.localizedDescription, privacy: .public)")
                self?.saveError = "That answer could not be saved. Try again."
                await self?.restore()
            }
        }
    }

    /// Shows what is really stored after a failed write.
    private func restore() async {
        guard let database, let day, let stored = try? await database.answers(for: day) else { return }
        answers = Dictionary(stored.map { ($0.questionID, $0.value) }, uniquingKeysWith: { _, new in new })
        filled = []
    }
}
