import PulseCore
import PulseMetrics
import SwiftUI

struct ReportContent: View {
    let data: ReportData
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        if data.isEmpty {
            EmptyState(symbol: "calendar", title: "Nothing recorded",
                       message: "This \(ReportText.noun(data.period)) has no readings or workouts yet.")
        } else {
            coverage
            averages
            highlights
            training
            sleep
            patterns
        }
    }

    private var coverage: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(ReportText.basis(data)).font(.headline).foregroundStyle(Palette.textPrimary)
            if data.isInProgress {
                Text("The \(ReportText.noun(data.period)) is still in progress, so these numbers can change.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            HStack(spacing: data.range.count > 7 ? 2 : Space.s) {
                ForEach(data.report.coverage) { day in
                    Capsule()
                        .fill(day.metrics.isEmpty || day.day > data.today ? Palette.track : Palette.textSecondary)
                        .frame(height: 8)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var averageMetrics: [MetricID] {
        [.recovery, .sleepDuration, data.hrv, .restingHeartRate, .strain, .steps].filter { data.comparison($0) != nil }
    }

    @ViewBuilder private var averages: some View {
        if !averageMetrics.isEmpty {
            group("Averages") {
                ForEach(averageMetrics) { metric in
                    if metric != averageMetrics.first { Divider().overlay(Palette.hairline) }
                    if let comparison = data.comparison(metric), let mean = comparison.mean {
                        let output = formatter.format(mean, for: metric)
                        ReportRow(title: ReportText.averageTitle(metric),
                                  detail: ReportText.change(comparison, period: data.period, formatter: formatter),
                                  value: output.value, unit: output.unit,
                                  note: "\(comparison.daysCounted) \(comparison.daysCounted == 1 ? "day" : "days")")
                    }
                }
            }
        }
    }

    @ViewBuilder private var highlights: some View {
        if !data.report.highlights.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader("Highlights")
                ForEach(data.report.highlights, id: \.metric) { highlight in
                    let text = ReportText.highlight(highlight, formatter: formatter)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(text.title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(text.detail).font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var training: some View {
        group("Training") {
            if data.workoutCount == 0 {
                Text("No workouts recorded.").font(.subheadline).foregroundStyle(Palette.textSecondary).padding(.vertical, Space.m)
            } else {
                ReportRow(title: "Workouts", detail: "\(MetricFormatter.duration(minutes: data.workoutMinutes)) in total",
                          value: "\(data.workoutCount)", unit: "")
                ForEach(data.activities) { activity in
                    Divider().overlay(Palette.hairline)
                    ReportRow(title: activity.title,
                              detail: "\(activity.count) \(activity.count == 1 ? "session" : "sessions")",
                              value: MetricFormatter.duration(minutes: activity.minutes), unit: "")
                }
            }
            if let strength = data.strength {
                Divider().overlay(Palette.hairline)
                let volume = formatter.format(strength.volume, for: .strengthVolume)
                ReportRow(title: "Strength volume", detail: strengthDetail(strength), value: volume.value, unit: volume.unit)
            }
        }
    }

    private func strengthDetail(_ strength: ReportData.Strength) -> String {
        let base = "\(strength.sets) working sets"
        guard let previous = strength.previousVolume else { return base }
        return "\(base). Before: \(formatter.format(previous, for: .strengthVolume).joined)"
    }

    @ViewBuilder private var sleep: some View {
        if let sleep = data.sleep {
            group("Sleep") {
                ReportRow(title: "Nights recorded", detail: "\(sleep.nightsMeetingNeed) met your sleep need",
                          value: "\(sleep.nights)", unit: "")
                if let bedtime = sleep.bedtime, let wake = sleep.wake {
                    Divider().overlay(Palette.hairline)
                    ReportRow(title: "Usual times", detail: "Average bedtime and wake time",
                              value: "\(ReportText.clock(bedtime)) – \(ReportText.clock(wake))", unit: "")
                }
            }
        }
    }

    @ViewBuilder private var patterns: some View {
        if !data.findings.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader("From your journal", subtitle: "Associations over the \(InsightsLoader.window) days up to this \(ReportText.noun(data.period))")
                ForEach(data.findings) { FindingCard(association: $0) }
            }
        }
    }

    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader(title)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, Space.l)
                .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
        }
    }
}

/// Title and context on the left, value on the right; stacked at large text sizes.
struct ReportRow: View {
    let title: String
    let detail: String
    let value: String
    let unit: String
    var note: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.m))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s) }
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                MetricText(value: value, unit: unit, style: .title3)
                if let note { Text(note).font(.caption).foregroundStyle(Palette.textSecondary) }
            }
        }
        .padding(.vertical, Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
