import PulseCore
import PulseServices
import SwiftUI

/// One set as a single line: what it is, what last time was, and one tap to complete it.
struct SetRow: View {
    let label: String
    let entry: StrengthLog.Entry
    let previous: ExerciseSet?
    /// Position among all sets of the session, for UI tests.
    let number: Int
    let isLive: Bool
    let onSelect: () -> Void
    let onToggle: () -> Void
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: Space.m) {
            Button(action: onSelect) {
                HStack(spacing: Space.m) {
                    Text(label).font(.subheadline.weight(.medium).monospacedDigit()).foregroundStyle(Palette.textSecondary)
                        .frame(minWidth: 26, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(formatter.set(weight: entry.weightKilograms, reps: entry.reps))
                            .font(.body.weight(.medium).monospacedDigit())
                            .foregroundStyle(entry.isCompleted || !isLive ? Palette.textPrimary : Palette.textSecondary)
                        if let note { Text(note).font(.footnote).foregroundStyle(Palette.textSecondary) }
                    }
                    Spacer(minLength: Space.s)
                    if let previous, isLive, !typeSize.isAccessibilitySize {
                        Text(formatter.set(weight: previous.weightKilograms, reps: previous.reps))
                            .font(.footnote.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                    }
                }
                .frame(minHeight: 52).contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.kind == .warmup ? "Warm-up set" : "Set \(label)")
            .accessibilityValue(spokenValue)
            .accessibilityHint("Shows the controls to change it")
            .accessibilityAddTraits(.isButton)
            if isLive {
                Button(action: onToggle) {
                    Image(systemName: entry.isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.title2).foregroundStyle(entry.isCompleted ? Palette.recovery : Palette.textSecondary)
                        .frame(width: 48, height: 52).contentShape(.rect)
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityLabel(entry.isCompleted ? "Mark as not done" : "Complete set")
                .accessibilityIdentifier("set.complete.\(number)")
            }
        }
    }

    private var note: String? { entry.effortText }

    private var spokenValue: String {
        let last = previous.map { ", last time \(formatter.set(weight: $0.weightKilograms, reps: $0.reps))" } ?? ""
        return formatter.set(weight: entry.weightKilograms, reps: entry.reps) + (entry.isCompleted ? ", done" : "") + last
    }
}

/// The set being worked on: large steppers, and a check that takes the values as they stand.
struct SetCard: View {
    let title: String
    let entry: StrengthLog.Entry
    let equipment: Equipment
    let previous: ExerciseSet?
    let number: Int
    let isLive: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let edit: ((inout StrengthLog) -> Void) -> Void
    let onToggle: () -> Void

    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showsWeight = false

