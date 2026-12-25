import OSLog
import PulseCore
import SwiftUI

/// Turn questions on and off, reorder them and keep custom ones.
struct ManageQuestionsView: View {
    @Environment(HistoryStore.self) private var history
    @Environment(\.dismiss) private var dismiss
    @State private var questions: [JournalQuestion] = []
    @State private var editing: QuestionDraft?
    @State private var errorMessage: String?
    /// Off by default: a list in edit mode swallows taps on its rows.
    @State private var editMode = EditMode.inactive

    private static let log = Logger(subsystem: "Pulse", category: "journal")

    var body: some View {
        NavigationStack {
            List {
                section("Morning", .morning)
                section("Evening", .evening)
                Section {
                    Button("Add a question", systemImage: "plus") { editing = QuestionDraft() }
                        .accessibilityIdentifier("journal.addQuestion")
                } footer: {
                    Text("Built-in questions can be turned off. Tap one of your own to edit or delete it.")
                }
                .listRowBackground(Palette.surface)
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .environment(\.editMode, $editMode)
            .navigationTitle("Questions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(editMode.isEditing ? "Finish reordering" : "Reorder") {
                        withAnimation(.settle) { editMode = editMode.isEditing ? .inactive : .active }
                    }
                    .accessibilityIdentifier("journal.reorder")
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $editing) { draft in
                QuestionEditor(draft: draft, onSave: save, onDelete: draft.existing.map { question in { delete(question) } })
            }
            .alert("Not saved", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .task(id: history.revision) { await load() }
    }

    private func section(_ title: String, _ moment: JournalMoment) -> some View {
        let items = JournalLogic.ordered(questions.filter { $0.moment == moment })
        return Section(title) {
            ForEach(items) { row($0) }
                .onMove { move(items, from: $0, to: $1) }
        }
        .listRowBackground(Palette.surface)
    }

    private func row(_ question: JournalQuestion) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: question.symbolName).foregroundStyle(Palette.textSecondary).frame(width: 24).accessibilityHidden(true)
            if question.isCustom {
                Button { editing = QuestionDraft(question) } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(question.shortName).foregroundStyle(Palette.textPrimary)
                        Text("Edit").font(.footnote).foregroundStyle(Palette.recovery)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            } else {
                Text(question.shortName).foregroundStyle(Palette.textPrimary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle("Ask about \(question.shortName)", isOn: Binding(get: { question.isEnabled }, set: { isOn in
                var changed = question
                changed.isEnabled = isOn
                save(changed)
            }))
            .labelsHidden()
        }
    }

    private func load() async {
        do { questions = try await history.database.questions() } catch { report(error, "Questions could not be loaded.") }
    }

    private func save(_ question: JournalQuestion) {
        var question = question
        if !questions.contains(where: { $0.id == question.id }) {
            question.sortOrder = (questions.map(\.sortOrder).max() ?? 0) + 1
        }
        if let index = questions.firstIndex(where: { $0.id == question.id }) { questions[index] = question } else { questions.append(question) }
        Task {
            do { try await history.database.save(question: question) } catch {
                report(error, "That change could not be saved. Try again.")
                await load()
            }
        }
    }

    /// Keeps the section's set of sort positions and hands them out in the new order.
    private func move(_ items: [JournalQuestion], from source: IndexSet, to destination: Int) {
        var reordered = items
        reordered.move(fromOffsets: source, toOffset: destination)
        let positions = items.map(\.sortOrder).sorted()
        for (question, position) in zip(reordered, positions) where question.sortOrder != position {
            var changed = question
            changed.sortOrder = position
            save(changed)
        }
    }

    private func delete(_ question: JournalQuestion) {
        guard question.isCustom else { return }
        Task {
            do {
                try await history.database.deleteQuestion(id: question.id)
                await load()
            } catch { report(error, "The question could not be deleted. Try again.") }
        }
    }

    private func report(_ error: any Error, _ message: String) {
        Self.log.error("Question change failed: \(error.localizedDescription, privacy: .public)")
        errorMessage = message
    }
}
