import PulseCore
import SwiftUI

/// Compact metric row: name, value, the user's normal, and a small trend. Used in lists.
struct MetricSummary: View {
    let metric: MetricID
    let value: Double?
    var baseline: Baseline?
    var trend: [Double?] = []
    /// Replaces the value when there is none.
    var unavailableText = "No data"
    /// Replaces the comparison, for example with the date of an older value.
    var note: String?
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.s)) : AnyLayout(HStackLayout(spacing: Space.m))
        layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(metric.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text(context).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s) }
            if trend.compactMap({ $0 }).count > 2, !typeSize.isAccessibilitySize {
                TrendSparkline(values: trend, color: metric.color, band: baseline.map { $0.lower...$0.upper })
                    .frame(width: 64, height: 28)
            }
            if let value {
                let output = formatter.format(value, for: metric)
                MetricText(value: output.value, unit: output.unit, style: .title3)
                    .frame(minWidth: 84, alignment: typeSize.isAccessibilitySize ? .leading : .trailing)
            } else {
                Text("–").font(.metric(.title3)).foregroundStyle(Palette.textSecondary).frame(minWidth: 84, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var context: String {
        guard let value else { return unavailableText }
        if let note { return note }
        guard let baseline else { return "Learning your normal" }
        return BaselineRangeChart.phrase(value: value, lower: baseline.lower, upper: baseline.upper)
    }
}

/// A metric with room to breathe: value, position within the normal range, one line of meaning.
struct MetricCard: View {
    let metric: MetricID
    let value: Double?
    var baseline: Baseline?
    var note: String?
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(metric.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary)
            if let value {
                let output = formatter.format(value, for: metric)
                MetricText(value: output.value, unit: output.unit, style: .title)
                if let baseline {
                    BaselineRangeChart(value: value, lower: baseline.lower, upper: baseline.upper, color: metric.color,
                                       accessibilityName: metric.title)
                }
            } else {
                Text("–").font(.metric(.title)).foregroundStyle(Palette.textSecondary).accessibilityLabel("No value")
            }
            if let note { Text(note).font(.footnote).foregroundStyle(Palette.textSecondary) }
        }
        .card()
        .accessibilityElement(children: .combine)
    }
}

/// A recommendation or finding. The "why" is always one tap away.
struct InsightCard: View {
    let title: String
    let message: String
    var symbol: String?
    var tint: Color = Palette.recovery
    var onWhy: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                if let symbol { Image(systemName: symbol).foregroundStyle(tint).font(.body.weight(.semibold)).accessibilityHidden(true) }
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
            }
            Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let onWhy {
                Button("Why am I seeing this?", action: onWhy)
                    .font(.subheadline.weight(.medium)).foregroundStyle(tint)
                    .frame(minHeight: 44, alignment: .bottomLeading).contentShape(.rect)
            }
        }
        .card()
    }
}

/// Connection and freshness are separate facts: a sensor can be connected and still send nothing.
struct DeviceStatusIndicator: View {
    enum Connection: Hashable { case none, searching, connected, disconnected, blocked }
    enum Freshness: Hashable { case live, stale(Date), none }

    let name: String
    let connection: Connection
    let freshness: Freshness
    var batteryPercent: Int?

    private var symbol: String {
        switch connection {
        case .none: "sensor.tag.radiowaves.forward"
        case .searching: "antenna.radiowaves.left.and.right"
        case .connected: freshness == .live ? "checkmark.circle.fill" : "exclamationmark.circle"
        case .disconnected: "minus.circle"
        case .blocked: "xmark.octagon"
        }
    }

    private var tint: Color {
        switch connection {
        case .connected: freshness == .live ? Palette.recovery : Palette.caution
        case .blocked: Palette.caution
        default: Palette.textSecondary
        }
    }

    var detail: String {
        switch (connection, freshness) {
        case (.none, _): "No sensor paired"
        case (.searching, _): "Looking for \(name)"
        case (.connected, .live): "Connected, receiving"
        case (.connected, .stale(let date)): "Connected, last reading \(date.formatted(.relative(presentation: .named)))"
        case (.connected, .none): "Connected, no readings yet"
        case (.disconnected, .stale(let date)): "Disconnected, last reading \(date.formatted(.relative(presentation: .named)))"
        case (.disconnected, _): "Disconnected"
        case (.blocked, _): "Bluetooth is unavailable"
        }
    }

    var body: some View {
        HStack(spacing: Space.s) {
            Image(systemName: symbol).foregroundStyle(tint).font(.body.weight(.medium)).frame(width: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: Space.s)
            if let batteryPercent {
                Label("\(batteryPercent)%", systemImage: batteryPercent > 60 ? "battery.75percent" : (batteryPercent > 20 ? "battery.50percent" : "battery.25percent"))
                    .font(.footnote.monospacedDigit()).foregroundStyle(batteryPercent <= 20 ? Palette.caution : Palette.textSecondary)
                    .accessibilityLabel("Battery \(batteryPercent) percent")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Where a value came from and how much to trust it.
struct DataQualityIndicator: View {
    let provenance: Provenance
    var sourceNames: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(1...3, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(level <= provenance.confidence.rawValue ? Palette.textPrimary : Palette.track)
                            .frame(width: 5, height: CGFloat(4 + level * 4))
                    }
                }
                .accessibilityHidden(true)
                Text("\(provenance.confidence.title) confidence").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Spacer()
                Text("\(Int((provenance.coverage * 100).rounded()))% of inputs").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            if !sourceNames.isEmpty { row("From", sourceNames.formatted(.list(type: .and))) }
            row("Method", provenance.algorithm)
            row("Calculated", provenance.computedAt.formatted(date: .abbreviated, time: .shortened))
            ForEach(provenance.limitations, id: \.self) { limitation in
                Text(limitation).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Palette.textSecondary)
            Spacer()
            Text(value).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.trailing)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
    }
}

#Preview("Cards") {
    ScrollView {
        VStack(spacing: 16) {
            MetricCard(metric: .hrvRMSSD, value: 58, baseline: PreviewData.hrvBaseline, note: "Overnight median")
            MetricSummary(metric: .restingHeartRate, value: 52, baseline: PreviewData.rhrBaseline, trend: [54, 53, nil, 55, 52, 52]).card()
            InsightCard(title: "Ready for a solid session", message: "HRV is above your normal and you met your sleep need.", symbol: "figure.run") {}
            DeviceStatusIndicator(name: "WHOOP 5.0", connection: .connected, freshness: .live, batteryPercent: 64).card()
            DataQualityIndicator(provenance: PreviewData.provenance, sourceNames: ["WHOOP 5.0"]).card()
        }.padding()
    }.screenBackground()
}
