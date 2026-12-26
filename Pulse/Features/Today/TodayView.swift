import PulseCore
import PulseMetrics
import SwiftUI

/// The day at a glance: how recovered you are, how you slept, how hard the day has been, and what to do about it.
struct TodayView: View {
    @State private var chosenDay: LocalDay?
    @Environment(HistoryStore.self) private var history
    @Environment(Preferences.self) private var preferences
    @Environment(Router.self) private var router
    @Environment(HealthController.self) private var health

    private var day: LocalDay { min(chosenDay ?? history.today, history.today) }
    private var isToday: Bool { day == history.today }
    private var summary: DailySummary? { history.summary(for: day) }

    /// Nothing has ever been recorded by a device, so scores cannot exist yet.
    private var needsSetup: Bool {
        history.isLoaded && !history.sources.values.contains { $0.kind != .manual && $0.kind != .derived }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                VStack(spacing: Space.xl) {
                    if isToday { greeting }
                    if needsSetup, isToday { SetupSection() } else { ScoresOverview(day: day, isCompact: preferences.isTodayCompact) }
                    if isToday { SensorRow() }
                }
                ForEach(preferences.todaySections.filter { !preferences.hiddenTodaySections.contains($0) }) { section($0) }
                Button("Arrange this screen") { router.sheet = .customizeToday }
                    .font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(maxWidth: .infinity))
                    .accessibilityIdentifier("today.customize")
            }
            .padding(.horizontal, Space.l).padding(.top, Space.s).padding(.bottom, Space.section)
        }
        .screenBackground()
        .navigationTitle("Today").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            AppToolbar()
            ToolbarItem(placement: .principal) {
                DateNavigator(day: Binding { day } set: { chosenDay = $0 == history.today ? nil : $0 },
                              today: history.today, earliest: history.firstDay)
            }
        }
        .refreshable { await health.sync() }
        .task(id: day) { await history.ensure(DayRange(endingAt: day, count: 30)) }
        .sensoryFeedback(.selection, trigger: day)
    }

    private var greeting: some View {
        let hour = Calendar.current.component(.hour, from: history.currentDate)
        let text = switch hour {
        case 4..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
        let name = history.profile.name.trimmingCharacters(in: .whitespaces)
        return Text(name.isEmpty ? text : "\(text), \(name)")
            .font(.title2.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func section(_ section: TodaySection) -> some View {
        switch section {
        case .recommendation: SuggestionSection(day: day)
        case .tonight: if isToday, isEvening { BedtimeSection() }
        case .contributors: ContributorsSection(day: day)
        case .vitals: PinnedSection(day: day, link: chosenDay)
        case .timeline: DayTimelineSection(day: day)
        case .training: TrainingSection(day: day, isSecondary: needsSetup)
        case .journal: JournalTodaySection(day: day)
        }
    }

    /// From five hours before the usual bedtime until four in the morning.
    private var isEvening: Bool {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: history.currentDate)
        let now = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let untilBed = (history.profile.typicalBedtimeMinutes - now + 1440) % 1440
        return untilBed <= 300 || now < 240
    }
}

// MARK: - Scores

/// Recovery leads; sleep and strain sit quietly below it, each on the same 0–100 scale.
private struct ScoresOverview: View {
    let day: LocalDay
    let isCompact: Bool
    @Environment(HistoryStore.self) private var history
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let summary = history.summary(for: day)
        let recovery = summary?.recovery ?? .unavailable(day == history.today ? .notYet : .noData)
        VStack(spacing: Space.xl) {
            NavigationLink(value: Route.metric(.recovery, day: linkDay)) {
                if isCompact || typeSize.isAccessibilitySize { compactRecovery(recovery) } else { gauge(recovery) }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("today.recovery")
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xl)) : AnyLayout(HStackLayout(alignment: .top, spacing: Space.xl))
            layout {
                sleepColumn(summary)
                strainColumn(summary)
            }
        }
    }

    private var linkDay: LocalDay? { day == history.today ? nil : day }

    private func gauge(_ recovery: Derived<RecoveryScore>) -> some View {
        MetricRing(value: recovery.value?.score, color: Palette.recovery,
                   reference: history.typicalRange(.recovery, before: day).map { $0.lower...$0.upper }, lineWidth: 16) {
            VStack(spacing: Space.xs) {
                Text("Recovery").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary)
                if let score = recovery.value {
                    Text(score.score.rounded().formatted()).font(.system(size: 68, weight: .semibold).width(.expanded).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary).contentTransition(.numericText())
                    Text(score.band.recoveryTitle).font(.subheadline).foregroundStyle(Palette.textPrimary)
                } else {
                    Text(headline(recovery.reason)).font(.title2.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    Text(detail(recovery.reason)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                        .multilineTextAlignment(.center).frame(maxWidth: 170)
                }
            }
        }
        .frame(maxWidth: 260)
        .frame(maxWidth: .infinity)
        .contentShape(.rect)
    }

    private func compactRecovery(_ recovery: Derived<RecoveryScore>) -> some View {
        ScoreLine(title: "Recovery", value: recovery.value?.score, color: Palette.recovery,
                  band: history.typicalRange(.recovery, before: day).map { $0.lower...$0.upper },
                  note: recovery.value?.band.recoveryTitle ?? headline(recovery.reason))
    }

    private func headline(_ reason: UnavailableReason?) -> String {
        switch reason {
        case .calibrating(let have, let need): "\(have) of \(need) nights"
        case .notYet: "Not ready yet"
        default: "No score"
        }
    }

    private func detail(_ reason: UnavailableReason?) -> String {
        switch reason {
        case .calibrating: "Learning what is normal for you"
        case .notYet: "It appears after your night is recorded"
        case .missingInputs: "No overnight heart data"
        case .insufficientCoverage: "Too little of the night was recorded"
        default: "Nothing was recorded"
        }
    }

    private func sleepColumn(_ summary: DailySummary?) -> some View {
        let sleep = summary?.sleep.value
        let about = summary?.valueSources[.sleepDuration] == .estimatedSleep ? "About " : ""
        let note = sleep.map { "\(about)\(MetricFormatter.duration(minutes: $0.asleepMinutes)) of \(MetricFormatter.duration(minutes: $0.needMinutes))" }
        return NavigationLink(value: Route.metric(.sleep, day: linkDay)) {
            ScoreLine(title: "Sleep", value: sleep?.score, color: Palette.sleep, band: nil, note: note ?? "Not recorded. Tap to add")
        }
        .buttonStyle(.plain).accessibilityIdentifier("today.sleep")
    }

    private func strainColumn(_ summary: DailySummary?) -> some View {
        let strain = summary?.strain
        let target = summary?.load.value.map { $0.targetLower...max($0.targetLower, $0.targetUpper) }
        let note = target.map { "Guide \(Int($0.lowerBound.rounded()))–\(Int($0.upperBound.rounded()))" } ?? "Learning your load"
        return NavigationLink(value: Route.metric(.strain, day: linkDay)) {
            ScoreLine(title: "Strain", value: strain?.value?.score, color: Palette.strain, band: target,
                      note: strain?.value == nil ? strain?.reason?.shortText ?? "No heart rate yet" : note)
        }
        .buttonStyle(.plain).accessibilityIdentifier("today.strain")
    }
}

