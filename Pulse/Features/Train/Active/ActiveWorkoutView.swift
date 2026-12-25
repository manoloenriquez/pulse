import PulseCore
import PulseServices
import SwiftUI

/// The running workout, full screen.
struct ActiveWorkoutView: View {
    @Environment(WorkoutController.self) private var workouts
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var review: WorkoutController.Draft?
    @State private var asksToDiscard = false
    @State private var isRenaming = false
    @State private var name = ""
    @State private var failed = false
    /// Keeps the empty state from flashing by while the screen closes.
    @State private var isClosing = false

    var body: some View {
        Group {
            if let session = workouts.session {
                running(session)
            } else if let unfinished = workouts.unfinished {
                UnfinishedWorkoutView(session: unfinished, review: { review = workouts.draftFromUnfinished() }, discard: discard)
            } else if workouts.isUnreadable {
                UnreadableWorkoutView(discard: discard)
            } else if !isClosing {
                VStack {
                    EmptyState(symbol: "figure.run", title: "No workout is running", message: "Start one from the Train tab.", actionTitle: "Close") { dismiss() }
                }
                .padding(Space.xl)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .onChange(of: workouts.endedElsewhere) { showEndedElsewhere() }
        .sheet(item: $review, onDismiss: showEndedElsewhere) { draft in
            WorkoutReviewView(draft: draft, onSaving: { isClosing = $0 }, onSaved: saved, onDiscard: discard)
        }
        .confirmationDialog("Discard this workout?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Discard workout", role: .destructive, action: discard)
        } message: { Text("Time, route and sets are deleted. Heart rate stays in your day.") }
        .alert("Name", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Save") { workouts.rename(name) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("The workout could not be removed", isPresented: $failed) { Button("OK") {} } message: { Text("It is still running. Try again.") }
        .sensoryFeedback(.success, trigger: workouts.restsFinished)
        .sensoryFeedback(.impact(weight: .medium), trigger: workouts.session?.phase)
        .sensoryFeedback(.impact(weight: .medium), trigger: workouts.session?.strength.completedSetCount) { old, new in (new ?? 0) > (old ?? 0) }
        .onChange(of: keepsAwake, initial: true) { _, awake in UIApplication.shared.isIdleTimerDisabled = awake }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #if DEBUG
        .task { if TrainStage.showsReview { review = workouts.makeDraft() } }
        #endif
    }

    /// Only while someone is looking at a workout that is running.
    private var keepsAwake: Bool { scenePhase == .active && workouts.session?.isRunning == true }

    private func running(_ session: WorkoutSession) -> some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        if workouts.isSaveFailing {
                            Label("This workout cannot be saved to your iPhone right now. Check your free storage and keep Pulse open.", systemImage: "exclamationmark.triangle")
                                .font(.subheadline).foregroundStyle(Palette.caution)
                        }
                        layout(session)
                    }
                    .padding(.horizontal, Space.l).padding(.top, Space.m).padding(.bottom, Space.xl)
                }
                .scrollDismissesKeyboard(.interactively)
                // The set to do stays in the middle, also when the rest bar comes and goes.
                .onChange(of: [session.strength.nextSetID?.uuidString, session.rest?.start.description], initial: true) {
                    guard let next = session.strength.nextSetID, session.strength.completedSetCount > 0 else { return }
                    if reduceMotion { proxy.scrollTo(next, anchor: .center) } else { withAnimation(.settle) { proxy.scrollTo(next, anchor: .center) } }
                }
            }
            .screenBackground()
            .safeAreaInset(edge: .top, spacing: 0) {
                // Time and heart rate stay in sight however long the list of sets is.
                if session.activity == .strength { StrengthStatusLine(session: session, zones: workouts.zones) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ActiveControls(session: session, finish: { review = workouts.makeDraft() }, discard: { asksToDiscard = true })
            }
            .navigationTitle(session.displayTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Minimise", systemImage: "chevron.down") { dismiss() }.accessibilityIdentifier("active.minimize")
                }
                if let exercise = currentExercise(session) {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text(exercise).font(.headline).foregroundStyle(Palette.textPrimary)
                            Text(session.displayTitle).font(.caption).foregroundStyle(Palette.textSecondary)
                        }
                        .lineLimit(1)
                        .accessibilityElement(children: .combine)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Options", systemImage: "ellipsis") {
                        Button("Rename", systemImage: "pencil") { name = session.title ?? ""; isRenaming = true }
                        Button("Discard workout", systemImage: "trash", role: .destructive) { asksToDiscard = true }
                    }
                }
                KeyboardDoneToolbar()
            }
        }
    }

    private func currentExercise(_ session: WorkoutSession) -> String? {
        let log = session.strength
        return log.nextSetID.flatMap(log.item(containing:)).map { workouts.reference.name($0.exerciseID) }
    }

    @ViewBuilder private func layout(_ session: WorkoutSession) -> some View {
        if session.activity == .strength {
            StrengthWorkoutLayout(session: session)
        } else if session.activity.profile.isDownhill {
            SnowWorkoutLayout(session: session)
        } else if session.activity.supportsRoute {
            RouteWorkoutLayout(session: session)
        } else {
            TimedWorkoutLayout(session: session)
        }
    }

    private func saved(_ id: UUID) {
        isClosing = true
        review = nil
        dismiss()
        router.tab = .train
        router.paths[.train] = [.workout(id)]
    }

    /// Ended on the watch. While a review is open, its changes come first.
    private func showEndedElsewhere() {
        if let id = workouts.endedElsewhere, review == nil, !isClosing { saved(id) }
    }

    private func discard() {
        isClosing = true
        Task {
            do {
                try await workouts.discard(review?.id)
                review = nil
                dismiss()
            } catch {
                isClosing = false
                failed = true
            }
        }
    }
}

