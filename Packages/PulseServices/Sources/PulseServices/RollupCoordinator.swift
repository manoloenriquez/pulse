import Foundation
import PulseCore
import PulseMetrics
import PulseStore

/// Turns stored measurements into daily summaries, off the main actor, only for days that need it.
///
/// A write marks its day dirty. Because baselines, debt and training load look back up to 60 days,
/// each dirty day also invalidates the 60 days after it, so days are recomputed in order.
public actor RollupCoordinator {
    static let lookback = 60

    private let database: PulseDatabase
    private let engine = DailyMetricsEngine()
    private let now: @Sendable () -> Date
    private var isRunning = false
    private var needsAnotherPass = false
    private var isStopped = false
    private var seenAwake: Date?
    /// Days whose readings changed while their night was worked out. Their marks may be gone by the next pass.
    private var refusedNights: Set<LocalDay> = []
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(database: PulseDatabase, now: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database
        self.now = now
    }

    /// Recomputes everything that is out of date, plus today.
    /// Overlapping calls are folded into one extra pass instead of running twice.
    /// - Parameter seenAwake: Now, when the user is looking at the app. Says that the night is over before the heart rate does.
    public func refresh(seenAwake: Date? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws {
        self.seenAwake = seenAwake ?? self.seenAwake
        guard !isStopped else { throw CancellationError() }
        guard !isRunning else { needsAnotherPass = true; return }
        isRunning = true
        defer {
            isRunning = false
            waiting.forEach { $0.resume() }
            waiting = []
        }
        repeat {
            needsAnotherPass = false
            try await pass(progress: progress)
        } while needsAnotherPass
    }

    /// Like `refresh()`, but returns only when the recalculation is done, also when another caller started it.
    public func finishRefresh() async throws {
        while isRunning { await withCheckedContinuation { waiting.append($0) } }
        try await refresh()
    }

    /// Returns once nothing is being written any more. This coordinator cannot be used again.
    public func stop() async {
        isStopped = true
        guard isRunning else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func pass(progress: (@Sendable (Double) -> Void)?) async throws {
        try await database.adoptDayStarts()
        let moment = now()
        try await estimateNights(moment)
        // In this order: a night that arrives in between moves the days, and then the days marked here are refused below.
        let marked = try await database.dirtyDays()
        let timeline = try await database.dayTimeline()
        let today = timeline.day(for: moment)
        let dirty = marked.filter { $0.day <= today }

        // A day that was last calculated while it was still going on. Nothing marks it when it simply ends.
        var unfinished: LocalDay?
        if let last = try await database.lastSummary(before: today), last.computedAt < timeline.interval(for: last.day).end - 0.0005,
           !dirty.contains(where: { $0.day == last.day && !$0.isDependent }) {
            unfinished = last.day
        }

        // Results are only accepted for the measurements this plan was made from. A day that changes from here on is
        // refused and planned again, together with the days after it.
        var generations = Dictionary(uniqueKeysWithValues: dirty.map { ($0.day, $0.generation) })

        // Union of [d, d + lookback], clipped to today. Iterating ordinals keeps them ascending.
        var days: [LocalDay] = []
        var changed = Set(dirty.filter { !$0.isDependent }.map(\.day))
        if let unfinished { changed.insert(unfinished) }
        for day in changed.union(dirty.map(\.day)).sorted() {
            let first = max(day, days.last.map { $0 + 1 } ?? day)
            let last = changed.contains(day) ? min(day + Self.lookback, today) : day
            if first <= last { days += DayRange(first, last).days }
        }
        // On disk before the first day is done. If the app is closed halfway, the rest is still known.
        if days.count > dirty.count {
            try await database.markDependent(days)
            for day in days where generations[day] == nil { generations[day] = 0 }
        }
        if days.last != today { days.append(today) }

        let profile = try await database.setting(.profile)
        let priority = try await database.setting(.sourcePriority)
        let sources = Dictionary(uniqueKeysWithValues: try await database.sources().map { ($0.id, $0) })
        var history: [LocalDay: DailySummary] = [:]
        var loadedThrough: LocalDay?

        for (index, day) in days.enumerated() {
            try Task.checkCancellation()
            if isStopped { throw CancellationError() }
            let window = DayRange(day - Self.lookback, day - 1)
            // Load only what the previous iteration did not already produce.
            let missing = loadedThrough.map { DayRange($0 + 1, max($0 + 1, day - 1)) } ?? window
            if loadedThrough.map({ $0 < day - 1 }) ?? true {
                for summary in try await database.summaries(in: missing) { history[summary.day] = summary }
            }
            let inputs = try await assemble(day: day, today: today, moment: moment, timeline: timeline,
                                            profile: profile, priority: priority, sources: sources)
            let past = window.days.compactMap { history[$0] }
            let summary = engine.summarize(inputs, history: past)
            guard try await database.commit(summary: summary, generation: generations[day]) else {
                // Something arrived for this day. The days after it would build on what was just refused, and all of them are still marked.
                needsAnotherPass = true
                return
            }
            history[day] = summary
            history[day - Self.lookback] = nil
            loadedThrough = day
            progress?(Double(index + 1) / Double(days.count))
        }
    }

    // MARK: Nights without a source

    private static let lookedBack = SettingKey("sleep.estimatesLookedBack", defaultValue: false)
    /// Older nights are left as they are. Late readings, such as from a watch that was out of reach, still count.
    private static let estimatedDays = 7

    /// Works out from heart rate the nights that nothing else recorded.
    private func estimateNights(_ moment: Date) async throws {
        let profile = try await database.setting(.profile), priority = try await database.setting(.sourcePriority)
        guard !priority.disabled.contains(.estimatedSleep) else { return }
        let calendar = try await database.timeZoneTimeline(), today = calendar.day(for: moment)
        let recent = DayRange(endingAt: today, count: Self.estimatedDays)
        // Once for the nights from before this existed. After that only where something changed, and today, which may just have ended.
        let looksBack = try await !database.setting(Self.lookedBack)
        let changed = Set(try await database.dirtyDays().filter { !$0.isDependent }.flatMap { [$0.day, $0.day + 1] }).union(refusedNights)
        refusedNights = []
        for day in recent.days where looksBack || day == today || changed.contains(day) {
            try Task.checkCancellation()
            if isStopped { throw CancellationError() }
            let window = SleepSuggestion.Window(day: day, timeline: calendar, usualWakeMinutes: profile.typicalWakeMinutes)
            guard moment >= window.earliest else { continue }
            let revision = try await database.revision()
            let readings = DateInterval(start: window.readings.start, end: max(window.readings.start, min(window.readings.end, moment)))
            let buckets = try await database.heartRateMinutes(in: readings, priority: priority, singleSource: true)
            let known = try await database.lastSummary(before: day)?.baselines[.restingHeartRate]?.center
            guard let estimate = SleepSuggestion.estimate(buckets: buckets, restingHeartRate: known ?? profile.manualRestingHeartRate, window: window,
                                                          seenAwake: day == today ? seenAwake : nil) else { continue }
            let session = SleepSession(start: estimate.interval.start, end: estimate.interval.end, origin: .imported, sourceID: .estimatedSleep,
                                       timeZoneIdentifier: calendar.timeZone(at: estimate.interval.end).identifier, stages: estimate.stages,
                                       externalID: buckets.first?.sourceID.rawValue)
            // The readings may have been deleted while this was worked out.
            if try await !database.save(estimate: session, for: day, revision: revision) { refusedNights.insert(day) }
        }
        if !refusedNights.isEmpty { needsAnotherPass = true }
        if looksBack, refusedNights.isEmpty { try await database.setSetting(Self.lookedBack, true) }
    }

    /// Gathers one day's measurements, resolving overlapping sources first.
    func assemble(day: LocalDay, today: LocalDay, moment: Date, timeline: TimeZoneTimeline, profile: UserProfile,
                  priority: SourcePriority, sources: [SourceID: DataSource]) async throws -> DayInputs {
        let interval = timeline.interval(for: day)
        let sessions = try await database.sleepSessions(endingIn: interval, priority: priority)
        let main = sessions.mainNight

        var inputs = DayInputs(day: day, interval: interval, asOf: day == today ? min(moment, interval.end) : interval.end,
                               timeZone: timeline.timeZone(at: interval.start.addingTimeInterval(interval.duration / 2)), profile: profile)
        inputs.heartRate = try await database.heartRateMinutes(in: interval, priority: priority)
        inputs.sleepSessions = sessions
        inputs.asleepIntervals = try await database.sleepIntervals(overlapping: interval)

        func bestRRSource(_ span: DateInterval) async throws -> SourceID? {
            let candidates = try await database.rrSources(in: span).compactMap { sources[$0] }
            return priority.ranked(candidates, for: .hrvRMSSD).first?.id
        }
        if let main {
            inputs.sleepHeartRate = try await database.heartRateMinutes(in: main.interval, priority: priority, singleSource: true)
            if let source = try await bestRRSource(main.interval) {
                inputs.sleepRR = try await database.rrRuns(in: main.interval, source: source)
            }
        }
        if let source = try await bestRRSource(interval) {
            let asleep = inputs.asleepIntervals
            inputs.daytimeRR = try await database.rrRuns(in: interval, source: source).filter { run in
                !asleep.contains { $0.start < run.end && $0.end > run.start }
            }
        }

        inputs.workouts = try await database.countedWorkouts(in: interval)
        for workout in inputs.workouts where workout.activity == .strength {
            inputs.sets += try await database.sets(for: workout.id)
        }

        // Overnight vitals can begin a moment before the night does.
        let night = main.map { DateInterval(start: $0.start.addingTimeInterval(-60), end: $0.end.addingTimeInterval(60)) }
        for kind in QuantityKind.allCases where kind != .heartRate && kind != .height {
            let isNightly = kind == .respiratoryRate || kind == .wristTemperature
            let span = isNightly ? night ?? interval : interval
            inputs.quantities[kind] = try await database.resolvedDaily(kind: kind, in: span, priority: priority)
            if kind == .hrvRMSSD || kind == .hrvSDNN || kind == .restingHeartRate {
                inputs.quantitiesBySource[kind] = try await database.resolvedDailyBySource(kind: kind, in: span)
                    .filter { !priority.disabled.contains($0.key) }
            }
        }
        inputs.morningHRV = try await database.resolvedDaily(kind: .hrvRMSSD, in: interval, priority: priority, context: .morning)
        // Hours with sustained walking or running. Ordinary pottering stays in.
        inputs.activeIntervals = try await database.quantities(kind: .steps, in: interval)
            .filter { !priority.disabled.contains($0.sourceID) && $0.value / max($0.end.timeIntervalSince($0.start) / 3600, 0.05) >= 2_500 }
            .map { DateInterval(start: $0.start, end: $0.end) }
        return inputs
    }
}
