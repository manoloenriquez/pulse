import PulseCore
import SwiftUI

/// A tappable choice. Selection is carried by fill and weight, not by colour alone.
struct JournalChoiceStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Palette.onAction : Palette.textPrimary)
            .frame(minWidth: 44, minHeight: 44)
            .background(isSelected ? Palette.action : Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct YesNoControl: View {
    let value: Bool?
    let onChange: (Bool?) -> Void

    var body: some View {
        HStack(spacing: Space.s) {
            choice("No", false)
            choice("Yes", true)
        }
    }

    private func choice(_ title: String, _ option: Bool) -> some View {
        Button { onChange(value == option ? nil : option) } label: {
            Text(title).padding(.horizontal, Space.l)
        }
        .buttonStyle(JournalChoiceStyle(isSelected: value == option))
        .accessibilityAddTraits(value == option ? .isSelected : [])
    }
}

struct RatingControl: View {
    let value: Int?
    let words: [String]
    let onChange: (Int?) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: Space.s) {
                ForEach(1...5, id: \.self) { option in
                    button(option) {
                        Text("\(option). \(words[option - 1])").frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Space.l)
                    }
                }
            }
        } else {
            VStack(spacing: Space.xs) {
                HStack(spacing: Space.s) {
                    ForEach(1...5, id: \.self) { option in
                        button(option) { Text("\(option)").monospacedDigit().frame(maxWidth: .infinity) }
                    }
                }
                HStack {
                    Text(words[0]).selectedWord(value == 1)
                    Spacer()
                    if let value, (2...4).contains(value) {
                        Text(words[value - 1]).selectedWord(true)
                        Spacer()
                    }
                    Text(words[4]).selectedWord(value == 5)
                }
                .font(.caption)
                .foregroundStyle(Palette.textSecondary)
                .accessibilityHidden(true)
            }
        }
    }

    private func button(_ option: Int, @ViewBuilder label: () -> some View) -> some View {
        Button { onChange(value == option ? nil : option) } label: { label() }
            .buttonStyle(JournalChoiceStyle(isSelected: value == option))
            .accessibilityLabel("\(words[option - 1]), \(option) of 5")
            .accessibilityAddTraits(value == option ? .isSelected : [])
    }
}

private extension Text {
    func selectedWord(_ isSelected: Bool) -> Text {
        isSelected ? foregroundStyle(Palette.textPrimary).fontWeight(.medium) : self
    }
}

/// Stepper for quick counts, with a field for anything else.
struct NumberControl: View {
    let value: Double?
    let unit: String?
    let name: String
    let onChange: (Double?) -> Void

    @State private var draft = ""
    @FocusState private var isEditing: Bool
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var fieldWidth: CGFloat = 56

    private var step: Double { JournalLogic.step(forUnit: unit) }

    var body: some View {
        HStack(spacing: Space.xs) {
            stepButton("minus", "Decrease \(name)", -step)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                TextField("–", text: $draft)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.center)
                    .font(.metric(.body))
                    .frame(width: fieldWidth)
                    .focused($isEditing)
                    .accessibilityLabel(name)
                    .accessibilityValue(value.map { "\(display($0)) \(unit ?? "")" } ?? "Not answered")
                if let unit, !unit.isEmpty {
                    Text(unit).font(.footnote).foregroundStyle(Palette.textSecondary).lineLimit(1).fixedSize()
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, Space.s)
            .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
            stepButton("plus", "Increase \(name)", step)
        }
        .onAppear { draft = value.map(display) ?? "" }
        .onChange(of: value) { if !isEditing { draft = value.map(display) ?? "" } }
        .onChange(of: isEditing) { _, editing in if !editing { commit() } }
        // Leaving the app must not lose what was typed.
        .onChange(of: scenePhase) { _, phase in if phase != .active, isEditing { commit() } }
        .onDisappear { if isEditing { commit() } }
    }

    private func stepButton(_ symbol: String, _ label: String, _ delta: Double) -> some View {
        Button {
            isEditing = false
            let next = JournalLogic.stepped(value, by: delta)
            draft = display(next)
            onChange(next)
        } label: {
            Image(systemName: symbol).frame(width: 44, height: 44)
        }
        .buttonStyle(JournalChoiceStyle(isSelected: false))
        .accessibilityLabel(label)
    }

    private func display(_ number: Double) -> String {
        number.formatted(.number.precision(.fractionLength(0...2)).grouping(.never))
    }

    private func commit() {
        if draft.trimmingCharacters(in: .whitespaces).isEmpty {
            if value != nil { onChange(nil) }
        } else if let parsed = JournalLogic.number(from: draft) {
            onChange(parsed)
        } else {
            draft = value.map(display) ?? ""
        }
    }
}