// MARK: - Layouts

/// Distance first, then time, pace and heart rate, then where you are.
private struct RouteWorkoutLayout: View {
    let session: WorkoutSession
    @Environment(WorkoutController.self) private var workouts
    @Environment(\.metricFormatter) private var formatter

    /// Without positions there is no distance to lead with.
    private var hasRoute: Bool { workouts.locationStatus != .denied && workouts.locationStatus != .approximate || session.track.distance > 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            if hasRoute {
                let distance = formatter.distance(session.track.distance)
                HeroNumber(value: distance.value, unit: distance.unit).accessibilityLabel("Distance").padding(.bottom, -Space.s)
                MetricGrid {
                    WorkoutClock(session: session) { LabeledMetric("Time", value: $0, style: .title) }
                    pace
                }
            } else {
                WorkoutClock(session: session) { HeroNumber(value: $0) }
            }
            LiveHeartRateView(zones: workouts.zones, style: .title)
            LocationHint(session: session)
            LiveMap()
            MetricGrid {
                LoadMetric(load: workouts.load)
                LabeledMetric("Climb", session.track.hasAltitude ? formatter.elevation(session.track.elevationGain) : .init(value: "–", unit: ""))
                if let rate = session.activity.profile.rate { LabeledMetric(rate.averageTitle, average) }
                if session.activity.profile.metrics.contains(.elevationLoss) {
                    LabeledMetric("Descent", session.track.hasAltitude ? formatter.elevation(session.track.elevationLoss) : .init(value: "–", unit: ""))
                }
            }
            if !workouts.splits.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    SectionHeader("Splits")
                    SplitTable(splits: workouts.splits.reversed(), activity: session.activity)
                }
            }
        }
    }

    private var pace: some View {
        TimelineView(.periodic(from: session.start, by: 5)) { context in
            let recent = session.isRunning ? session.track.recentPace(at: session.activeTime(at: context.date)) : nil
            LabeledMetric((session.activity.profile.rate ?? .speed).title, recent.map { formatter.rate(secondsPerMeter: $0, for: session.activity) } ?? .init(value: "–", unit: ""), style: .title)
        }
    }

    private var average: MetricFormatter.Output {
        guard let last = session.track.samples.last, last.distance > 50 else { return .init(value: "–", unit: "") }
        return formatter.rate(secondsPerMeter: last.activeTime / last.distance, for: session.activity)
    }
}

private struct LocationHint: View {
    let session: WorkoutSession
    @Environment(WorkoutController.self) private var workouts

    var body: some View {
        if let line { Label(line, systemImage: "location.slash").font(.subheadline).foregroundStyle(Palette.textSecondary) }
    }

    private var line: String? {
        switch workouts.locationStatus {
        case .denied: "Location is off for Pulse, so only time and heart rate are recorded. You can change this in Settings."
        case .approximate: "Precise location is off, so distance and route are not recorded. You can change this in Settings."
        case .unavailable: "Positions are not available right now. Time and heart rate continue."
        case .searching: session.track.samples.isEmpty ? "Finding your position. Distance starts once it is precise." : "Weak signal. Distance continues when it is back."
        case .off, .tracking: nil
        }
    }
}

