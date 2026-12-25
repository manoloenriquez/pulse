import PulseCore
import SwiftUI

struct PrimaryActionButton: View {
    let title: String
    var symbol: String?
    var isBusy = false
    let action: () -> Void

    init(_ title: String, symbol: String? = nil, isBusy: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.isBusy = isBusy
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                if isBusy { ProgressView().tint(Palette.onAction) } else if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, Space.l)
        }
        .buttonStyle(PrimaryButtonStyle())
        .disabled(isBusy)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.onAction)
            .background(Palette.action, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 52).padding(.horizontal, Space.l)
            .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// A button that is only text. The frame belongs inside the label: around a button it takes up space without
/// making anything more tappable.
struct TextActionStyle: ButtonStyle {
    var color = Palette.recovery
    var alignment = Alignment.center
    var maxWidth: CGFloat?
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? color : Palette.textSecondary)
            .frame(minWidth: 44, maxWidth: maxWidth, minHeight: 44, alignment: alignment)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Shared layout for the four non-content states.
private struct StateLayout<Actions: View>: View {
    let symbol: String
    var tint: Color = Palette.textSecondary
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: Space.m) {
            Image(systemName: symbol).font(.title).foregroundStyle(tint).accessibilityHidden(true)
            Text(title).font(.headline).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            actions.padding(.top, Space.xs)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 340)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.xl)
    }
}

struct EmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var actionTitle: String?
    var action: () -> Void = {}

    var body: some View {
        StateLayout(symbol: symbol, title: title, message: message) {
            if let actionTitle { PrimaryActionButton(actionTitle, action: action) }
        }
    }
}

struct PermissionState: View {
    let symbol: String
    let title: String
    let message: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        StateLayout(symbol: symbol, tint: Palette.textPrimary, title: title, message: message) {
            PrimaryActionButton(actionTitle, action: action)
        }
    }
}

struct ErrorState: View {
    let title: String
    let message: String
    var retry: (() -> Void)?

    var body: some View {
        StateLayout(symbol: "exclamationmark.triangle", tint: Palette.caution, title: title, message: message) {
            if let retry { Button("Try again", action: retry).buttonStyle(SecondaryButtonStyle()) }
        }
    }
}

struct LoadingState: View {
    var title = "Loading"
    var progress: Double?

    var body: some View {
        VStack(spacing: Space.m) {
            if let progress { ProgressView(value: progress).tint(Palette.recovery).frame(maxWidth: 220) } else { ProgressView() }
            Text(title).font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, Space.xxl)
        .accessibilityElement(children: .combine)
    }
}

/// Moves day by day; the centre opens a calendar. The future is not reachable.
struct DateNavigator: View {
    @Binding var day: LocalDay
    let today: LocalDay
    var earliest: LocalDay?
    @State private var showsCalendar = false

    static func title(_ day: LocalDay, today: LocalDay) -> String {
        switch today - day {
        case 0: "Today"
        case 1: "Yesterday"
        default: day.start(in: .current).formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
    }

    /// The day inside a sentence: "last recorded yesterday".
    static func phrase(_ day: LocalDay, today: LocalDay) -> String {
        today - day <= 1 ? title(day, today: today).lowercased() : title(day, today: today)
    }

    var body: some View {
        HStack(spacing: 0) {
            step("chevron.left", label: "Previous day", offset: -1, enabled: earliest.map { day > $0 } ?? true)
            Button { showsCalendar = true } label: {
                Text(Self.title(day, today: today)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .frame(minWidth: 96, minHeight: 44).contentShape(.rect)
            }
            .accessibilityHint("Opens a calendar")
            .accessibilityIdentifier("date-title")
            step("chevron.right", label: "Next day", offset: 1, enabled: day < today)
        }
        .popover(isPresented: $showsCalendar) {
            DatePicker("Day", selection: calendarBinding, in: calendarRange, displayedComponents: .date)
                .datePickerStyle(.graphical).labelsHidden().padding(Space.s).frame(width: 330)
                .presentationCompactAdaptation(.popover)
        }
    }

    private func step(_ symbol: String, label: String, offset: Int, enabled: Bool) -> some View {
        Button { day = day + offset } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .foregroundStyle(enabled ? Palette.textPrimary : Palette.textSecondary.opacity(0.4))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var calendarBinding: Binding<Date> {
        Binding { day.start(in: .current) } set: { date in
            day = min(LocalDay(date, in: .current), today)
            showsCalendar = false
        }
    }

    private var calendarRange: ClosedRange<Date> {
        let end = today.start(in: .current)
        return min(earliest?.start(in: .current) ?? .distantPast, end)...end
    }
}

#Preview("States") {
    @Previewable @State var day = PreviewData.today
    ScrollView {
        DateNavigator(day: $day, today: PreviewData.today)
        EmptyState(symbol: "moon", title: "No sleep recorded", message: "Add last night yourself, or connect a source that tracks sleep.", actionTitle: "Add sleep")
        PermissionState(symbol: "heart.text.square", title: "Use Apple Health", message: "Pulse reads only what you choose.", actionTitle: "Choose data") {}
        LoadingState(title: "Calculating 90 days", progress: 0.4)
        ErrorState(title: "Import stopped", message: "Your existing data is safe.") {}
    }.screenBackground()
}
