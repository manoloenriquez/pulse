import Charts
import PulseCore
import SwiftUI

/// Horizontal zone breakdown. Each row states the zone, its bpm range, the time and the share.
struct HeartRateZoneChart: View {
    let zoneSeconds: [Double]
    var zones: HeartRateZones?

    var body: some View {
        let total = max(zoneSeconds.reduce(0, +), 1)
        let longest = max(zoneSeconds.max() ?? 0, 1)
        VStack(spacing: Space.m) {
            ForEach(Array(zoneSeconds.enumerated().reversed()), id: \.offset) { index, seconds in
                HStack(spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Zone \(index + 1)").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        if let zones { Text(range(index, zones)).font(.caption).foregroundStyle(Palette.textSecondary) }
                    }
                    .frame(minWidth: 76, alignment: .leading)
                    GeometryReader { proxy in
                        Capsule().fill(Palette.track)
                            .overlay(alignment: .leading) {
                                Capsule().fill(Palette.zones[index]).frame(width: proxy.size.width * seconds / longest)
                            }
                            .clipShape(.capsule)
                    }
                    .frame(height: 8)
                    Text(MetricFormatter.clock(seconds)).font(.subheadline.monospacedDigit())
                        .foregroundStyle(seconds > 0 ? Palette.textPrimary : Palette.textSecondary)
                        .frame(minWidth: 52, alignment: .trailing)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Zone \(index + 1)")
                .accessibilityValue("\(MetricFormatter.duration(minutes: seconds / 60)), \(Int((seconds / total * 100).rounded())) percent")
            }
        }
    }

    private func range(_ index: Int, _ zones: HeartRateZones) -> String {
        let low = Int(zones.lowerBounds[index].rounded())
        guard index + 1 < zones.lowerBounds.count else { return "\(low)+ bpm" }
        return "\(low)–\(Int(zones.lowerBounds[index + 1].rounded()) - 1) bpm"
    }
}

/// Sleep across one night. Draws stages only if the source supplied them; otherwise a plain asleep/awake strip.
struct SleepTimeline: View {
    let session: SleepSession

    private static let rows: [(SleepStage, String)] = [(.awake, "Awake"), (.rem, "REM"), (.core, "Core"), (.deep, "Deep")]

    static func color(_ stage: SleepStage) -> Color {
        switch stage {
        case .awake: Palette.energy
        case .rem: Palette.strain
        case .core: Palette.sleep
        case .deep: Palette.sleepDeep
        case .asleepUnspecified: Palette.sleep
        case .inBed: Palette.track
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if session.hasStages { staged } else { plain }
            HStack {
                Text(session.start, format: .dateTime.hour().minute())
                Spacer()
                Text(session.end, format: .dateTime.hour().minute())
            }
            .font(.caption.monospacedDigit()).foregroundStyle(Palette.textSecondary)
            .environment(\.timeZone, TimeZone(identifier: session.timeZoneIdentifier) ?? .current)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sleep timeline")
        .accessibilityValue(summary)
    }

    private var staged: some View {
        HStack(alignment: .top, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Self.rows, id: \.0) { Text($0.1).font(.caption).foregroundStyle(Palette.textSecondary).frame(height: 32) }
            }
            Canvas { context, size in
                let total = max(session.interval.duration, 1)
                for row in 0..<Self.rows.count {
                    let y = CGFloat(row) * 32 + 16
                    context.stroke(Path { $0.move(to: .init(x: 0, y: y)); $0.addLine(to: .init(x: size.width, y: y)) },
                                   with: .color(Palette.hairline), lineWidth: 1)
                }
                for stage in session.stages {
                    guard let row = Self.rows.firstIndex(where: { $0.0 == stage.stage }) else { continue }
                    let x = stage.start.timeIntervalSince(session.start) / total * size.width
                    let width = max(stage.duration / total * size.width, 1.5)
                    context.fill(Path(roundedRect: CGRect(x: x, y: CGFloat(row) * 32 + 7, width: width, height: 18), cornerRadius: 3),
                                 with: .color(Self.color(stage.stage)))
                }
            }
            .frame(height: 128)
        }
    }

    private var plain: some View {
        Canvas { context, size in
            let total = max(session.interval.duration, 1)
            context.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 6),
                         with: .color(session.stages.isEmpty ? Palette.sleep : Palette.track))
            for stage in session.stages where stage.stage != .inBed {
                let x = stage.start.timeIntervalSince(session.start) / total * size.width
                context.fill(Path(CGRect(x: x, y: 0, width: max(stage.duration / total * size.width, 1), height: size.height)),
                             with: .color(Self.color(stage.stage)))
            }
        }
        .frame(height: 28).clipShape(.rect(cornerRadius: 6))
    }

    private var summary: String {
        guard session.hasStages else { return session.asleepDuration.map { MetricFormatter.duration(minutes: $0 / 60) + " asleep" } ?? "Time in bed only" }
        return Self.rows.map { "\($0.1) \(MetricFormatter.duration(minutes: session.duration(of: $0.0) / 60))" }.joined(separator: ", ")
    }
}

/// The shape of a day: sleep, workouts and heart rate on one 24-hour axis.
struct DailyTimeline: View {
    struct Block: Identifiable, Hashable {
        enum Kind { case sleep, workout, gap }
        let id: String
        var kind: Kind
        var start: Date
        var end: Date
        var label: String
    }

    let interval: DateInterval
    let blocks: [Block]
    let heartRate: [ChartPoint]
    /// Marks the present on an unfinished day.
    var now: Date?

