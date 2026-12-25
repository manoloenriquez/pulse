import PulseCore
import PulseServices
import SwiftUI

/// The one number a screen is about, large enough to read at arm's length.
/// The text styles stop at 34 points, so this scales its own size with Dynamic Type.
struct HeroNumber: View {
    let value: String
    var unit: String?
    @ScaledMetric(relativeTo: .largeTitle) private var size = 76.0
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(value).font(.system(size: min(size, 104), weight: .semibold).width(.expanded).monospacedDigit())
                .foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
            if let unit, !unit.isEmpty { Text(unit).font(.title2.weight(.medium)).foregroundStyle(Palette.textSecondary) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.4)
        .accessibilityElement(children: .combine)
    }
}

/// A label above its value. The building block of every summary in Train.
struct LabeledMetric: View {
    let title: String
    let value: String
    var unit: String?
    var style: Font.TextStyle = .title2

    init(_ title: String, _ output: MetricFormatter.Output, style: Font.TextStyle = .title2) {
        self.init(title, value: output.value, unit: output.unit, style: style)
    }

    init(_ title: String, value: String, unit: String? = nil, style: Font.TextStyle = .title2) {
        self.title = title
        self.value = value
        self.unit = unit
        self.style = style
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
            MetricText(value: value, unit: unit, style: style)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Two columns, or one at accessibility sizes.
struct MetricGrid<Content: View>: View {
    var spacing: CGFloat = Space.l
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: Space.l, alignment: .topLeading), count: typeSize.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) { content }
    }
}

/// Active time of a session. Only this text updates every second.
struct WorkoutClock<Content: View>: View {
    let session: WorkoutSession
    @ViewBuilder let content: (String) -> Content

    var body: some View {
        if session.isRunning {
            TimelineView(.periodic(from: session.timerStart, by: 1)) { context in
                content(MetricFormatter.clock(session.activeTime(at: context.date)))
            }
        } else {
            content(MetricFormatter.clock(session.activeTime(at: session.lastActivity)))
        }
    }
}

/// One finished workout in a list.
struct WorkoutRow: View {
    let workout: Workout
    /// Working volume, for strength sessions.
    var volume: Double?
    var showsWeekday = true
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: Space.m) {
            Image(systemName: workout.activity.symbolName)
                .font(.body.weight(.medium)).foregroundStyle(Palette.strain)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .frame(width: 40, height: 40)
                .background(Palette.elevated, in: .rect(cornerRadius: Radius.small, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.displayTitle).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                Text(detail).font(.subheadline).foregroundStyle(Palette.textSecondary)
                if typeSize.isAccessibilitySize { Text(date).font(.subheadline).foregroundStyle(Palette.textSecondary) }
            }
            Spacer(minLength: Space.s)
            if !typeSize.isAccessibilitySize { Text(date).font(.subheadline).foregroundStyle(Palette.textSecondary) }
        }
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(workout.displayTitle)
        .accessibilityValue("\(date), \(detail)")
    }

    private var date: String {
        var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        if showsWeekday { style = style.weekday(.abbreviated) }
        style.timeZone = workout.timeZone
        return workout.start.formatted(style)
    }

    private var detail: String {
        var parts = [MetricFormatter.duration(minutes: workout.activeDuration / 60)]
        if let runs = workout[.runs] { parts.append(runs == 1 ? "1 run" : "\(Int(runs)) runs") }
        if let distance = workout.distanceMeters, distance > 0 { parts.append(formatter.distance(distance).joined) }
        if let volume, volume > 0 { parts.append(formatter.format(volume, for: .strengthVolume).joined) }
        if parts.count == 1, let rate = workout.averageHeartRate { parts.append("\(Int(rate.rounded())) bpm") }
        return parts.joined(separator: " · ")
    }
}

struct RowDivider: View {
    var body: some View { Rectangle().fill(Palette.hairline).frame(height: 1).accessibilityHidden(true) }
}

extension View {
    /// Actions pinned to the bottom of a screen or sheet, set apart by a line instead of a material.
    func bottomBar() -> some View {
        padding(.horizontal, Space.l).padding(.vertical, Space.m)
            .background { Palette.background.overlay(alignment: .top) { RowDivider() }.ignoresSafeArea() }
    }
}

/// A plain row that opens something.
struct LinkRow: View {
    let title: String
    var detail: String?
    var body: some View {
        HStack(spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Palette.textSecondary) }
            }
            Spacer(minLength: Space.s)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
        }
        .padding(.vertical, Space.m)
        .contentShape(.rect)
    }
}

/// A quiet press state for whole rows.
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// Square button for sweaty hands. Holding it repeats.
struct StepButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                .frame(width: 56, height: 56)
                .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(label)
    }
}

/// A number that can be typed. Focusing empties the field and shows the old value as a hint, so no deleting is needed.
struct NumberField: View {
    let title: String
    let value: Double?
    var maximumFractionDigits = 2
    var font: Font = .metric(.title2)
    var alignment: TextAlignment = .center
    let onCommit: (Double) -> Void

    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var shown: String { value.map(format) ?? "" }

