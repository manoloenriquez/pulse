import PulseCore
import PulseDevices
import SwiftUI

/// Heart rate with its zone. An old reading is named as old, never shown as the current one.
struct LiveHeartRateView: View {
    let zones: HeartRateZones?
    var style: Font.TextStyle = .largeTitle
    @Environment(LiveMonitor.self) private var live

    private var zone: Int? { live.heartRate.flatMap { zones?.zone(for: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Image(systemName: "heart.fill").font(.body).foregroundStyle(live.heartRate == nil ? Palette.textSecondary : Palette.heart).accessibilityHidden(true)
                MetricText(value: live.heartRate.map { "\(Int($0.rounded()))" } ?? "–", unit: "bpm", style: style)
                Spacer(minLength: Space.s)
                caption
            }
            if zones != nil { ZoneScale(zone: zone) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Heart rate")
        .accessibilityValue(spoken)
        .accessibilityIdentifier("active.heartRate")
    }

    @ViewBuilder private var caption: some View {
        Group {
            if live.heartRate != nil {
                if let zone { Text("Zone \(zone)") } else if zones != nil { Text("Below zone 1") } else { Text("Live") }
            } else if let last = live.latest {
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    Text("Last reading \(Self.age(context.date.timeIntervalSince(last.date))) ago")
                }
            } else {
                Text(live.snapshot.device == nil ? "No sensor" : "Waiting for a reading")
            }
        }
        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary)
        .multilineTextAlignment(.trailing)
    }

    static func age(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        return whole < 60 ? "\(whole / 5 * 5) s" : MetricFormatter.duration(minutes: seconds / 60)
    }

    private var spoken: String {
        if let rate = live.heartRate { return "\(Int(rate.rounded())) beats per minute" + (zone.map { ", zone \($0)" } ?? "") }
        guard let last = live.latest else { return "No reading" }
        return "No current reading. The last one was \(Self.age(Date.now.timeIntervalSince(last.date))) ago"
    }
}

/// Five steps with the current one filled. Position and height carry the zone, not only colour.
struct ZoneScale: View {
    let zone: Int?
    var body: some View {
        HStack(alignment: .center, spacing: Space.xs) {
            ForEach(1...5, id: \.self) { step in
                Capsule().fill(step == zone ? Palette.zones[step - 1] : Palette.track).frame(height: step == zone ? 12 : 5)
            }
        }
        .frame(height: 12)
        .motionAware(value: zone)
        .accessibilityHidden(true)
    }
}

/// The last ten minutes of heart rate, drawn at most every few seconds.
struct LiveHeartRateTrace: View {
    @Environment(LiveMonitor.self) private var live
    @State private var values: [Double?] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Last 10 minutes").font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
            if values.compactMap(\.self).count > 2 {
                TrendSparkline(values: values, color: Palette.heart).frame(height: 96)
            } else {
                Text("The line appears after a minute of readings.").font(.subheadline).foregroundStyle(Palette.textSecondary).frame(minHeight: 96, alignment: .topLeading)
            }
        }
        .task {
            while !Task.isCancelled {
                values = Self.sampled(live.recent, now: .now)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    /// Averages over 15 seconds; silent stretches stay empty.
    static func sampled(_ readings: [LiveMonitor.Reading], now: Date) -> [Double?] {
        var sums = [(total: Double, count: Int)](repeating: (0, 0), count: 40)
        for reading in readings {
            let index = 39 - Int(now.timeIntervalSince(reading.date) / 15)
            if sums.indices.contains(index) { sums[index].total += reading.bpm; sums[index].count += 1 }
        }
        let values = sums.map { $0.count > 0 ? $0.total / Double($0.count) : nil }
        return Array(values.drop { $0 == nil })
    }
}
