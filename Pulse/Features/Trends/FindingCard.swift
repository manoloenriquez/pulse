import PulseCore
import PulseMetrics
import SwiftUI

/// One association: the sentence, both groups, the size of the difference and what limits it.
struct FindingCard: View {
    let association: HabitAssociation
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    private var outcome: MetricID { association.outcome }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(headline).font(.headline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            groups
            effect
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("\(association.missingDays) \(association.missingDays == 1 ? "day" : "days") left out for a missing answer or reading.")
                if !association.confounders.isEmpty {
                    Text("Often on the same days: \(association.confounders.map { $0.shortName.lowercased() }.formatted(.list(type: .and))). The difference may come from those.")
                }
                Text("An association, not proof of a cause.")
            }
            .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .card()
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        InsightsLogic.headline(association.question, outcome: outcome, isHigher: (association.effect ?? 0) > 0)
    }

    private var groups: some View {
        let names = InsightsLogic.groupNames(association)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.m)) : AnyLayout(HStackLayout(alignment: .top, spacing: Space.l))
        return layout {
            group(names.first, association.yesMean, association.yesCount)
            group(names.second, association.noMean, association.noCount)
        }
    }

    private func group(_ title: String, _ mean: Double?, _ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.footnote).foregroundStyle(Palette.textSecondary)
            if let mean {
                let output = formatter.format(mean, for: outcome)
                MetricText(value: output.value, unit: output.unit, style: .title2)
            }
            Text("\(count) days").font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var effect: some View {
        if let effect = association.effect, let interval = association.interval {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Difference \(signed(effect)), likely between \(signed(interval.lowerBound)) and \(signed(interval.upperBound))")
                    .font(.subheadline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                EffectChart(effect: effect, interval: interval, color: outcome.color)
                HStack {
                    Text("Lower")
                    Spacer()
                    Text("Higher")
                }
                .overlay { Text("No difference") }
                .font(.caption2).foregroundStyle(Palette.textSecondary)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .accessibilityHidden(true)
                Text("95% interval").font(.caption2).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func signed(_ value: Double) -> String {
        guard let size = TrendText.magnitude(value, metric: outcome, formatter: formatter) else { return "0" }
        return (value > 0 ? "+" : "\u{2212}") + size
    }
}

/// The interval around the difference, on a scale centred on "no difference".
struct EffectChart: View {
    let effect: Double
    let interval: ClosedRange<Double>
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            let half = max(abs(interval.lowerBound), abs(interval.upperBound)) * 1.15
            let scale = half > 0 ? proxy.size.width / (2 * half) : 0
            let middle = proxy.size.width / 2
            let low = middle + interval.lowerBound * scale
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track).frame(height: 4)
                Rectangle().fill(Palette.textSecondary).frame(width: 1.5, height: 20).offset(x: middle - 0.75)
                Capsule().fill(color.opacity(0.45))
                    .frame(width: max(6, (interval.upperBound - interval.lowerBound) * scale), height: 10)
                    .offset(x: low)
                Circle().fill(color)
                    .frame(width: 14, height: 14)
                    .overlay { Circle().stroke(Palette.surface, lineWidth: 2) }
                    .offset(x: middle + effect * scale - 7)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }
}
