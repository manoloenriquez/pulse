import PulseCore
import PulseMetrics
import SwiftUI

struct SleepDetailView: View {
    @Binding var day: LocalDay
    @State private var trendMetric: MetricID
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter
    @State private var sessions: [SleepSession] = []
    @State private var overnight: [ChartPoint] = []
    @State private var editor: SleepEditorTarget?

    init(day: Binding<LocalDay>, focus: MetricID = .sleep) {
        _day = day
        _trendMetric = State(initialValue: focus == .sleep || focus == .napMinutes ? .sleepDuration : focus)
    }

    private var main: SleepSession? { sessions.mainNight }
    private var naps: [SleepSession] { sessions.filter(\.isNap) }

    var body: some View {
        let summary = history.summary(for: day)
        let sleep = summary?.sleep ?? .unavailable(day == history.today ? .notYet : .noData)
        DetailScreen(title: "Sleep", day: $day) {
            if let night = sleep.value { hero(night, isEstimated: summary?.valueSources[.sleepDuration] == .estimatedSleep) } else { missing(sleep.reason) }
            if let main { stages(main) }
            if let night = sleep.value { numbers(night, summary) }
            if !overnight.isEmpty { overnightSection(summary) }
            trend(summary)
            if day == history.today { BedtimeSection() }
            napSection
            NextStepsSection(metrics: [.sleep, .sleepDebt, .sleepDuration], day: day)
            MethodSection(metric: .sleep, provenance: sleep.provenance)
        }
        .toolbar {
            if let main {
                ToolbarItem(placement: .primaryAction) { Button("Edit") { editor = .edit(main) }.accessibilityIdentifier("sleep.edit") }
            }
        }
        .sheet(item: $editor) { SleepEditorView(day: day, target: $0) }
        .task(id: "\(day)-\(history.revision)") { await load() }
    }

    // MARK: - Sections

    private func hero(_ night: SleepSummary, isEstimated: Bool) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            MetricText(value: MetricFormatter.duration(minutes: night.asleepMinutes), style: .largeTitle)
            GeometryReader { proxy in
                Capsule().fill(Palette.track).overlay(alignment: .leading) {
                    Capsule().fill(Palette.sleep).frame(width: max(8, proxy.size.width * night.sufficiency))
                }
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text("\(Int((night.sufficiency * 100).rounded()))% of the \(MetricFormatter.duration(minutes: night.needMinutes)) you needed")
                .font(.subheadline).foregroundStyle(Palette.textPrimary)
            Text(meaning(night, isEstimated: isEstimated)).font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("metric.headline")
    }

    private func meaning(_ night: SleepSummary, isEstimated: Bool) -> String {
        let origin = isEstimated ? "Estimated from your heart rate. " : night.origin == .manual ? "Based on the times you entered. " : ""
        if night.sufficiency >= 0.97 { return origin + "You covered what you needed." }
        let short = MetricFormatter.duration(minutes: night.needMinutes - night.asleepMinutes)
        return origin + "You were \(short) short. Your need includes recent sleep debt and yesterday's strain."
    }

    @ViewBuilder private func missing(_ reason: UnavailableReason?) -> some View {
        EmptyState(symbol: "moon", title: "No sleep recorded",
                   message: reason == .notYet ? "Nothing has arrived for last night yet. If a sensor recorded your heart rate all night, Pulse estimates your sleep once you are up. You can also add it yourself."
                       : "No source recorded this night. You can add it yourself.",
                   actionTitle: "Add sleep") { editor = .add }
    }

