import PulseCore
import SwiftUI

/// The signature element of Pulse: today's value as a marker on a scale where the user's normal
/// range is drawn as a band. Position carries the meaning; colour only reinforces it.
struct BaselineRangeChart: View {
    let value: Double
    let lower: Double
    let upper: Double
    var color: Color = Palette.recovery
    /// Fixed scale, for example 0…100. Without one the scale adapts around the normal range.
    var bounds: ClosedRange<Double>?
    var accessibilityName = "Value"

    private var scale: ClosedRange<Double> {
        if let bounds { return bounds }
        let width = max(upper - lower, abs(upper) * 0.05, 0.001)
        return min(lower - width, value - width * 0.15)...max(upper + width, value + width * 0.15)
    }

    private func position(_ x: Double) -> Double {
        min(max((x - scale.lowerBound) / (scale.upperBound - scale.lowerBound), 0), 1)
    }

    static func phrase(value: Double, lower: Double, upper: Double) -> String {
        value > upper ? "Above your normal" : (value < lower ? "Below your normal" : "In your normal range")
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track).frame(height: 4)
                Capsule().fill(color.opacity(0.38))
                    .frame(width: max(6, (position(upper) - position(lower)) * width), height: 10)
                    .offset(x: position(lower) * width)
                Capsule().fill(color)
                    .frame(width: 4, height: 20)
                    .overlay { Capsule().stroke(Palette.background, lineWidth: 1.5).padding(-1) }
                    .offset(x: position(value) * (width - 4))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 20)
        .motionAware(value: value)
        .accessibilityElement()
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(Self.phrase(value: value, lower: lower, upper: upper))
    }
}

/// A contributor's effect: bars grow right for helping and left for hurting, from a shared centre line.
struct ContributionBar: View {
    let contribution: Contribution
    /// Largest magnitude among the siblings, so bars are comparable.
    let scale: Double
    @Environment(\.metricFormatter) private var formatter

    private var points: Int { Int(contribution.points.rounded()) }

    /// The measured value next to its normal range says more than a sentence repeating the sign.
    private var detail: String {
        switch contribution.metric {
        case .sleep where contribution.value <= 1: return "\(Int((contribution.value * 100).rounded()))% of the sleep you needed"
        case .sleepConsistency: return "\(Int(contribution.value.rounded()))% regular over 14 nights"
        default:
            guard let baseline = contribution.baseline else { return contribution.explanation }
            let value = formatter.format(contribution.value, for: contribution.metric).joined
            let lower = formatter.format(baseline.lower, for: contribution.metric).value, upper = formatter.format(baseline.upper, for: contribution.metric).value
            return "\(value), your normal is \(lower)–\(upper)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(contribution.metric.title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Spacer()
                Text(points == 0 ? "No effect" : "\(points > 0 ? "+" : "\u{2212}")\(abs(points))")
                    .font(points == 0 ? .subheadline : .metric(.subheadline))
                    .foregroundStyle(points == 0 ? Palette.textSecondary : Palette.textPrimary)
            }
            GeometryReader { proxy in
                let half = proxy.size.width / 2
                let length = scale > 0 ? min(abs(contribution.points) / scale, 1) * half : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track).frame(height: 4)
                    Capsule().fill(contribution.points >= 0 ? Palette.recovery : Palette.caution)
                        .frame(width: max(length, points == 0 ? 0 : 3), height: 8)
                        .offset(x: contribution.points >= 0 ? half : half - length)
                    Rectangle().fill(Palette.textSecondary).frame(width: 1.5, height: 14).offset(x: half)
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 14)
            .accessibilityHidden(true)
            Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview("Range and contributions") {
    VStack(alignment: .leading, spacing: 24) {
        BaselineRangeChart(value: 58, lower: 41, upper: 52)
        BaselineRangeChart(value: 31, lower: 40, upper: 58, color: Palette.strain, bounds: 0...100)
        ForEach(PreviewData.contributions) { ContributionBar(contribution: $0, scale: 14) }
    }
    .padding().frame(maxHeight: .infinity).screenBackground()
}