private struct LiveMap: View {
    @Environment(WorkoutController.self) private var workouts

    var body: some View {
        if !workouts.mapSegments.isEmpty {
            RouteMap(segments: workouts.mapSegments, isLive: true).equatable()
                .frame(height: 210).clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
        }
    }
}

/// Metres down first. The way up is counted apart, so a lift never looks like skiing.
private struct SnowWorkoutLayout: View {
    let session: WorkoutSession
    @Environment(WorkoutController.self) private var workouts
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        let snow = workouts.snow
        VStack(alignment: .leading, spacing: Space.xl) {
            if let snow, !snow.runs.isEmpty {
                let descent = formatter.elevation(snow.descent)
                VStack(alignment: .leading, spacing: 0) {
                    HeroNumber(value: descent.value, unit: descent.unit).accessibilityLabel("Descent")
                    Text(moment(snow)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                MetricGrid {
                    LabeledMetric("Runs", value: "\(snow.runs.count)", style: .title)
                    WorkoutClock(session: session) { LabeledMetric("Time", value: $0, style: .title) }
                    LabeledMetric("Top speed", snow.maximumSpeed.map(formatter.speed) ?? .init(value: "–", unit: ""), style: .title)
                    LabeledMetric("Downhill", formatter.distance(snow.distance), style: .title)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    WorkoutClock(session: session) { HeroNumber(value: $0) }
                    Text(snow?.moment == .onLift ? "On the lift" : "Your first run is counted once you are 25 metres down.").font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            LiveHeartRateView(zones: workouts.zones, style: .title)
            LocationHint(session: session)
            LiveMap()
            MetricGrid {
                LoadMetric(load: workouts.load)
                if let snow, snow.liftTime > 0 { LabeledMetric("Time on lifts", value: MetricFormatter.clock(snow.liftTime)) }
            }
            if let runs = snow?.runs, !runs.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    SectionHeader("Runs")
                    RunTable(runs: runs.reversed())
                }
            }
        }
    }

    private func moment(_ snow: SnowAnalysis) -> String {
        switch snow.moment {
        case .descending: "Down on run \(snow.runs.count)"
        case .onLift: "Down so far, on the lift"
        case .between: "Down so far"
        }
    }
}

/// Time first, for everything that happens in one place.
private struct TimedWorkoutLayout: View {
    let session: WorkoutSession
    @Environment(WorkoutController.self) private var workouts

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxl) {
            WorkoutClock(session: session) { HeroNumber(value: $0).accessibilityLabel("Active time") }
            LiveHeartRateView(zones: workouts.zones)
            LiveHeartRateTrace()
            LoadMetric(load: workouts.load)
            if let load = workouts.load, load.zoneSeconds.contains(where: { $0 >= 1 }) {
                VStack(alignment: .leading, spacing: Space.m) {
                    SectionHeader("Time in zones")
                    HeartRateZoneChart(zoneSeconds: load.zoneSeconds, zones: workouts.zones)
                }
            }
        }
    }
}

/// The set to do now is the screen; time and heart rate stay small above it.
private struct StrengthWorkoutLayout: View {
    let session: WorkoutSession
    @Environment(WorkoutController.self) private var workouts
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            if session.strength.isEmpty {
                EmptyState(symbol: "dumbbell", title: "Add your first exercise", message: "Pulse fills in what you lifted last time, so a set takes one tap.")
            } else {
                SetProgress(done: session.strength.completedSetCount, total: session.strength.setCount, volume: session.strength.volumeKilograms)
            }
            StrengthLogEditor(log: session.strength, reference: workouts.reference, edit: workouts.editStrength,
                              onComplete: workouts.completeSet, onReopen: workouts.reopenSet,
                              onAdd: { ids in Task { await workouts.addExercises(ids) } },
                              onReplace: { item, id in Task { await workouts.replaceExercise(item, with: id) } })
            LoadMetric(load: workouts.load)
        }
    }
}

