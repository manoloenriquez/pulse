import PulseCore
import SwiftUI

/// The Journal section of the Today screen. No card of its own beyond the rows, so it can be placed freely.
struct JournalTodaySection: View {
    let day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router
    @State private var store = JournalStore()
    @State private var lastAnswered: JournalQuestion?

    private static let quickCount = 3

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Journal", subtitle: subtitle) {
                Button("Open") { open() }
                    .buttonStyle(TextActionStyle(alignment: .trailing))
                    .accessibilityLabel("Open journal")
                    .accessibilityIdentifier("journal.open")
            }
            if store.day == day {
                ForEach(Array(quick.enumerated()), id: \.element.id) { index, question in
                    if index > 0 { Divider().overlay(Palette.hairline) }
                    JournalQuestionRow(question: question, value: store.answers[question.id]) { value in
                        store.set(value, for: question.id, on: day)
                        lastAnswered = value == nil ? nil : question
                    }
                }
                if let lastAnswered { undoRow(lastAnswered) }
            } else if store.loadFailed {
                Text("Journal answers could not be loaded.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
        .motionAware(value: store.answers.count)
        .journalErrorAlert(store)
        .task(id: JournalQuery(day: day, revision: history.revision)) {
            await store.load(day: day, database: history.database, timeline: history.timeline)
        }
        .onChange(of: day) { lastAnswered = nil }
    }

    private var subtitle: String? {
        guard store.day == day else { return nil }
        let completeness = store.completeness
        if completeness.total == 0 { return "No questions turned on" }
        return completeness.done == completeness.total ? "All answered" : "\(completeness.done) of \(completeness.total) answered"
    }

    /// The first few unanswered questions that take one tap.
    private var quick: [JournalQuestion] {
        let all = JournalLogic.enabled(store.questions, .morning) + JournalLogic.enabled(store.questions, .evening)
        return Array(all.filter { ($0.answerType == .yesNo || $0.answerType == .rating) && store.answers[$0.id] == nil }
            .prefix(Self.quickCount))
    }

    private func undoRow(_ question: JournalQuestion) -> some View {
        HStack {
            Text("Saved \(question.shortName.lowercased())").font(.footnote).foregroundStyle(Palette.textSecondary)
            Spacer()
            Button("Undo") {
                store.set(nil, for: question.id, on: day)
                lastAnswered = nil
            }
            .font(.footnote.weight(.semibold)).buttonStyle(TextActionStyle(alignment: .trailing))
        }
    }

    private func open() {
        router.requestedDay = day
        router.tab = .journal
    }
}