/// Title, number, position on 0–100 with the reference band, one line of context.
private struct ScoreLine: View {
    let title: String
    let value: Double?
    let color: Color
    let band: ClosedRange<Double>?
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary)
            Text(value.map { $0.rounded().formatted() } ?? "–").font(.metric(.title)).contentTransition(.numericText())
                .foregroundStyle(value == nil ? Palette.textSecondary : Palette.textPrimary)
            ScoreTrack(value: value, color: color, band: band)
            Text(note).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A filled track with the guide range marked beneath it, the straight counterpart of the recovery gauge.
private struct ScoreTrack: View {
    let value: Double?
    let color: Color
    let band: ClosedRange<Double>?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .topLeading) {
                Capsule().fill(Palette.track).frame(height: 8)
                if let value { Capsule().fill(color).frame(width: max(8, width * min(max(value / 100, 0), 1)), height: 8) }
                if let band {
                    Capsule().fill(Palette.textPrimary.opacity(0.55))
                        .frame(width: max(4, width * (band.upperBound - band.lowerBound) / 100), height: 2)
                        .offset(x: width * band.lowerBound / 100, y: 12)
                }
            }
        }
        .frame(height: 14)
        .motionAware(value: value)
        .accessibilityHidden(true)
    }
}

// MARK: - Setup and sensor