    var body: some View {
        TextField(title, text: $text, prompt: Text(shown.isEmpty ? "–" : shown).foregroundStyle(Palette.textSecondary))
            .keyboardType(maximumFractionDigits > 0 ? .decimalPad : .numberPad)
            .multilineTextAlignment(alignment)
            .font(font).foregroundStyle(Palette.textPrimary)
            .focused($isFocused)
            .onAppear { text = shown }
            .onChange(of: value) { if !isFocused { text = shown } }
            .onChange(of: isFocused) { _, focused in
                if focused { text = "" } else { commit() }
            }
            .onDisappear { if isFocused { commit() } }
            .accessibilityLabel(title)
            .accessibilityValue(shown)
    }

    private func commit() {
        if let number = Self.number(from: text), number >= 0, number < 100_000 { onCommit(number) }
        text = shown
    }

    private func format(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...maximumFractionDigits)).grouping(.never)) }

    /// Accepts the keyboard's decimal separator as well as a point.
    static func number(from text: String, locale: Locale = .current) -> Double? {
        let separator = locale.decimalSeparator ?? "."
        let clean = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: separator, with: ".").replacingOccurrences(of: ",", with: ".")
        return Double(clean)
    }
}

/// The keyboard has no return key for numbers.
struct KeyboardDoneToolbar: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .keyboard) {
            Spacer()
            Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
                .fontWeight(.semibold)
        }
    }
}

// MARK: - Formatting

nonisolated extension Workout {
    var timeZone: TimeZone { TimeZone(identifier: timeZoneIdentifier) ?? .current }
}

extension MetricFormatter {
    /// A load without padding zeros: "82.5 kg", "60 kg".
    func lifted(_ kilograms: Double) -> Output {
        let shown = (weight.shown(kilograms: kilograms) * 4).rounded() / 4
        return .init(value: shown.formatted(.number.precision(.fractionLength(0...2))), unit: weight == .kilograms ? "kg" : "lb")
    }

    /// "82.5 kg × 6", "12 reps" without a load.
    func set(weight kilograms: Double?, reps: Int?) -> String {
        guard let kilograms, kilograms > 0 else { return reps.map { "\($0) reps" } ?? "No values" }
        return lifted(kilograms).joined + (reps.map { " × \($0)" } ?? "")
    }
}

/// Session effort on the 1–10 scale, in words.
enum Effort {
    static func title(_ value: Double) -> String {
        switch value {
        case ..<2: "Very light"
        case ..<4: "Light"
        case ..<6: "Moderate"
        case ..<8: "Hard"
        case ..<10: "Very hard"
        default: "All out"
        }
    }
}

/// Ten large steps from very light to all out.
struct EffortPicker: View {
    @Binding var value: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text("How hard was it?").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Spacer()
                Text(value.map { "\(Int($0)) · \(Effort.title($0))" } ?? "Not rated").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            HStack(spacing: Space.xs) {
                ForEach(1...10, id: \.self) { step in
                    let isOn = Double(step) <= (value ?? 0)
                    Button { value = value == Double(step) ? nil : Double(step) } label: {
                        RoundedRectangle(cornerRadius: Radius.small, style: .continuous)
                            .fill(isOn ? Palette.strain : Palette.elevated)
                            .overlay { Text("\(step)").font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(isOn ? Palette.background : Palette.textSecondary) }
                            .frame(height: 48).contentShape(.rect)
                    }
                    .buttonStyle(RowButtonStyle())
                }
            }
            .sensoryFeedback(.selection, trigger: value)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Effort")
        .accessibilityValue(value.map { "\(Int($0)) of 10, \(Effort.title($0))" } ?? "Not rated")
        .accessibilityAdjustableAction { direction in
            let now = value ?? 0
            switch direction {
            case .increment: value = min(10, now + 1)
            case .decrement: value = now <= 1 ? nil : now - 1
            @unknown default: break
            }
        }
    }
}

/// Offered once after an update that reads more kinds of data. Apple Health does the asking.
struct MoreHealthData: View {
    @Environment(HealthController.self) private var health

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("More from Apple Health").font(.headline).foregroundStyle(Palette.textPrimary)
            Text("Pulse can now read running, cycling, swimming and skiing details of your workouts. Choose which ones to allow.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button("Choose") { Task { await health.askForMore() } }
                .font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(alignment: .leading)).accessibilityIdentifier("train.moreHealth")
        }
        .card()
    }
}

/// A workout that was started on the watch and is not recorded on the iPhone.
struct WatchRecording: View {
    @Environment(WatchLink.self) private var watch
    @Environment(LiveMonitor.self) private var live
    @Environment(HealthController.self) private var health
    @Environment(\.services) private var services

    var body: some View {
        // The demo has nothing to do with the watch on the wrist.
        if let recording = watch.recording, watch.joinedID == nil, services?.isDemo == false {
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(recording.activity.title).font(.headline).foregroundStyle(Palette.textPrimary)
                        Group {
                            if recording.pausedAt != nil { Text("Paused on your Apple Watch") } else {
                                Text("\(Text(timerInterval: recording.timerStart...Date.distantFuture, countsDown: false).monospacedDigit()) on your Apple Watch")
                            }
                        }
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: Space.s)
                    if let rate = live.heartRate { MetricText(value: rate.rounded().formatted(), unit: "bpm", style: .title2) }
                }
                Text(health.status == .off ? "Connect Apple Health in Settings, so that the finished workout can reach Pulse." : "It appears here once your watch has saved it to Apple Health.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .card().accessibilityElement(children: .combine).accessibilityIdentifier("train.watch")
        }
    }
}