    private var unit: WeightUnit { formatter.weight }
    private var step: Double { unit.increment(for: equipment) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            header
            if equipment != .bodyweight || entry.weightKilograms != nil || showsWeight { weight }
            reps
            footer
        }
        .padding(Space.m)
        .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
    }

    private var header: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        return layout {
            Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
            if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s) }
            Text(previous.map { "Last time \(formatter.set(weight: $0.weightKilograms, reps: $0.reps))" } ?? "First time")
                .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, Space.xs)
        .accessibilityElement(children: .combine)
    }

    private var weight: some View {
        stepper(value: entry.weightKilograms.map(unit.shown(kilograms:)), unit: unit == .kilograms ? "kg" : "lb", digits: 2, name: "Weight",
                down: { edit { $0.setWeight(unit.stepped(kilograms: entry.weightKilograms, by: -1, increment: step), for: entry.id) } },
                up: { edit { $0.setWeight(unit.stepped(kilograms: entry.weightKilograms, by: 1, increment: step), for: entry.id) } },
                commit: { value in edit { $0.setWeight(unit.kilograms(shown: value), for: entry.id) } })
    }

    private var reps: some View {
        stepper(value: entry.reps.map(Double.init), unit: "reps", digits: 0, name: "Repetitions",
                down: { edit { $0.setReps((entry.reps ?? 0) - 1, for: entry.id) } },
                up: { edit { $0.setReps((entry.reps ?? 0) + 1, for: entry.id) } },
                commit: { value in edit { $0.setReps(Int(value), for: entry.id) } })
    }

    private func stepper(value: Double?, unit: String, digits: Int, name: String, down: @escaping () -> Void, up: @escaping () -> Void,
                         commit: @escaping (Double) -> Void) -> some View {
        HStack(spacing: Space.s) {
            StepButton(symbol: "minus", label: "Decrease \(name.lowercased())", action: down)
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                NumberField(title: name, value: value, maximumFractionDigits: digits, font: .metric(.title), alignment: .trailing, onCommit: commit)
                    .fixedSize(horizontal: false, vertical: true)
                Text(unit).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary).frame(minWidth: 74, alignment: .leading)
            }
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity)
            StepButton(symbol: "plus", label: "Increase \(name.lowercased())", action: up)
        }
        .sensoryFeedback(.selection, trigger: value)
    }

    private var toggleTitle: String { entry.isCompleted ? "Not done yet" : "Complete set" }

    @ViewBuilder private var footer: some View {
        if isLive {
            HStack(spacing: Space.s) {
                options
                Button(action: onToggle) {
                    Group {
                        if typeSize.isAccessibilitySize { Text(toggleTitle) } else {
                            Label(toggleTitle, systemImage: entry.isCompleted ? "arrow.uturn.backward" : "checkmark")
                        }
                    }
                    .font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 60)
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("set.complete.\(number)")
            }
        } else {
            options
        }
    }

    private var options: some View {
        Menu {
            Picker("Kind", selection: Binding { entry.kind } set: { kind in edit { $0.setKind(kind, for: entry.id) } }) {
                Text("Working set").tag(SetKind.working)
                Text("Warm-up set").tag(SetKind.warmup)
            }
            Menu("Effort (RPE)") {
                Picker("RPE", selection: Binding { entry.rpe } set: { rpe in edit { $0.setRPE(rpe, for: entry.id) } }) {
                    Text("Not rated").tag(Double?.none)
                    ForEach([6, 6.5, 7, 7.5, 8, 8.5, 9, 9.5, 10], id: \.self) { Text($0.formatted()).tag(Double?.some($0)) }
                }
            }
            Menu("Reps in reserve") {
                Picker("Reps in reserve", selection: Binding { entry.repsInReserve } set: { left in edit { $0.setRepsInReserve(left, for: entry.id) } }) {
                    Text("Not rated").tag(Int?.none)
                    ForEach(0...5, id: \.self) { Text("\($0)").tag(Int?.some($0)) }
                }
            }
            if equipment == .bodyweight, entry.weightKilograms == nil { Button("Add weight") { showsWeight = true } }
            Section {
                if canMoveUp { Button("Move up", systemImage: "arrow.up") { edit { $0.moveSet(entry.id, by: -1) } } }
                if canMoveDown { Button("Move down", systemImage: "arrow.down") { edit { $0.moveSet(entry.id, by: 1) } } }
                Button("Remove set", systemImage: "trash", role: .destructive) { edit { $0.removeSet(entry.id) } }
            }
        } label: {
            VStack(spacing: 1) {
                if isLive, let effort { Text(effort.0).font(.subheadline.weight(.semibold)); Text(effort.1).font(.caption2) } else if isLive { Image(systemName: "ellipsis").font(.title3.weight(.semibold)) } else {
                    Label(effort.map { "\($0.1) \($0.0)" } ?? "Effort and options", systemImage: "ellipsis").font(.subheadline.weight(.medium))
                }
            }
            .foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: isLive ? nil : .infinity, minHeight: isLive ? 60 : 48)
            .frame(width: isLive ? 60 : nil)
            .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
        }
        .accessibilityLabel("Effort and options for this set")
    }

    private var effort: (String, String)? {
        if let rpe = entry.rpe { return (rpe.formatted(.number.precision(.fractionLength(0...1))), "RPE") }
        return entry.repsInReserve.map { ("\($0)", "RIR") }
    }
}