/// Shown until something has been recorded: the shortest path to the first real numbers.
private struct SetupSection: View {
    @Environment(Router.self) private var router
    @Environment(HistoryStore.self) private var history
    @Environment(HealthController.self) private var health

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Start with one source").font(.headline).foregroundStyle(Palette.textPrimary)
                Text("Recovery needs about a week of nights. Heart rate, workouts and your journal work right away.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            PrimaryActionButton("Connect a heart rate sensor") { router.sheet = .device }
            HStack(spacing: Space.m) {
                if health.status == .off {
                    Button("Apple Health") { Task { await health.connect() } }.buttonStyle(SecondaryButtonStyle())
                }
                Button("Add last night") { router.sheet = .logSleep(history.today) }.buttonStyle(SecondaryButtonStyle())
            }
        }
        .card()
    }
}

private struct SensorRow: View {
    @Environment(LiveMonitor.self) private var live
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router

    private var device: WearableDevice? { live.snapshot.device ?? history.devices.max { ($0.lastConnectedAt ?? .distantPast) < ($1.lastConnectedAt ?? .distantPast) } }

    var body: some View {
        if let device {
            Button { router.sheet = .device } label: {
                HStack(spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(status(device)).font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: Space.s)
                    if let bpm = live.heartRate {
                        MetricText(value: bpm.rounded().formatted(), unit: "bpm", style: .title3).animation(.settle, value: bpm)
                    } else {
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                    }
                }
                .padding(.vertical, Space.m)
                .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("today.sensor")
        }
    }

    private func status(_ device: WearableDevice) -> String {
        var text = live.snapshot.statusText
        if live.heartRate == nil, let last = device.lastMeasurementAt {
            text += ", last reading \(last.formatted(.relative(presentation: .named)))"
        }
        if let battery = device.batteryPercent { text += ", battery \(battery)%" }
        return text
    }
}

// MARK: - Sections

private struct SuggestionSection: View {
    let day: LocalDay
    @Environment(HistoryStore.self) private var history
    @State private var explained: Recommendation?

    var body: some View {
        // The section on contributors already explains the score.
        let items = Coach.recommendations(history: history, day: day).filter { $0.kind != .recoveryExplanation }
        if let first = items.first {
            VStack(alignment: .leading, spacing: Space.l) {
                SectionHeader(day == history.today ? "Suggestion for today" : "Suggestion on this day")
                InsightCard(title: first.title, message: first.body, symbol: first.kind.symbol, tint: first.kind.tint) { explained = first }
                ForEach(items.dropFirst().prefix(2)) { item in
                    Button { explained = item } label: {
                        HStack {
                            Text(item.title).font(.subheadline).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                            Spacer(minLength: Space.m)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityHint("Explains this suggestion")
                }
            }
            .sheet(item: $explained) { WhySheet(recommendation: $0) }
        }
    }
}

private struct ContributorsSection: View {
    let day: LocalDay
    @Environment(HistoryStore.self) private var history

    var body: some View {
        if let score = history.summary(for: day)?.recovery.value, !score.contributions.isEmpty {
            let top = Array(score.contributions.sorted { abs($0.points) > abs($1.points) }.prefix(3))
            ContributionsSection(title: "What shaped your recovery", subtitle: "Points compared with your normal", contributions: top, day: day)
        }
    }
}

private struct PinnedSection: View {
    let day: LocalDay
    let link: LocalDay?
    @Environment(HistoryStore.self) private var history
    @Environment(Preferences.self) private var preferences

    var body: some View {
        let summary = history.summary(for: day)
        // A pinned metric nothing has ever recorded would only be a permanent dash.
        let metrics = preferences.pinnedMetrics.filter { metric in history.summaries.values.contains { $0.values[metric] != nil } }
        if !metrics.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                SectionHeader("Your metrics")
                VStack(spacing: 0) {
                    ForEach(metrics) { metric in
                        NavigationLink(value: Route.metric(metric, day: link)) {
                            MetricSummary(metric: metric, value: summary?.values[metric],
                                          baseline: summary?.baselines[metric] ?? (metric.isScore ? history.typicalRange(metric, before: day) : nil),
                                          trend: history.trend(metric, endingAt: day),
                                          unavailableText: day == history.today ? "Nothing yet today" : "Not recorded")
                        }
                        .buttonStyle(.plain)
                        if metric != metrics.last { Divider().overlay(Palette.hairline) }
                    }
                }
            }
        }
    }
}

private struct DayTimelineSection: View {
    let day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @State private var blocks: [DailyTimeline.Block] = []
    @State private var heartRate: [ChartPoint] = []

