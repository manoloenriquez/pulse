import PulseCore
import SwiftUI

/// The chosen lines of a report. Holds nothing that was not selected, and nothing that names the user.
struct ShareContent: Equatable {
    struct Line: Equatable, Identifiable {
        let item: ShareItem
        let title: String
        let value: String
        let unit: String
        let detail: String
        var id: ShareItem { item }
    }

    var heading: String
    var period: String
    var basis: String
    var lines: [Line]
    var isDemo: Bool

    static func available(_ data: ReportData) -> [ShareItem] {
        ShareItem.allCases.filter { item in
            switch item {
            case .workouts: data.workoutCount > 0
            case .strength: data.strength != nil
            default: data.comparison(item.metric(hrv: data.hrv)) != nil
            }
        }
    }

    init(data: ReportData, selection: Set<ShareItem>, formatter: MetricFormatter, isDemo: Bool) {
        heading = data.period == .week ? "My week" : "My month"
        period = ReportText.title(data)
        basis = ReportText.basis(data) + (data.isInProgress ? ", still in progress" : "")
        self.isDemo = isDemo
        lines = Self.available(data).filter(selection.contains).compactMap { item in
            switch item {
            case .workouts:
                return Line(item: item, title: item.title, value: "\(data.workoutCount)", unit: "",
                            detail: "\(MetricFormatter.duration(minutes: data.workoutMinutes)) in total")
            case .strength:
                guard let strength = data.strength else { return nil }
                let output = formatter.format(strength.volume, for: .strengthVolume)
                return Line(item: item, title: item.title, value: output.value, unit: output.unit,
                            detail: "\(strength.sets) working sets")
            default:
                let metric = item.metric(hrv: data.hrv)
                guard let comparison = data.comparison(metric), let mean = comparison.mean else { return nil }
                let output = formatter.format(mean, for: metric)
                let detail = comparison.change == nil ? "Average of \(comparison.daysCounted) days"
                    : "Average, \(ReportText.change(comparison, period: data.period, formatter: formatter).lowercased())"
                return Line(item: item, title: item == .sleepDuration ? "Sleep per night" : ReportText.averageTitle(metric),
                            value: output.value, unit: output.unit, detail: detail)
            }
        }
    }
}

/// Portrait card with a fixed width. Rendered to an image at a fixed text size.
struct ReportShareCard: View {
    let content: ShareContent

    static let width: CGFloat = 390

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Pulse").font(.headline).foregroundStyle(Palette.recovery)
                Text(content.heading).font(.largeTitle.weight(.bold)).foregroundStyle(Palette.textPrimary)
                Text(content.period).font(.title3).foregroundStyle(Palette.textSecondary)
            }
            VStack(spacing: 0) {
                ForEach(content.lines) { line in
                    Rectangle().fill(Palette.hairline).frame(height: 1)
                    row(line)
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(content.basis)
                if content.isDemo {
                    Text("Demo data").fontWeight(.semibold).foregroundStyle(Palette.caution)
                }
            }
            .font(.footnote)
            .foregroundStyle(Palette.textSecondary)
        }
        .padding(Space.xxl)
        .frame(width: Self.width, alignment: .leading)
        .frame(minHeight: Self.width * 1.25, alignment: .top)
        .background(Palette.background)
    }

    private func row(_ line: ShareContent.Line) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(line.title).font(.subheadline.weight(.medium)).foregroundStyle(line.item.tint)
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Text(line.value).font(.metric(.largeTitle)).foregroundStyle(Palette.textPrimary)
                Text(line.unit).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary)
            }
            Text(line.detail).font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.l)
    }
}

extension ShareItem {
    var tint: Color {
        switch self {
        case .sleepDuration: Palette.sleep
        case .workouts, .strength, .strain: Palette.strain
        case .steps: Palette.energy
        case .recovery, .hrv: Palette.recovery
        case .restingHeartRate: Palette.heart
        }
    }
}
