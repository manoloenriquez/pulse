import OSLog
import PulseCore
import SwiftUI

/// A month at a glance. Filled days have answers; any past day can be opened.
struct JournalMonthOverview: View {
    let selected: LocalDay
    let onSelect: (LocalDay) -> Void

    @Environment(HistoryStore.self) private var history
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var month: LocalDay?
    @State private var answered: [LocalDay: Int] = [:]
    @State private var total = 0
    @State private var failed = false

    private var start: LocalDay { month ?? selected.startOfMonth }
    private var end: LocalDay { (start + 32).startOfMonth - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            header
            VStack(spacing: Space.s) {
                grid
                Text(failed ? "Answered days could not be loaded." : "A filled day has answers. A ring means all questions were answered.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .card(padding: Space.m)
        }
        .task(id: JournalQuery(day: start, revision: history.revision)) { await load() }
        .onChange(of: selected) { month = nil }
    }

    private var header: some View {
        HStack {
            Text(start.start(in: .current), format: .dateTime.month(.wide).year())
                .font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            step("chevron.left", "Previous month", enabled: true) { month = (start - 1).startOfMonth }
            step("chevron.right", "Next month", enabled: end < history.today) { month = end + 1 }
        }
    }

    private func step(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .foregroundStyle(enabled ? Palette.textPrimary : Palette.textSecondary.opacity(0.4))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var grid: some View {
        let leading = start.isoWeekday - 1
        let count = end - start + 1
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
            ForEach(Array(["M", "T", "W", "T", "F", "S", "S"].enumerated()), id: \.offset) { _, letter in
                Text(letter).font(.caption).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
            ForEach(0..<(leading + count), id: \.self) { index in
                if index < leading { Color.clear.frame(height: 1) } else { cell(start + (index - leading)) }
            }
        }
        // Day numbers stay inside their circles; VoiceOver reads the full date.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func cell(_ day: LocalDay) -> some View {
        let done = answered[day] ?? 0
        let complete = total > 0 && done >= total
        let future = day > history.today
        return Button { onSelect(day) } label: {
            Text("\(day.day)")
                .font(.footnote.weight(day == selected ? .bold : .regular).monospacedDigit())
                .foregroundStyle(future ? Palette.textSecondary.opacity(0.4) : Palette.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background {
                    ZStack {
                        if done > 0 { Circle().fill(Palette.sleep.opacity(0.28)) }
                        if complete { Circle().strokeBorder(Palette.sleep, lineWidth: 2) }
                        if day == selected { Circle().strokeBorder(Palette.textPrimary, lineWidth: 2) }
                    }
                    .frame(width: 36, height: 36)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(future)
        .accessibilityLabel(day.start(in: .current).formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .accessibilityValue(done == 0 ? "No answers" : complete ? "All answered" : "\(done) answered")
        .accessibilityAddTraits(day == selected ? .isSelected : [])
    }

    private func load() async {
        do {
            let questions = try await history.database.questions()
            let answers = try await history.database.answers(in: DayRange(start, end))
            let counted = Set(questions.filter { $0.isEnabled && $0.answerType != .text }.map(\.id))
            total = counted.count
            answered = answers.reduce(into: [:]) { result, answer in
                if counted.contains(answer.questionID) { result[answer.day, default: 0] += 1 }
            }
            failed = false
        } catch {
            Logger(subsystem: "Pulse", category: "journal").error("Month load failed: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
    }
}
