import Foundation
import GRDB
import PulseCore

extension PulseDatabase {
    public func questions() async throws -> [JournalQuestion] {
        try await writer.read { db in
            let questions: [JournalQuestion] = try db.records("SELECT payload FROM journal_question")
            return questions.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
        }
    }

    public func save(question: JournalQuestion) async throws {
        try await write([.journal]) { tx in
            try tx.db.execute(
                sql: "INSERT INTO journal_question VALUES(?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload",
                arguments: [question.id, try json(question)])
        }
    }

    public func deleteQuestion(id: String) async throws {
        try await write([.journal]) { tx in
            tx.days.formUnion(
                try Int.fetchAll(tx.db, sql: "SELECT day FROM journal_answer WHERE question=?", arguments: [id]))
            try tx.db.execute(sql: "DELETE FROM journal_question WHERE id=?", arguments: [id])
        }
    }

    public func answers(for day: LocalDay) async throws -> [JournalAnswer] {
        try await answers(in: DayRange(day, day))
    }

    public func answers(in range: DayRange) async throws -> [JournalAnswer] {
        try await writer.read {
            try $0.records(
                "SELECT payload FROM journal_answer WHERE day BETWEEN ? AND ? ORDER BY day,question",
                [range.first.ordinal, range.last.ordinal])
        }
    }

    public func save(answer: JournalAnswer) async throws {
        try await write([.journal]) { tx in
            tx.days.insert(answer.day.ordinal)
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO journal_answer VALUES(?,?,?)",
                arguments: [answer.day.ordinal, answer.questionID, try json(answer)])
        }
    }

    public func deleteAnswer(day: LocalDay, questionID: String) async throws {
        try await write([.journal]) { tx in
            tx.days.insert(day.ordinal)
            try tx.db.execute(
                sql: "DELETE FROM journal_answer WHERE day=? AND question=?", arguments: [day.ordinal, questionID])
        }
    }
}