/// A clock time. The picker only suggests; nothing is stored until the user saves.
struct TimeControl: View {
    let minutes: Int?
    let name: String
    let onChange: (Int?) -> Void
    @State private var showsPicker = false
    @State private var draft = Date()

    var body: some View {
        Button {
            draft = JournalLogic.clockDate(minutes: minutes ?? 14 * 60)
            showsPicker = true
        } label: {
            Text(minutes.map { JournalLogic.clockDate(minutes: $0).formatted(date: .omitted, time: .shortened) } ?? "Add time")
                .monospacedDigit().padding(.horizontal, Space.l)
        }
        .buttonStyle(JournalChoiceStyle(isSelected: minutes != nil))
        .accessibilityLabel(name)
        .accessibilityValue(minutes == nil ? "Not answered" : JournalLogic.clockDate(minutes: minutes ?? 0).formatted(date: .omitted, time: .shortened))
        .popover(isPresented: $showsPicker) {
            VStack(spacing: Space.s) {
                DatePicker(name, selection: $draft, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel).labelsHidden()
                PrimaryActionButton("Save time") {
                    onChange(JournalLogic.clockMinutes(draft))
                    showsPicker = false
                }
            }
            .padding(Space.l)
            .frame(width: 280)
            .presentationCompactAdaptation(.popover)
        }
    }
}

struct TextAnswerControl: View {
    let value: String?
    let name: String
    let onChange: (String?) -> Void
    @State private var draft = ""
    @FocusState private var isEditing: Bool
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TextField("Write a note", text: $draft, axis: .vertical)
            .lineLimit(2...6)
            .focused($isEditing)
            .padding(Space.m)
            .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .accessibilityLabel(name)
            .onAppear { draft = value ?? "" }
            .onChange(of: value) { if !isEditing { draft = value ?? "" } }
            .onChange(of: isEditing) { _, editing in if !editing { commit() } }
            .onChange(of: scenePhase) { _, phase in if phase != .active, isEditing { commit() } }
            .onDisappear { if isEditing { commit() } }
    }

    private func commit() {
        let text = JournalLogic.text(from: draft)
        if text != value { onChange(text) }
    }
}

/// One question with the control for its answer type.
struct JournalQuestionRow: View {
    let question: JournalQuestion
    let value: JournalValue?
    let onChange: (JournalValue?) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            switch question.answerType {
            case .rating, .text:
                VStack(alignment: .leading, spacing: Space.m) {
                    HStack { prompt; Spacer(minLength: Space.s); clearButton }
                    control
                }
            case .yesNo, .number, .time:
                if typeSize.isAccessibilitySize {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: Space.s) {
                            prompt.frame(minWidth: 112, alignment: .leading)
                            Spacer(minLength: 0)
                            control.fixedSize()
                            clearButton
                        }
                        stacked
                    }
                }
            }
        }
        .padding(.vertical, Space.m)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("journal.question.\(question.id)")
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            prompt
            HStack(spacing: Space.s) { control; Spacer(minLength: 0); clearButton }
        }
    }

    private var prompt: some View {
        Text(question.prompt)
            .font(.body)
            .foregroundStyle(Palette.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Keeps its place while hidden so that answering never shifts the layout.
    private var clearButton: some View {
        Button { onChange(nil) } label: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textSecondary).frame(width: 32, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(value == nil ? 0 : 1)
        .disabled(value == nil)
        .accessibilityLabel("Clear answer for \(question.shortName)")
        .accessibilityHidden(value == nil)
    }

    @ViewBuilder private var control: some View {
        switch question.answerType {
        case .yesNo:
            YesNoControl(value: bool) { onChange($0.map(JournalValue.yesNo)) }
        case .rating:
            RatingControl(value: rating, words: JournalLogic.ratingWords(for: question.id)) { onChange($0.map(JournalValue.rating)) }
        case .number:
            NumberControl(value: number, unit: question.unit, name: question.shortName) { onChange($0.map(JournalValue.number)) }
        case .time:
            TimeControl(minutes: minutes, name: question.shortName) { onChange($0.map(JournalValue.time(minutes:))) }
        case .text:
            TextAnswerControl(value: string, name: question.shortName) { onChange($0.map(JournalValue.text)) }
        }
    }

    private var bool: Bool? { if case .yesNo(let v) = value { v } else { nil } }
    private var rating: Int? { if case .rating(let v) = value { v } else { nil } }
    private var number: Double? { if case .number(let v) = value { v } else { nil } }
    private var minutes: Int? { if case .time(let v) = value { v } else { nil } }
    private var string: String? { if case .text(let v) = value { v } else { nil } }
}