    var body: some View {
        VStack(spacing: Space.s) {
            Canvas { context, size in
                func x(_ date: Date) -> CGFloat {
                    CGFloat(min(max(date.timeIntervalSince(interval.start) / interval.duration, 0), 1)) * size.width
                }
                let lane = CGRect(x: 0, y: size.height - 10, width: size.width, height: 10)
                context.fill(Path(roundedRect: lane, cornerRadius: 5), with: .color(Palette.track))
                for block in blocks {
                    let left = x(block.start), width = max(x(block.end) - left, 4)
                    switch block.kind {
                    case .sleep, .workout:
                        let color = block.kind == .sleep ? Palette.sleep : Palette.strain
                        context.fill(Path(CGRect(x: left, y: 0, width: width, height: size.height - 14)), with: .color(color.opacity(0.10)))
                        context.fill(Path(roundedRect: CGRect(x: left, y: lane.minY, width: width, height: 10), cornerRadius: 5), with: .color(color))
                    case .gap:
                        var hatch = context
                        hatch.clip(to: Path(CGRect(x: left, y: lane.minY, width: width, height: 10)))
                        for offset in stride(from: left - 10, to: left + width, by: 4) {
                            hatch.stroke(Path { $0.move(to: .init(x: offset, y: lane.maxY)); $0.addLine(to: .init(x: offset + 10, y: lane.minY)) },
                                         with: .color(Palette.textSecondary.opacity(0.5)), lineWidth: 1)
                        }
                    }
                }
                let values = heartRate.map(\.value)
                if let low = values.min(), let high = values.max(), heartRate.count > 1 {
                    let span = max(high - low, 30), usable = size.height - 22
                    var path = Path(), previous: ChartPoint?
                    for point in heartRate {
                        let p = CGPoint(x: x(point.date), y: 4 + (1 - (point.value - low) / span) * usable)
                        if let previous, previous.segment == point.segment { path.addLine(to: p) } else { path.move(to: p) }
                        previous = point
                    }
                    context.stroke(path, with: .color(Palette.heart), style: .init(lineWidth: 1.5, lineJoin: .round))
                }
                if let now, interval.contains(now) {
                    context.fill(Path(CGRect(x: x(now) - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(Palette.textPrimary))
                }
            }
            .frame(height: 96)
            HStack {
                ForEach(0..<5) { index in
                    Text(interval.start.addingTimeInterval(interval.duration * Double(index) / 4), format: .dateTime.hour())
                    if index < 4 { Spacer() }
                }
            }
            .font(.caption2).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Day timeline")
        .accessibilityValue(blocks.filter { $0.kind != .gap }.map {
            "\($0.label) \($0.start.formatted(date: .omitted, time: .shortened)) to \($0.end.formatted(date: .omitted, time: .shortened))"
        }.joined(separator: ", "))
    }
}

/// Weeks as columns, Monday first. Days without data are outlined instead of filled.
struct CalendarHeatmap: View {
    let range: DayRange
    let values: [LocalDay: Double]
    var color: Color = Palette.recovery
    var domain: ClosedRange<Double> = 0...100
    var name = "Metric"
    var onSelect: (LocalDay) -> Void = { _ in }

    private var weeks: [[LocalDay]] {
        let start = range.first.startOfWeek
        return stride(from: 0, through: range.last - start, by: 7).map { offset in (0..<7).map { start + offset + $0 } }
    }

    var body: some View {
        let columns = weeks
        GeometryReader { proxy in
            let gap: CGFloat = 3
            let side = min((proxy.size.width - 18 - gap * CGFloat(columns.count - 1)) / CGFloat(columns.count), 22)
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) {
                    ForEach(["M", "T", "W", "T", "F", "S", "S"].indices, id: \.self) { index in
                        Text(["M", "", "W", "", "F", "", "S"][index]).font(.system(size: 9)).foregroundStyle(Palette.textSecondary)
                            .frame(width: 14, height: side)
                    }
                }
                ForEach(columns, id: \.first) { week in
                    VStack(spacing: gap) {
                        ForEach(week, id: \.self) { day in cell(day).frame(width: side, height: side) }
                    }
                }
            }
        }
        .aspectRatio(CGFloat(max(columns.count, 8)) / 7.2, contentMode: .fit)
        .frame(maxHeight: 7 * 25)
        // Squares this small cannot be targeted one by one, so VoiceOver gets each recorded day as a button.
        .accessibilityChildren {
            ForEach(range.days.filter { values[$0] != nil }, id: \.self) { day in
                Button("\(day.start(in: .current).formatted(.dateTime.weekday(.wide).day().month(.wide))), \(Int((values[day] ?? 0).rounded()))") { onSelect(day) }
            }
        }
        .accessibilityLabel("\(name) calendar")
        .accessibilityValue("\(values.keys.filter(range.contains).count) of \(range.count) days have data")
    }

    @ViewBuilder private func cell(_ day: LocalDay) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        if !range.contains(day) {
            Color.clear
        } else if let value = values[day] {
            let fraction = min(max((value - domain.lowerBound) / (domain.upperBound - domain.lowerBound), 0), 1)
            shape.fill(color.opacity(0.18 + 0.82 * fraction)).contentShape(.rect).onTapGesture { onSelect(day) }
        } else {
            shape.strokeBorder(Palette.hairline, lineWidth: 1)
        }
    }
}

#Preview("Timelines") {
    ScrollView {
        VStack(spacing: 32) {
            HeartRateZoneChart(zoneSeconds: [620, 1310, 1840, 720, 95], zones: PreviewData.zones)
            SleepTimeline(session: PreviewData.sleep)
            DailyTimeline(interval: PreviewData.dayInterval, blocks: PreviewData.blocks, heartRate: PreviewData.dayHeartRate)
            CalendarHeatmap(range: PreviewData.heatRange, values: PreviewData.heat)
        }.padding()
    }.screenBackground()
}
