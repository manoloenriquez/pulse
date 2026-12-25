import Charts
import PulseCore
import SwiftUI

/// Acute against chronic load. Line style, not only colour, tells them apart.
struct TrainingLoadSection: View {
    let data: TrendsData

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TrendHeader(title: "Training load", route: .metric(.trainingLoad))
            if data.loads.count < 2 {
                Text("Load appears after 14 days with a strain score.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            } else {
                summary
                chart
            }
        }
    }

    @ViewBuilder private var summary: some View {
        if let last = data.loads.last {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.xl) { figures(last) }
                VStack(alignment: .leading, spacing: Space.s) { figures(last) }
            }
        }
    }

    @ViewBuilder private func figures(_ load: TrendsMath.Load) -> some View {
        figure("Last 7 days", load.acute, dashed: false)
        figure("Last 28 days", load.chronic, dashed: true)
    }

    private func figure(_ title: String, _ value: Double, dashed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.formatted(.number.precision(.fractionLength(0)))).font(.metric(.title2)).foregroundStyle(Palette.textPrimary)
            HStack(spacing: Space.s) {
                Path { $0.move(to: CGPoint(x: 0, y: 1)); $0.addLine(to: CGPoint(x: 18, y: 1)) }
                    .stroke(dashed ? Palette.textSecondary : Palette.strain, style: .init(lineWidth: 2, dash: dashed ? [4, 3] : []))
                    .frame(width: 18, height: 2)
                    .accessibilityHidden(true)
                Text(title).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var chart: some View {
        Chart {
            ForEach(data.loads, id: \.day) { load in
                LineMark(x: .value("Day", load.day.chartDate), y: .value("Load", load.acute), series: .value("Series", "acute"))
                    .foregroundStyle(Palette.strain).lineStyle(.init(lineWidth: 2))
                LineMark(x: .value("Day", load.day.chartDate), y: .value("Load", load.chronic), series: .value("Series", "chronic"))
                    .foregroundStyle(Palette.textSecondary).lineStyle(.init(lineWidth: 2, dash: [4, 3]))
            }
        }
        .chartXScale(domain: data.range.first.chartDate...data.range.last.chartDate)
        .trendAxes()
        .frame(height: 132)
        .accessibilityLabel("Training load over \(data.choice.title)")
        .accessibilityValue(data.loads.last.map { "7 day load \(Int($0.acute.rounded())), 28 day load \(Int($0.chronic.rounded()))" } ?? "")
    }
}

extension View {
    func trendAxes() -> some View {
        chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(Palette.hairline)
                AxisValueLabel().font(.caption2).foregroundStyle(Palette.textSecondary)
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel().font(.caption2).foregroundStyle(Palette.textSecondary)
            }
        }
    }
}

struct WorkoutFrequencySection: View {
    let data: TrendsData

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TrendHeader(title: "Workouts", route: .workoutHistory)
            if data.workoutCount == 0 {
                Text("No workouts in the last \(data.choice.title).").font(.subheadline).foregroundStyle(Palette.textSecondary)
            } else {
                WeeklyBars(points: data.workoutsPerWeek, color: Palette.strain,
                           summary: perWeek, caption: "\(data.workoutCount) workouts in \(data.choice.title)") {
                    "\($0.formatted(.number.precision(.fractionLength(0...1))))"
                }
            }
        }
    }

    private var perWeek: String {
        let mean = Double(data.workoutCount) / (Double(data.range.count) / 7)
        return "\(mean.formatted(.number.precision(.fractionLength(0...1)))) a week"
    }
}

/// One bar per week, Monday to Sunday.
struct WeeklyBars: View {
    let points: [TrendPoint]
    let color: Color
    let summary: String
    let caption: String
    let format: (Double) -> String

    var body: some View {
        InteractiveTimeSeriesChart(
            points: points.map { ChartPoint(date: $0.day.chartDate, value: $0.value) },
            color: color, style: .bars,
            domain: domain, unit: .weekOfYear, height: 112, format: format,
            dateFormat: .dateTime.day().month(.abbreviated), caption: caption, summaryValue: summary)
    }

    private var domain: ClosedRange<Date>? {
        guard let first = points.first?.day, let last = points.last?.day else { return nil }
        return (first - 1).chartDate...(last + 7).chartDate
    }
}

struct StrengthSection: View {
    let data: TrendsData
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        if !data.volumePerWeek.isEmpty {
            VStack(alignment: .leading, spacing: Space.s) {
                TrendHeader(title: "Strength volume", route: .metric(.strengthVolume))
                WeeklyBars(points: data.volumePerWeek, color: Palette.strain,
                           summary: formatter.format(average, for: .strengthVolume).joined,
                           caption: "Average week with strength sets") { formatter.format($0, for: .strengthVolume).joined }
                if let lift = data.topLift, lift.points.count > 1 { liftChart(lift) }
            }
        }
    }

    private var average: Double {
        TrendsMath.mean(data.volumePerWeek.map(\.value).filter { $0 > 0 }) ?? 0
    }

    private func liftChart(_ lift: TrendsData.Lift) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            TrendHeader(title: lift.name, route: .exercise(lift.exerciseID))
            InteractiveTimeSeriesChart(
                points: lift.points.map { ChartPoint(date: $0.day.chartDate, value: $0.value) },
                color: Palette.strain, height: 112,
                format: { oneDecimal($0) },
                dateFormat: .dateTime.day().month(.abbreviated),
                caption: change(lift), summaryValue: lift.points.last.map { oneDecimal($0.value) } ?? "–")
        }
    }

    private func change(_ lift: TrendsData.Lift) -> String {
        let base = "Estimated one-rep max"
        guard let first = lift.points.first, let last = lift.points.last else { return base }
        let difference = last.value - first.value
        guard abs(difference) >= 0.05 else { return "\(base), unchanged since \(first.day.shortDate)" }
        return "\(base), \(difference > 0 ? "up" : "down") \(oneDecimal(abs(difference))) since \(first.day.shortDate)"
    }

    /// An estimate does not deserve more than one decimal.
    private func oneDecimal(_ kilograms: Double) -> String {
        let output = formatter.mass(kilograms, digits: 1)
        return "\(output.value.replacingOccurrences(of: #"[.,]0$"#, with: "", options: .regularExpression)) \(output.unit)"
    }
}
