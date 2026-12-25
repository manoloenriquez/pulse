import SwiftUI
import WidgetKit

struct RecoveryWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "recovery", provider: SnapshotProvider()) { entry in
            ScoreWidgetView(entry: entry, title: "Recovery", symbol: "arrow.trianglehead.2.clockwise", color: Palette.recovery,
                            score: entry.snapshot.recovery, link: "pulse://metric/recovery")
        }
        .configurationDisplayName("Recovery")
        .description("Today's recovery against your normal range.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct SleepWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "sleep", provider: SnapshotProvider()) { entry in
            ScoreWidgetView(entry: entry, title: "Sleep", symbol: "moon", color: Palette.sleep,
                            score: entry.snapshot.sleep, headline: entry.snapshot.sleepDuration, link: "pulse://metric/sleep")
        }
        .configurationDisplayName("Sleep")
        .description("How well last night covered your sleep need.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

struct StrainWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "strain", provider: SnapshotProvider()) { entry in
            ScoreWidgetView(entry: entry, title: "Strain", symbol: "bolt", color: Palette.strain,
                            score: entry.snapshot.strain, target: entry.snapshot.strainTarget, link: "pulse://metric/strain")
        }
        .configurationDisplayName("Training load")
        .description("Today's strain and your suggested range.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

struct ScoreWidgetView: View {
    let entry: SnapshotEntry
    let title: String
    let symbol: String
    let color: Color
    let score: WidgetSnapshot.Score
    var headline: String?
    var target: ClosedRange<Double>?
    let link: String

    @Environment(\.widgetFamily) private var family

    private var isLockScreen: Bool { family == .accessoryCircular || family == .accessoryRectangular || family == .accessoryInline }
    private var isHidden: Bool { isLockScreen && !entry.snapshot.showsOnLockScreen }
    private var value: Double? { entry.isOutdated || isHidden ? nil : score.value }
    private var text: String { value.map { "\(Int($0.rounded()))" } ?? "–" }
    private var note: String {
        if isHidden { return "Hidden on the Lock Screen" }
        return entry.isOutdated ? "Open Pulse to update" : score.note
    }
    private var reference: ClosedRange<Double>? {
        target ?? score.lower.flatMap { low in score.upper.map { min(low, $0)...max(low, $0) } }
    }

    var body: some View {
        content
            .widgetURL(URL(string: link))
            .containerBackground(for: .widget) { Palette.surface }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value == nil ? note : "\(text). \(note)")
            .privacySensitive(isLockScreen)
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: value ?? 0, in: 0...100) { Image(systemName: symbol) } currentValueLabel: { Text(text) }
                .gaugeStyle(.accessoryCircular)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: symbol).font(.headline).widgetAccentable()
                Text(value == nil ? note : "\(headline ?? text) · \(note)").font(.caption).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .accessoryInline:
            Label(value == nil ? title : "\(title) \(text)", systemImage: symbol)
        default:
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    if entry.snapshot.isDemo { Text("Demo").font(.caption2.weight(.semibold)).foregroundStyle(Palette.energy) }
                }
                Spacer(minLength: 4)
                Text(text).font(.system(size: 46, weight: .semibold).width(.expanded).monospacedDigit())
                    .foregroundStyle(value == nil ? Palette.textSecondary : Palette.textPrimary)
                    .minimumScaleFactor(0.6).lineLimit(1)
                ScaleBar(value: value, color: color, reference: reference).padding(.vertical, 6)
                Text(note).font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(2, reservesSpace: true)
            }
        }
    }
}

/// The widget-sized version of the app's range bar.
struct ScaleBar: View {
    let value: Double?
    let color: Color
    let reference: ClosedRange<Double>?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track).frame(height: 4)
                if let reference {
                    Capsule().fill(color.opacity(0.4))
                        .frame(width: max(4, (reference.upperBound - reference.lowerBound) / 100 * width), height: 8)
                        .offset(x: reference.lowerBound / 100 * width)
                }
                if let value {
                    Capsule().fill(color).frame(width: 4, height: 16).offset(x: min(max(value / 100, 0), 1) * (width - 4))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 16)
    }
}

struct OverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "overview", provider: SnapshotProvider()) { OverviewWidgetView(entry: $0) }
            .configurationDisplayName("Today")
            .description("Recovery, sleep and strain with today's suggestion.")
            .supportedFamilies([.systemMedium])
    }
}

struct OverviewWidgetView: View {
    let entry: SnapshotEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 16) {
                column("Recovery", entry.snapshot.recovery, Palette.recovery, nil)
                column("Sleep", entry.snapshot.sleep, Palette.sleep, nil)
                column("Strain", entry.snapshot.strain, Palette.strain, entry.snapshot.strainTarget)
            }
            Spacer(minLength: 0)
            Text(entry.isOutdated ? "Open Pulse to update today." : (entry.snapshot.isDemo ? "Demo: " : "") + entry.snapshot.recommendation)
                .font(.footnote).foregroundStyle(Palette.textSecondary).lineLimit(2)
        }
        .widgetURL(URL(string: "pulse://tab/today"))
        .containerBackground(for: .widget) { Palette.surface }
    }

    private func column(_ title: String, _ score: WidgetSnapshot.Score, _ color: Color, _ target: ClosedRange<Double>?) -> some View {
        let value = entry.isOutdated ? nil : score.value
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Palette.textSecondary)
            Text(value.map { "\(Int($0.rounded()))" } ?? "–")
                .font(.system(size: 32, weight: .semibold).width(.expanded).monospacedDigit())
                .foregroundStyle(value == nil ? Palette.textSecondary : Palette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.6)
            ScaleBar(value: value, color: color, reference: target ?? score.lower.flatMap { low in score.upper.map { min(low, $0)...max(low, $0) } })
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value.map { "\(Int($0.rounded())). \(score.note)" } ?? score.note)
    }
}

#Preview("Recovery", as: .systemSmall) { RecoveryWidget() } timeline: {
    SnapshotEntry(date: .now, snapshot: .sample)
    SnapshotEntry(date: .now, snapshot: .empty)
}
#Preview("Overview", as: .systemMedium) { OverviewWidget() } timeline: { SnapshotEntry(date: .now, snapshot: .sample) }