    private func stages(_ session: SleepSession) -> some View {
        DetailSection(title: "The night") {
            VStack(alignment: .leading, spacing: Space.m) {
                SleepTimeline(session: session)
                Text(sourceLine(session)).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func sourceLine(_ session: SleepSession) -> String {
        if session.isEstimated {
            return "Pulse estimated this night from your heart rate because no source has recorded your sleep. Lying still can count as sleep, so correct the times if they are off."
        }
        let source = session.origin == .manual ? "Entered by you" : "Recorded by \(history.sourceName(session.sourceID))"
        return session.hasStages ? "\(source). Stages from wearables are estimates." : "\(source). It did not record sleep stages."
    }

    private func numbers(_ night: SleepSummary, _ summary: DailySummary?) -> some View {
        VStack(spacing: 0) {
            line("Bedtime", LocalClock.text(minutes: night.bedtimeLocalMinutes))
            line("Woke up", LocalClock.text(minutes: night.wakeLocalMinutes))
            if let inBed = night.inBedMinutes { line("Time in bed", MetricFormatter.duration(minutes: inBed)) }
            if let efficiency = night.efficiency { line("Efficiency", "\(Int((efficiency * 100).rounded()))%", "Share of time in bed asleep") }
            if let awake = night.awakeMinutes { line("Awake", MetricFormatter.duration(minutes: awake)) }
            if let consistency = night.consistency { line("Consistency", "\(Int(consistency.rounded()))%", "Regularity over 14 nights") }
            line("Sleep debt", MetricFormatter.duration(minutes: night.debtMinutes), "Last 14 nights, older ones count less", isLast: true)
        }
    }

    private func line(_ name: String, _ value: String, _ note: String? = nil, isLast: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.body).foregroundStyle(Palette.textPrimary)
                    if let note { Text(note).font(.footnote).foregroundStyle(Palette.textSecondary) }
                }
                Spacer(minLength: Space.m)
                Text(value).font(.metric(.body)).foregroundStyle(Palette.textPrimary)
            }
            .padding(.vertical, Space.m)
            if !isLast { Divider().overlay(Palette.hairline) }
        }
        .accessibilityElement(children: .combine)
    }

    private func overnightSection(_ summary: DailySummary?) -> some View {
        DetailSection(title: "Overnight heart rate") {
            VStack(alignment: .leading, spacing: Space.l) {
                InteractiveTimeSeriesChart(points: overnight, color: Palette.heart, height: 150,
                                           format: { "\(Int($0.rounded())) bpm" }, dateFormat: .dateTime.hour().minute(),
                                           caption: "Lowest five minutes",
                                           summaryValue: overnight.map(\.value).min().map { "\(Int($0.rounded())) bpm" } ?? "–")
                VStack(spacing: 0) {
                    ForEach([MetricID.restingHeartRate, .hrvRMSSD, .hrvSDNN, .respiratoryRate, .wristTemperature], id: \.self) { metric in
                        if let value = summary?.values[metric] {
                            NavigationLink(value: Route.metric(metric, day: day)) {
                                MetricSummary(metric: metric, value: value, baseline: summary?.baselines[metric], trend: history.trend(metric, endingAt: day))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func trend(_ summary: DailySummary?) -> some View {
        DetailSection(title: "Trend") {
            VStack(alignment: .leading, spacing: Space.m) {
                // A menu picker of its own is too low to tap comfortably.
                Menu {
                    Picker("Measure", selection: $trendMetric) {
                        ForEach([MetricID.sleepDuration, .sleep, .sleepDebt, .sleepConsistency, .sleepEfficiency], id: \.self) { Text(title($0)).tag($0) }
                    }
                } label: {
                    HStack(spacing: Space.xs) {
                        Text(title(trendMetric))
                        Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                    }
                    .foregroundStyle(Palette.sleep).frame(minHeight: 44).contentShape(.rect)
                }
                .accessibilityLabel("Measure, \(title(trendMetric))")
                MetricChartSection(metric: trendMetric, day: day, baseline: summary?.baselines[trendMetric]).id(trendMetric)
            }
        }
    }

    private func title(_ metric: MetricID) -> String { metric == .sleep ? "Sleep score" : metric.title }

    private var napSection: some View {
        DetailSection(title: "Naps") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(naps) { nap in
                    Button { editor = .edit(nap) } label: {
                        HStack {
                            Text("\(nap.start.formatted(date: .omitted, time: .shortened)) to \(nap.end.formatted(date: .omitted, time: .shortened))")
                            Spacer()
                            Text(MetricFormatter.duration(minutes: (nap.asleepDuration ?? 0) / 60)).font(.metric(.subheadline))
                        }
                        .foregroundStyle(Palette.textPrimary).frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if naps.isEmpty {
                    Text("None on this day. A nap lowers sleep debt and adds some energy.").font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                Button("Add a nap") { editor = .addNap }.font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
            }
        }
    }

    private func load() async {
        guard let services else { return }
        let interval = history.timeline.interval(for: day)
        sessions = (try? await services.database.sleepSessions(endingIn: interval, priority: history.priority)) ?? []
        guard let main else { return overnight = [] }
        let minutes = (try? await services.database.heartRateMinutes(in: main.interval, priority: history.priority, singleSource: true)) ?? []
        let groups = Dictionary(grouping: minutes) { Int($0.start.timeIntervalSince(main.start) / 300) }
        overnight = ChartPoint.segmented(groups.keys.sorted().compactMap { key in
            guard let group = groups[key], !group.isEmpty else { return nil }
            return ChartPoint(date: main.start.addingTimeInterval(Double(key) * 300 + 150),
                              value: group.reduce(0) { $0 + $1.average } / Double(group.count))
        }, maximumGap: 1200)
    }
}

/// Works back from a wake time to a bedtime, showing every part of the sum.
struct BedtimeSection: View {
    @Environment(HistoryStore.self) private var history
    @State private var wake: Date?

    private var plan: (wake: Date, bed: Date, need: Double)? {
        let tomorrow = history.today + 1
        let zone = history.timeline.timeZone(at: history.currentDate)
        let time = wake ?? Self.date(on: tomorrow, minutes: history.profile.typicalWakeMinutes, in: zone)
        guard let need = SleepPlanner.need(on: tomorrow, goalMinutes: history.profile.sleepGoalMinutes, history: history.recent),
              let bed = SleepPlanner.suggestedBedtime(wakeTime: time, needMinutes: need, history: history.recent) else { return nil }
        return (time, bed, need)
    }

    static func date(on day: LocalDay, minutes: Int, in zone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let start = day.start(in: zone)
        return calendar.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: start) ?? start.addingTimeInterval(Double(minutes) * 60)
    }

    var body: some View {
        if let plan {
            DetailSection(title: "Tonight") {
                VStack(alignment: .leading, spacing: Space.l) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            Text("Be in bed by").font(.subheadline).foregroundStyle(Palette.textSecondary)
                            Text(plan.bed, format: .dateTime.hour().minute()).font(.metric(.title)).foregroundStyle(Palette.textPrimary)
                                .contentTransition(.numericText())
                        }
                        .accessibilityElement(children: .combine)
                        Spacer()
                        VStack(alignment: .trailing, spacing: Space.xs) {
                            Text("To wake at").font(.subheadline).foregroundStyle(Palette.textSecondary)
                            DatePicker("Wake time", selection: Binding { plan.wake } set: { wake = $0 }, displayedComponents: .hourAndMinute)
                                .labelsHidden()
                        }
                    }
                    Text(explanation(plan)).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                .card()
                .motionAware(value: plan.bed)
            }
        }
    }

    private func explanation(_ plan: (wake: Date, bed: Date, need: Double)) -> String {
        let goal = history.profile.sleepGoalMinutes
        let extra = plan.need - goal
        let buffer = plan.wake.timeIntervalSince(plan.bed) / 60 - plan.need
        var text = "\(MetricFormatter.duration(minutes: goal)) goal"
        if extra >= 1 { text += ", plus \(MetricFormatter.duration(minutes: extra)) for recent debt and today's strain" }
        return text + ", plus \(MetricFormatter.duration(minutes: buffer)) for falling asleep and waking in the night."
    }
}
