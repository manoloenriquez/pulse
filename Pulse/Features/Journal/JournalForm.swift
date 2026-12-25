import PulseCore
import SwiftUI

/// The day's questions, grouped by moment. Used by the Journal tab and the entry sheet.
struct JournalForm: View {
    let store: JournalStore
    let day: LocalDay
    let onManage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            JournalDaySummary(store: store)
            if store.questions.contains(where: \.isEnabled) {
                group("Morning", .morning)
                group("Evening", .evening)
                JournalFillBar(store: store)
            } else {
                EmptyState(symbol: "square.and.pencil", title: "No questions turned on",
                           message: "Choose what you want to keep track of. Answers can later be compared with your sleep and recovery.",
                           actionTitle: "Choose questions", action: onManage)
            }
        }
        // A new day gets fresh controls, so a half-typed value never moves to another day.
        .id(day)
    }

    @ViewBuilder private func group(_ title: String, _ moment: JournalMoment) -> some View {
        let questions = JournalLogic.enabled(store.questions, moment)
        if !questions.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader(title, subtitle: moment == .morning ? "How the day started" : "What the day contained")
                VStack(spacing: 0) {
                    ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                        if index > 0 { Divider().overlay(Palette.hairline) }
                        JournalQuestionRow(question: question, value: store.answers[question.id]) {
                            store.set($0, for: question.id, on: day)
                        }
                    }
                }
                .padding(.horizontal, Space.l)
                .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
            }
        }
    }
}

/// How complete the day is, and what else was recorded on it.
private struct JournalDaySummary: View {
    let store: JournalStore

    var body: some View {
        let completeness = store.completeness
        VStack(alignment: .leading, spacing: Space.xs) {
            if completeness.total > 0 {
                Text(completeness.done == completeness.total ? "All \(completeness.total) answered"
                    : "\(completeness.done) of \(completeness.total) answered")
                    .contentTransition(.numericText())
            }
            if !store.workouts.isEmpty {
                Text("Recorded that day: " + store.workouts.map {
                    "\($0.displayTitle), \(MetricFormatter.duration(minutes: $0.activeDuration / 60))"
                }.formatted(.list(type: .and)))
            }
        }
        .font(.subheadline)
        .foregroundStyle(Palette.textSecondary)
        .motionAware(value: completeness.done)
    }
}

private struct JournalFillBar: View {
    let store: JournalStore

    var body: some View {
        let remaining = JournalLogic.unansweredYesNo(questions: store.questions, answered: Set(store.answers.keys)).count
        if !store.filled.isEmpty {
            HStack {
                Text(store.filled.count == 1 ? "1 question set to no" : "\(store.filled.count) questions set to no").font(.subheadline).foregroundStyle(Palette.textSecondary)
                Spacer()
                Button("Undo") { store.undoFill() }
                    .font(.subheadline.weight(.semibold)).buttonStyle(TextActionStyle(alignment: .trailing))
                    .accessibilityIdentifier("journal.undoFill")
            }
        } else if remaining > 0 {
            Button(remaining == 1 ? "Answer no to the remaining question" : "Answer no to \(remaining) remaining yes or no questions") {
                store.answerRemainingNo()
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("journal.fillNo")
        }
    }
}

extension View {
    /// Shows why an answer did not save.
    func journalErrorAlert(_ store: JournalStore) -> some View {
        alert("Not saved", isPresented: Binding(get: { store.saveError != nil }, set: { if !$0 { store.saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.saveError ?? "")
        }
    }

    func keyboardDoneButton() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
        }
    }
}
