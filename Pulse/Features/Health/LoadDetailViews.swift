import PulseCore
import PulseMetrics
import SwiftUI

struct StrainDetailView: View {
    @Binding var day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @State private var workouts: [Workout] = []

    var body: some View {
        let summary = history.summary(for: day)
        let strain = summary?.strain ?? .unavailable(day == history.today ? .notYet : .noData)
        let load = summary?.load.value
        DetailScreen(title: "Strain", day: $day) {
            VStack(alignment: .leading, spacing: Space.m) {
                if let score = strain.value {
                    MetricText(value: score.score.rounded().formatted(), style: .largeTitle)
                    if let load {
                        BaselineRangeChart(value: score.score, lower: load.targetLower, upper: load.targetUpper, color: Palette.strain,
                                           bounds: 0...100, accessibilityName: "Strain")
                        Text(guide(score.score, load)).font(.subheadline).foregroundStyle(Palette.textPrimary)
                    }
                    Text(MetricID.strain.presentation.summary).font(.body).foregroundStyle(Palette.textSecondary)
                } else {
                    MetricHeadline(metric: .strain, value: nil, reason: strain.reason)
                }
            }
            if let score = strain.value, score.zoneSeconds.reduce(0, +) > 0 {
                DetailSection(title: "Time in heart rate zones", subtitle: "Zones are set from your resting and maximum heart rate") {
                    HeartRateZoneChart(zoneSeconds: score.zoneSeconds, zones: zones(summary))
                }
            }
            if !workouts.isEmpty {
                DetailSection(title: "Workouts") {
                    VStack(spacing: 0) {
                        ForEach(workouts) { workout in
                            NavigationLink(value: Route.workout(workout.id)) { WorkoutLine(workout: workout) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            MetricChartSection(metric: .strain, day: day)
            if let load {
                LoadSection(load: load)
            } else if let reason = summary?.load.reason {
                DetailSection(title: "Recent training load") {
                    Text(reason.explanation(for: .trainingLoad)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            NextStepsSection(metrics: [.strain, .trainingLoad, .heartRate], day: day)
            MethodSection(metric: .strain, provenance: strain.provenance)
        }
        .task(id: "\(day)-\(history.revision)") {
            workouts = (try? await services?.database.countedWorkouts(in: history.timeline.interval(for: day))) ?? []
        }
    }

    private func zones(_ summary: DailySummary?) -> HeartRateZones? {
        HeartRateZoneModel.zones(profile: history.profile,
                                 restingHeartRate: summary?.values[.restingHeartRate] ?? summary?.baselines[.restingHeartRate]?.center,
                                 on: history.timeline.interval(for: day).end)
    }

    private func guide(_ score: Double, _ load: TrainingLoad) -> String {
        let range = "\(Int(load.targetLower.rounded()))–\(Int(load.targetUpper.rounded()))"
        if score < load.targetLower { return "Below today's guide of \(range)" }
        return score > load.targetUpper ? "Above today's guide of \(range)" : "Within today's guide of \(range)"
    }
}

/// One workout as a quiet row. Used on Today and on metric screens.
struct WorkoutLine: View {
    let workout: Workout
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        HStack(spacing: Space.m) {
            Image(systemName: workout.activity.symbolName).font(.title3).foregroundStyle(Palette.strain).frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(workout.displayTitle).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: Space.s)
            Text(MetricFormatter.duration(minutes: workout.activeDuration / 60)).font(.metric(.subheadline)).foregroundStyle(Palette.textPrimary)
        }
        .padding(.vertical, Space.m)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts = [workout.start.formatted(date: .omitted, time: .shortened)]
        if let distance = workout.distanceMeters, distance > 0 { parts.append(formatter.distance(distance).joined) }
        if let average = workout.averageHeartRate { parts.append("\(Int(average.rounded())) bpm") }
        return parts.joined(separator: ", ")
    }
}

struct EnergyDetailView: View {
    @Binding var day: LocalDay
    @Environment(HistoryStore.self) private var history

    var body: some View {
        let energy = history.summary(for: day)?.energy ?? .unavailable(day == history.today ? .notYet : .noData)
        DetailScreen(title: "Energy", day: $day) {
            MetricHeadline(metric: .energy, value: energy.value?.level, reason: energy.reason,
                           note: energy.value.map { "You started the day at about \(Int($0.startingLevel)). \(MetricID.energy.presentation.summary)" })
            MetricChartSection(metric: .energy, day: day)
            if let estimate = energy.value {
                let start = estimate.contributions.filter { $0.weight > 0 }
                let through = estimate.contributions.filter { $0.weight == 0 }
                if !start.isEmpty { EnergyLines(title: "Where you started", items: start) }
                if !through.isEmpty { EnergyLines(title: "Since waking", items: through) }
            }
            MethodSection(metric: .energy, provenance: energy.provenance)
        }
    }
}

private struct EnergyLines: View {
    let title: String
    let items: [Contribution]

    var body: some View {
        DetailSection(title: title) {
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(item)).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                            Text(item.explanation).font(.footnote).foregroundStyle(Palette.textSecondary)
                        }
                        Spacer()
                        Text("\(item.points >= 0 ? "+" : "\u{2212}")\(Int(abs(item.points).rounded()))").font(.metric(.body)).foregroundStyle(Palette.textPrimary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func name(_ item: Contribution) -> String {
        guard item.metric == .energy else { return item.metric.title }
        return item.weight > 0 ? "Yesterday's close" : "Time awake"
    }
}

struct StressDetailView: View {
    @Binding var day: LocalDay
    @Environment(HistoryStore.self) private var history

    var body: some View {
        let stress = history.summary(for: day)?.stress ?? .unavailable(day == history.today ? .notYet : .noData)
        DetailScreen(title: "Stress", day: $day) {
            MetricHeadline(metric: .stress, value: stress.value?.level, baseline: history.typicalRange(.stress, before: day),
                           reason: stress.reason, isScore: true, note: MetricID.stress.presentation.summary)
            MetricChartSection(metric: .stress, day: day)
            if let estimate = stress.value {
                DetailSection(title: "What was left out") {
                    Text(estimate.excludedActiveMinutes > 0
                        ? "\(MetricFormatter.duration(minutes: estimate.excludedActiveMinutes)) of activity and recovery from it, because movement raises heart rate for other reasons."
                        : "Nothing. You were still or asleep for the whole recorded time.")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            MethodSection(metric: .stress, provenance: stress.provenance)
        }
    }
}

struct HeartRateDetailView: View {
    @Binding var day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(LiveMonitor.self) private var live
    @Environment(Router.self) private var router
    @Environment(\.services) private var services
    @State private var gaps: [RecordingGap] = []
    @State private var sources: [SourceID] = []

    var body: some View {
        let summary = history.summary(for: day)
        DetailScreen(title: "Heart rate", day: $day) {
            if day == history.today { LiveHeartRatePanel() }
            MetricChartSection(metric: .heartRate, day: day)
            VStack(spacing: 0) {
                NavigationLink(value: Route.metric(.restingHeartRate, day: day)) {
                    MetricSummary(metric: .restingHeartRate, value: summary?.values[.restingHeartRate], baseline: summary?.baselines[.restingHeartRate],
                                  trend: history.trend(.restingHeartRate, endingAt: day))
                }
                .buttonStyle(.plain)
            }
            if !gaps.isEmpty {
                DetailSection(title: "Interruptions", subtitle: "Pulse leaves these empty instead of guessing") {
                    VStack(alignment: .leading, spacing: Space.m) {
                        ForEach(gaps.prefix(8)) { gap in
                            HStack(alignment: .firstTextBaseline) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(gap.reason.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                                    Text("\(gap.start.formatted(date: .omitted, time: .shortened)) to \(gap.end.formatted(date: .omitted, time: .shortened))")
                                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                                }
                                Spacer()
                                Text(MetricFormatter.duration(minutes: gap.end.timeIntervalSince(gap.start) / 60))
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            MethodSection(metric: .heartRate, sources: sources)
        }
        .task(id: "\(day)-\(history.revision)") {
            let interval = history.timeline.interval(for: day)
            let minutes = (try? await services?.database.heartRateMinutes(in: interval, priority: history.priority)) ?? []
            sources = Set(minutes.map(\.sourceID)).sorted { $0.rawValue < $1.rawValue }
            let found = (try? await services?.database.gaps(in: interval)) ?? []
            gaps = found.filter { $0.end.timeIntervalSince($0.start) >= 60 }.sorted { $0.start > $1.start }
        }
    }
}

extension RecordingGap.Reason {
    var title: String {
        switch self {
        case .disconnected: "Sensor out of reach"
        case .bluetoothOff: "Bluetooth was off"
        case .appNotRunning: "Pulse was not running"
        case .sensorContactLost: "Sensor lost skin contact"
        case .noMeasurements: "Sensor sent nothing"
        case .userDisconnected: "You disconnected the sensor"
        }
    }
}

/// The current reading with its trace. Says plainly when there is no current reading.
struct LiveHeartRatePanel: View {
    @Environment(LiveMonitor.self) private var live
    @Environment(Router.self) private var router

    var body: some View {
        if let bpm = live.heartRate {
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(alignment: .firstTextBaseline) {
                    MetricText(value: bpm.rounded().formatted(), unit: "bpm", style: .largeTitle)
                    Spacer()
                    Text("Live").font(.subheadline.weight(.medium)).foregroundStyle(Palette.heart)
                }
                LiveTrace(readings: live.recent).frame(height: 56)
                Text("Last ten minutes").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .animation(.settle, value: bpm)
            .accessibilityElement(children: .combine)
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("No live reading").font(.headline).foregroundStyle(Palette.textPrimary)
                    Text(live.snapshot.statusText).font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Button("Sensor") { router.sheet = .device }.font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
            }
        }
    }
}

/// Draws up to ten minutes of readings. A pause of more than ten seconds breaks the line.
struct LiveTrace: View {
    let readings: [LiveMonitor.Reading]

    var body: some View {
        Canvas { context, size in
            guard let last = readings.last, readings.count > 1 else { return }
            let start = max(readings[0].date, last.date.addingTimeInterval(-600))
            let span = max(last.date.timeIntervalSince(start), 60)
            let values = readings.map(\.bpm)
            let low = (values.min() ?? 0) - 2, high = max((values.max() ?? 1) + 2, low + 12)
            var path = Path(), previous: Date?
            for reading in readings where reading.date >= start {
                let point = CGPoint(x: size.width * (1 - last.date.timeIntervalSince(reading.date) / span),
                                    y: size.height * (1 - (reading.bpm - low) / (high - low)))
                if let previous, reading.date.timeIntervalSince(previous) <= 10 { path.addLine(to: point) } else { path.move(to: point) }
                previous = reading.date
            }
            context.stroke(path, with: .color(Palette.heart), style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}