private struct StrengthStatusLine: View {
    let session: WorkoutSession
    let zones: HeartRateZones?
    @Environment(LiveMonitor.self) private var live

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            WorkoutClock(session: session) { LabeledMetric("Time", value: $0, style: .title) }
            VStack(alignment: .leading, spacing: 3) {
                Text(caption).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
                MetricText(value: live.heartRate.map { "\(Int($0.rounded()))" } ?? "–", unit: "bpm", style: .title)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.s)
        .background { Palette.background.overlay(alignment: .bottom) { RowDivider() } }
    }

    private var caption: String {
        guard let rate = live.heartRate else {
            return live.latest.map { "Last reading \($0.date.formatted(date: .omitted, time: .shortened))" } ?? "Heart rate"
        }
        return zones?.zone(for: rate).map { "Heart rate, zone \($0)" } ?? "Heart rate"
    }
}

private struct SetProgress: View {
    let done: Int
    let total: Int
    let volume: Double
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            GeometryReader { proxy in
                Capsule().fill(Palette.track).overlay(alignment: .leading) {
                    Capsule().fill(Palette.recovery).frame(width: proxy.size.width * (total > 0 ? Double(done) / Double(total) : 0))
                }
            }
            .frame(height: 5).motionAware(value: done)
            HStack {
                Text("\(done) of \(total) sets")
                Spacer()
                Text(formatter.format(volume, for: .strengthVolume).joined + " lifted")
            }
            .font(.footnote.monospacedDigit()).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Strain so far. Says what is missing instead of showing zero.
struct LoadMetric: View {
    let load: StrainScore?
    var body: some View {
        LabeledMetric("Strain, estimated", value: load.map { "\(Int($0.score.rounded()))" } ?? "–", unit: load == nil ? "" : "of 100")
    }
}

// MARK: - Controls

/// Pinned at the bottom, within reach of a thumb.
private struct ActiveControls: View {
    let session: WorkoutSession
    let finish: () -> Void
    let discard: () -> Void
    @Environment(WorkoutController.self) private var workouts

    var body: some View {
        VStack(spacing: Space.m) {
            if let rest = session.rest { RestBar(rest: rest, notifier: workouts.restNotifier) }
            if session.isPaused {
                HStack {
                    Text("Paused").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.energy)
                    Spacer()
                    Button("Discard", role: .destructive, action: discard).font(.subheadline.weight(.medium))
                        .buttonStyle(TextActionStyle(color: Palette.caution, alignment: .trailing)).accessibilityIdentifier("active.discard")
                }
            }
            HStack(spacing: Space.m) {
                if session.activity == .strength, session.isRunning {
                    // Completing a set is the main action here, so both controls stay quiet.
                    control("Pause", symbol: "pause.fill", id: "active.pause", action: workouts.pause).buttonStyle(SecondaryControlStyle())
                    control("Finish", symbol: "flag.checkered", id: "active.finish", action: finish).buttonStyle(SecondaryControlStyle())
                } else {
                    if session.isPaused {
                        control("Resume", symbol: "play.fill", id: "active.resume", action: workouts.resume).buttonStyle(PrimaryButtonStyle())
                    } else {
                        control("Pause", symbol: "pause.fill", id: "active.pause", action: workouts.pause).buttonStyle(PrimaryButtonStyle())
                    }
                    control("Finish", symbol: "flag.checkered", id: "active.finish", action: finish).buttonStyle(SecondaryControlStyle())
                }
            }
        }
        .bottomBar()
        .motionAware(value: session.phase)
        .motionAware(value: session.rest)
    }

    private func control(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 64)
        }
        .accessibilityIdentifier(id)
    }
}

private struct SecondaryControlStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Palette.textPrimary)
            .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Counts down on its own. While it runs it is the largest number on the strength screen.
