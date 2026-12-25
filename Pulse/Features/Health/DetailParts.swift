import PulseCore
import PulseMetrics
import SwiftUI

/// Common frame of a metric screen: date navigation on top, then content with one rhythm.
struct DetailScreen<Content: View>: View {
    let title: String
    @Binding var day: LocalDay
    @ViewBuilder var content: Content
    @Environment(HistoryStore.self) private var history

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                DateNavigator(day: $day, today: history.today, earliest: history.firstDay)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, -Space.l)
                content
            }
            .padding(.horizontal, Space.l)
            .padding(.bottom, Space.section)
        }
        .screenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: day) { await history.ensure(DayRange(endingAt: day, count: 30)) }
    }
}

/// The current value read against the user's own range, or the reason there is none.
struct MetricHeadline: View {
    let metric: MetricID
    let value: Double?
    var baseline: Baseline?
    var reason: UnavailableReason?
    /// Scores use a fixed 0–100 scale; everything else scales around the normal range.
    var isScore = false
    var note: String?
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let value {
                let output = formatter.format(value, for: metric)
                MetricText(value: output.value, unit: output.unit, style: .largeTitle)
                if let baseline {
                    BaselineRangeChart(value: value, lower: baseline.lower, upper: baseline.upper, color: metric.color,
                                       bounds: isScore ? 0...100 : nil, accessibilityName: metric.title)
                    HStack(alignment: .firstTextBaseline) {
                        Text(BaselineRangeChart.phrase(value: value, lower: baseline.lower, upper: baseline.upper))
                            .foregroundStyle(Palette.textPrimary)
                        Spacer()
                        Text("Normal \(formatter.format(baseline.lower, for: metric).value)–\(formatter.format(baseline.upper, for: metric).joined)")
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .font(.subheadline)
                }
            } else {
                Text(reason?.shortText ?? "No data").font(.title2.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                Text((reason ?? .noData).explanation(for: metric)).font(.body).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note { Text(note).font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityIdentifier("metric.headline")
    }
}

struct DetailSection<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SectionHeader(title, subtitle: subtitle)
            content
        }
    }
}

/// Where the value came from and how it is calculated, collapsed until wanted.
struct MethodSection: View {
    let metric: MetricID
    var provenance: Provenance?
    var source: SourceID?
    @Environment(HistoryStore.self) private var history

    private var sourceNames: [String] {
        let ids = provenance?.sourceIDs ?? source.map { [$0] } ?? []
        return Array(Set(ids.filter { $0 != .derived }.map(history.sourceName))).sorted()
    }

    var body: some View {
        DetailSection(title: "About this number") {
            VStack(alignment: .leading, spacing: Space.l) {
                Text(metric.presentation.method).font(.subheadline).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider().overlay(Palette.hairline)
                if let provenance {
                    DataQualityIndicator(provenance: provenance, sourceNames: sourceNames)
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        Text("From").foregroundStyle(Palette.textSecondary)
                        Spacer()
                        Text(sourceNames.isEmpty ? "No source on this day" : sourceNames.formatted(.list(type: .and)))
                            .foregroundStyle(Palette.textPrimary).multilineTextAlignment(.trailing)
                    }
                    .font(.footnote)
                    .accessibilityElement(children: .combine)
                }
            }
            .card()
        }
    }
}

/// Signed effect of every input, largest first.
struct ContributionsSection: View {
    let title: String
    var subtitle: String?
    let contributions: [Contribution]
    var missing: [MetricID] = []
    let day: LocalDay
    @Environment(Router.self) private var router

    var body: some View {
        let sorted = contributions.sorted { abs($0.points) > abs($1.points) }
        let scale = sorted.first.map { abs($0.points) } ?? 1
        DetailSection(title: title, subtitle: subtitle) {
            VStack(alignment: .leading, spacing: Space.xl) {
                ForEach(sorted) { item in
                    Button { router.push(.metric(item.metric, day: day)) } label: {
                        ContributionBar(contribution: item, scale: scale).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens details")
                }
                if !missing.isEmpty {
                    Text("Not recorded: \(missing.map { $0.title.prefix(1).uppercased() + $0.title.dropFirst() }.formatted(.list(type: .and))). Left out rather than counted against you.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Suggestions from the coaching engine that relate to one metric.
struct NextStepsSection: View {
    let metrics: Set<MetricID>
    let day: LocalDay
    @Environment(HistoryStore.self) private var history
    @State private var explained: Recommendation?

    var body: some View {
        let items = Coach.recommendations(history: history, day: day)
            .filter { item in item.evidence.contains { metrics.contains($0.metric) } && item.kind != .recoveryExplanation }
        if !items.isEmpty {
            DetailSection(title: "What you can do") {
                VStack(spacing: Space.m) {
                    ForEach(items.prefix(2)) { item in
                        InsightCard(title: item.title, message: item.body, symbol: item.kind.symbol, tint: item.kind.tint) { explained = item }
                    }
                }
            }
            .sheet(item: $explained) { WhySheet(recommendation: $0) }
        }
    }
}

extension Recommendation.Kind {
    var symbol: String {
        switch self {
        case .unusualChange: "exclamationmark.triangle"
        case .lighterDay: "leaf"
        case .trainAsPlanned: "figure.run"
        case .recoveryExplanation: "info.circle"
        case .strainTarget: "scope"
        case .sleepDebt, .bedtime: "moon"
        case .scoreUnavailable: "hourglass"
        case .coverage: "waveform.path.badge.minus"
        }
    }

    var tint: Color {
        switch self {
        case .unusualChange, .lighterDay, .coverage: Palette.caution
        case .sleepDebt, .bedtime: Palette.sleep
        case .strainTarget: Palette.strain
        default: Palette.recovery
        }
    }
}

/// "Why am I seeing this?": the rule and the exact inputs behind a suggestion.
struct WhySheet: View {
    let recommendation: Recommendation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.metricFormatter) private var formatter
    @Environment(HistoryStore.self) private var history

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xl) {
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text(recommendation.title).font(.title2.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                        Text(recommendation.body).font(.body).foregroundStyle(Palette.textSecondary)
                    }
                    DetailSection(title: "The rule") {
                        Text(recommendation.rule).font(.body).foregroundStyle(Palette.textSecondary)
                    }
                    DetailSection(title: "Your numbers") {
                        VStack(alignment: .leading, spacing: Space.l) {
                            ForEach(Array(recommendation.evidence.enumerated()), id: \.offset) { _, item in evidence(item) }
                        }
                        .card()
                    }
                    Text("Pulse works this out on your iPhone with fixed rules. It is not medical advice.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.l)
            }
            .screenBackground()
            .navigationTitle("Why this suggestion").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }

    private func evidence(_ item: Evidence) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.metric.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text(DateNavigator.title(item.day, today: history.today)).font(.footnote).foregroundStyle(Palette.textSecondary)
                Spacer()
                if let value = item.value {
                    let output = format(value, item)
                    MetricText(value: output.value, unit: output.unit, style: .headline)
                }
            }
            if let value = item.value, let baseline = item.baseline {
                BaselineRangeChart(value: value, lower: baseline.lower, upper: baseline.upper, color: item.metric.color,
                                   accessibilityName: item.metric.title)
            }
            Text(item.text).font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// Recovery inputs carry sleep as a share of need, not as a score.
    private func format(_ value: Double, _ item: Evidence) -> MetricFormatter.Output {
        item.metric == .sleep && value <= 1 ? .init(value: formatter.number(value * 100), unit: "%") : formatter.format(value, for: item.metric)
    }
}