    var body: some View {
        Group {
            if !blocks.isEmpty || !heartRate.isEmpty {
                VStack(alignment: .leading, spacing: Space.l) {
                    SectionHeader("Through the day", subtitle: "Heart rate, sleep and workouts")
                    NavigationLink(value: Route.metric(.heartRate, day: day == history.today ? nil : day)) {
                        DailyTimeline(interval: history.timeline.interval(for: day), blocks: blocks, heartRate: heartRate,
                                      now: day == history.today ? history.currentDate : nil)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .task(id: "\(day)-\(history.revision)") { await load() }
    }

    private func load() async {
        guard let database = services?.database else { return }
        let interval = history.timeline.interval(for: day), priority = history.priority
        let nights = DateInterval(start: interval.start, end: history.timeline.interval(for: day + 1).end)
        async let sleep = database.sleepSessions(endingIn: nights, priority: priority)
        async let workouts = database.workouts(in: interval)
        async let gaps = database.gaps(in: interval)
        async let buckets = database.heartRateBuckets(in: interval, bucket: 300, priority: priority)
        var found: [DailyTimeline.Block] = []
        found += ((try? await sleep) ?? []).filter { $0.start < interval.end }.map {
            .init(id: $0.id.uuidString, kind: .sleep, start: $0.start, end: $0.end, label: $0.isNap ? "Nap" : "Sleep")
        }
        found += ((try? await workouts) ?? []).map {
            .init(id: $0.id.uuidString, kind: .workout, start: $0.start, end: $0.end, label: $0.displayTitle)
        }
        found += ((try? await gaps) ?? []).filter { $0.end.timeIntervalSince($0.start) > 900 }.map {
            .init(id: $0.id.uuidString, kind: .gap, start: $0.start, end: $0.end, label: "No recording")
        }
        let points = ((try? await buckets) ?? []).map { ChartPoint(date: $0.start.addingTimeInterval(150), value: $0.average) }
        guard !Task.isCancelled else { return }
        blocks = found
        heartRate = ChartPoint.segmented(points, maximumGap: 1200)
    }
}

private struct TrainingSection: View {
    let day: LocalDay
    let isSecondary: Bool
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router
    @Environment(WorkoutController.self) private var controller
    @Environment(\.services) private var services
    @State private var workouts: [Workout] = []
    @State private var trainedDays = 0

    private var isToday: Bool { day == history.today }

    var body: some View {
        Group {
            if isToday || !workouts.isEmpty {
                VStack(alignment: .leading, spacing: Space.s) {
                    SectionHeader("Training", subtitle: target)
                    VStack(spacing: 0) {
                        ForEach(workouts) { workout in
                            NavigationLink(value: Route.workout(workout.id)) { WorkoutLine(workout: workout) }.buttonStyle(.plain)
                            if workout.id != workouts.last?.id { Divider().overlay(Palette.hairline) }
                        }
                    }
                    if isToday, !controller.isActive {
                        // The setup card already holds the primary action of an empty screen.
                        Group {
                            if isSecondary {
                                Button("Start a workout") { router.sheet = .startWorkout }.buttonStyle(SecondaryButtonStyle())
                            } else {
                                PrimaryActionButton("Start a workout") { router.sheet = .startWorkout }
                            }
                        }
                        .padding(.top, Space.s).accessibilityIdentifier("today.startWorkout")
                    }
                    if isToday, history.profile.weeklyTrainingDays > 0 {
                        Text("\(trainedDays) of \(history.profile.weeklyTrainingDays) training days this week")
                            .font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                }
            }
        }
        .task(id: "\(day)-\(history.revision)") {
            let week = (try? await services?.database.countedWorkouts(in: history.timeline.interval(for: DayRange(day.startOfWeek, day)))) ?? []
            trainedDays = Set(week.map { history.timeline.day(for: $0.start) }).count
            workouts = week.filter { history.timeline.day(for: $0.start) == day }.sorted { $0.start < $1.start }
        }
    }

    private var target: String? {
        guard isToday, let summary = history.summary(for: day), let load = summary.load.value else { return nil }
        return load.guide(strain: summary.strain.value?.score)
    }
}

nonisolated extension TrainingLoad {
    /// Without a measured strain nobody knows what is left, so only the range is named.
    func guide(strain: Double?) -> String {
        guard let strain else { return "Today's guide is a strain of \(Int(targetLower.rounded())) to \(Int(targetUpper.rounded()))" }
        if strain > targetUpper { return "You are past today's guide. Easy movement is enough." }
        if strain >= targetLower { return "You have reached today's guide" }
        return "About \(Int((targetLower - strain).rounded(.up))) more strain reaches today's guide"
    }
}