private struct RestBar: View {
    let rest: RestTimer
    let notifier: RestNotifier
    @Environment(WorkoutController.self) private var workouts
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: Space.s) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.s))
            layout {
                TimelineView(.periodic(from: rest.start, by: 1)) { context in
                    // Rounded up, so it starts at the full rest and ends on 0:01.
                    Text(MetricFormatter.clock(rest.remaining(at: context.date).rounded(.up))).font(.metric(.largeTitle)).foregroundStyle(Palette.textPrimary)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .accessibilityLabel("Rest")
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                HStack(spacing: Space.s) {
                    adjust("−15", label: "15 seconds less", by: -15)
                    adjust("+15", label: "15 seconds more", by: 15)
                    Button("Skip") { workouts.skipRest() }.modifier(RestButton()).accessibilityIdentifier("rest.skip")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ProgressView(timerInterval: rest.start...max(rest.end, rest.start), countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                .tint(Palette.strain).accessibilityHidden(true)
            if notifier.canAsk { question }
        }
    }

    private var question: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: Space.l))
        return layout {
            Text("Get an alert when rest ends?").font(.footnote).foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: Space.l) {
                Button("Not now") { notifier.decline() }.buttonStyle(TextActionStyle(color: Palette.textSecondary))
                Button("Turn on") { Task { await notifier.ask(); workouts.adjustRest(by: 0) } }.buttonStyle(TextActionStyle())
            }
        }
        .font(.footnote.weight(.semibold))
    }

    private func adjust(_ title: String, label: String, by seconds: TimeInterval) -> some View {
        Button(title) { workouts.adjustRest(by: seconds) }.modifier(RestButton()).accessibilityLabel(label)
    }

    private struct RestButton: ViewModifier {
        func body(content: Content) -> some View {
            content.font(.body.weight(.semibold).monospacedDigit()).foregroundStyle(Palette.textPrimary).buttonStyle(Style())
        }
        private struct Style: ButtonStyle {
            func makeBody(configuration: Configuration) -> some View {
                configuration.label.lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, Space.xs).frame(minWidth: 60, minHeight: 52)
                    .background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous)).opacity(configuration.isPressed ? 0.6 : 1)
            }
        }
    }
}

// MARK: - Recovery

/// Asks what to do with a workout that was left behind hours ago.
/// The saved session exists but does not open, for example because a newer version of Pulse wrote it.
private struct UnreadableWorkoutView: View {
    let discard: () -> Void
    @Environment(WorkoutController.self) private var workouts
    @Environment(\.dismiss) private var dismiss
    @State private var asksToDiscard = false
    @State private var isTrying = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Spacer()
            Text("Your last workout did not open").font(.largeTitle.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            Text("It is still stored on this iPhone. Try again, or update Pulse if you installed an older version. To start a new workout, discard this one first.")
                .font(.body).foregroundStyle(Palette.textSecondary)
            Spacer()
            PrimaryActionButton("Try again", isBusy: isTrying) {
                isTrying = true
                Task { await workouts.restore(); isTrying = false }
            }
            .accessibilityIdentifier("recovery.retry")
            HStack {
                Button("Decide later") { dismiss() }.buttonStyle(TextActionStyle(color: Palette.textSecondary, alignment: .leading))
                Spacer()
                Button("Discard", role: .destructive) { asksToDiscard = true }.buttonStyle(TextActionStyle(color: Palette.caution, alignment: .trailing)).accessibilityIdentifier("recovery.discard")
            }
            .font(.body.weight(.medium))
        }
        .padding(Space.xl)
        .confirmationDialog("Discard this workout?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Discard workout", role: .destructive, action: discard)
        } message: { Text("Time, route and sets are deleted. Heart rate stays in your day.") }
    }
}

private struct UnfinishedWorkoutView: View {
    let session: WorkoutSession
    let review: () -> Void
    let discard: () -> Void
    @Environment(WorkoutController.self) private var workouts
    @Environment(\.dismiss) private var dismiss
    @State private var asksToDiscard = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Spacer()
            Text("Finish your last workout?").font(.largeTitle.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            Text("\(session.displayTitle) started \(session.start.formatted(.dateTime.weekday(.wide).hour().minute())). Pulse last recorded something at \(session.lastActivity.formatted(date: .omitted, time: .shortened)), after \(MetricFormatter.duration(minutes: session.activeTime(at: session.lastActivity) / 60)).")
                .font(.body).foregroundStyle(Palette.textSecondary)
            Spacer()
            PrimaryActionButton("Finish at \(session.lastActivity.formatted(date: .omitted, time: .shortened))", action: review)
                .accessibilityIdentifier("recovery.finish")
            Button("I am still training") { Task { await workouts.continueUnfinished() } }.buttonStyle(SecondaryButtonStyle())
            HStack {
                Button("Decide later") { dismiss() }.buttonStyle(TextActionStyle(color: Palette.textSecondary, alignment: .leading))
                Spacer()
                Button("Discard", role: .destructive) { asksToDiscard = true }.buttonStyle(TextActionStyle(color: Palette.caution, alignment: .trailing)).accessibilityIdentifier("recovery.discard")
            }
            .font(.body.weight(.medium))
        }
        .padding(Space.xl)
        .confirmationDialog("Discard this workout?", isPresented: $asksToDiscard, titleVisibility: .visible) {
            Button("Discard workout", role: .destructive, action: discard)
        }
    }
}
