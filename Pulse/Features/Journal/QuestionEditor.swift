import PulseCore
import SwiftUI

struct QuestionDraft: Identifiable {
    let id: String
    var existing: JournalQuestion?
    var prompt = ""
    var shortName = ""
    var answerType = JournalAnswerType.yesNo
    var moment = JournalMoment.evening
    var unit = ""
    var symbol = QuestionDraft.symbols[0]

    static let symbols = ["checkmark.circle", "wineglass", "cup.and.saucer", "fork.knife", "drop", "iphone", "leaf", "sun.max",
                          "face.smiling", "bed.double", "pills", "book", "heart", "figure.walk", "dumbbell", "moon",
                          "thermometer.medium", "person.2", "briefcase", "flame", "pawprint", "music.note", "airplane", "note.text"]

    init() { id = "custom.\(UUID().uuidString)" }

    init(_ question: JournalQuestion) {
        id = question.id
        existing = question
        prompt = question.prompt
        shortName = question.shortName
        answerType = question.answerType
        moment = question.moment
        unit = question.unit ?? ""
        symbol = question.symbolName
    }

    /// `nil` until there is something to ask.
    var question: JournalQuestion? {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return nil }
        let name = shortName.trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        return JournalQuestion(id: id, prompt: prompt, shortName: name.isEmpty ? String(prompt.prefix(30)) : name,
                               answerType: answerType, moment: moment,
                               unit: answerType == .number && !unit.isEmpty ? unit : nil, symbolName: symbol,
                               isEnabled: existing?.isEnabled ?? true, sortOrder: existing?.sortOrder ?? 0, isCustom: true)
    }
}

extension JournalAnswerType {
    var title: String {
        switch self {
        case .yesNo: "Yes or no"
        case .number: "Number"
        case .rating: "Rating from 1 to 5"
        case .time: "Time of day"
        case .text: "Free text"
        }
    }
}

struct QuestionEditor: View {
    @State var draft: QuestionDraft
    let onSave: (JournalQuestion) -> Void
    var onDelete: (() -> Void)?
    @Environment(HistoryStore.self) private var history
    @Environment(\.dismiss) private var dismiss
    /// How many answers deleting would take with it; set while asking for confirmation.
    @State private var answerCount: Int?
    @State private var countFailed = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Question") {
                    TextField("Did you stretch?", text: $draft.prompt, axis: .vertical)
                        .accessibilityLabel("Question")
                    TextField("Short name, for example Stretching", text: $draft.shortName)
                        .accessibilityLabel("Short name")
                }
                .listRowBackground(Palette.surface)
                answerSection
                Section("Symbol") { symbolGrid }
                    .listRowBackground(Palette.surface)
                if let onDelete { deleteSection(onDelete) }
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .navigationTitle(draft.existing == nil ? "New question" : "Edit question")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let question = draft.question { onSave(question) }
                        dismiss()
                    }
                    .disabled(draft.question == nil)
                }
            }
        }
    }

    private func deleteSection(_ delete: @escaping () -> Void) -> some View {
        Section {
            Button("Delete question", role: .destructive) { countAnswers() }
                .confirmationDialog("Delete this question?", isPresented: isConfirming, titleVisibility: .visible) {
                    Button("Delete question and answers", role: .destructive) {
                        delete()
                        dismiss()
                    }
                    Button("Keep", role: .cancel) {}
                } message: {
                    Text(consequence)
                }
        } footer: {
            if countFailed { Text("The question could not be checked. Try again.").foregroundStyle(Palette.caution) }
        }
        .listRowBackground(Palette.surface)
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { answerCount != nil }, set: { if !$0 { answerCount = nil } })
    }

    private var consequence: String {
        let count = answerCount ?? 0
        guard count > 0 else { return "It has no answers yet." }
        return "This also deletes \(count) saved \(count == 1 ? "answer" : "answers"). It cannot be undone."
    }

    private func countAnswers() {
        Task {
            do {
                let range = DayRange(LocalDay(ordinal: 0), history.today + 1)
                answerCount = try await history.database.answers(in: range).filter { $0.questionID == draft.id }.count
                countFailed = false
            } catch {
                countFailed = true
            }
        }
    }

    private var answerSection: some View {
        Section {
            Picker("Answer", selection: $draft.answerType) {
                ForEach(JournalAnswerType.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            // Saved answers would no longer fit a different type.
            .disabled(draft.existing != nil)
            if draft.answerType == .number {
                TextField("Unit, for example min or cups", text: $draft.unit).accessibilityLabel("Unit")
            }
            Picker("Asked in the", selection: $draft.moment) {
                Text("Morning").tag(JournalMoment.morning)
                Text("Evening").tag(JournalMoment.evening)
            }
        } header: {
            Text("Answer")
        } footer: {
            Text(draft.moment == .morning ? "Morning answers are compared with the same day."
                : "Evening answers are compared with the night and day that follow.")
        }
        .listRowBackground(Palette.surface)
    }

    private var symbolGrid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: Space.s)], spacing: Space.s) {
            ForEach(QuestionDraft.symbols, id: \.self) { symbol in
                Button { draft.symbol = symbol } label: {
                    Image(systemName: symbol).frame(width: 48, height: 48)
                }
                .buttonStyle(JournalChoiceStyle(isSelected: draft.symbol == symbol))
                .accessibilityLabel(symbol.replacingOccurrences(of: ".", with: " "))
                .accessibilityAddTraits(draft.symbol == symbol ? .isSelected : [])
            }
        }
        .padding(.vertical, Space.xs)
    }
}
