import Foundation
import OSLog
import PulseCore
import PulseDevices
import PulseMetrics
import PulseServices
import PulseStore

/// Another device that takes part in the workout. Told only about what the user did here.
protocol WorkoutCompanion: AnyObject {
    func workoutStarted(_ id: UUID, _ activity: ActivityType, at start: Date)
    /// Picked up again after the app was closed.
    func workoutContinued()
    func workoutPaused()
    func workoutResumed()
    func workoutEnded(_ id: UUID, at end: Date, isDiscarded: Bool)
    /// The copy that the companion puts into Apple Health. `nil` leaves that to the iPhone.
    func healthKitID(for id: UUID) -> String?
}

/// The workout in progress, if any.
///
/// Owns the running session, feeds it with positions and readings, and saves it after every change so that
/// nothing is lost if iOS closes the app.
@Observable
final class WorkoutController {
    /// A finished workout that has not been stored yet.
    struct Draft: Identifiable, Hashable {
        var workout: Workout
        var sets: [ExerciseSet]
        var route: [RoutePoint]
        var strength: StrengthLog
        var templateID: UUID?
        var id: UUID { workout.id }
    }

    private static let log = Logger(subsystem: "Pulse", category: "workout")
    private static let saveInterval: Duration = .seconds(15)

    let reference: StrengthReference
    let restNotifier: RestNotifier

    private(set) var session: WorkoutSession?
    /// Found after a long absence. The user decides whether it is finished or discarded.
    private(set) var unfinished: WorkoutSession?
    /// A saved session exists but could not be opened. It stays on disk until it opens or the user discards it.
    private(set) var isUnreadable = false
    private(set) var locationStatus = WorkoutLocationStatus.off
    /// Strain so far. `nil` without heart rate or without a complete profile.
    private(set) var load: StrainScore?
    private(set) var zones: HeartRateZones?
    /// The line on the live map. Refreshed every few seconds, not with every point.
    private(set) var mapSegments: [[RoutePoint]] = []
    private(set) var splits: [Split] = []
    /// Runs and lifts so far, on the slopes.
    private(set) var snow: SnowAnalysis?
    /// Changes when a rest runs out while the app is open.
    private(set) var restsFinished = 0
    /// The last workout that ended on the companion and was stored without anyone looking.
    private(set) var endedElsewhere: UUID?
    /// True while the session cannot be written to disk.
    private(set) var isSaveFailing = false

    var isActive: Bool { session != nil }
    /// A session is running, or an earlier one still waits for a decision. Starting another would overwrite it.
    var isOccupied: Bool { session != nil || needsDecision }
    /// Something from an earlier session waits for the user.
    var needsDecision: Bool { unfinished != nil || isUnreadable }

    enum EndError: Error {
        /// Another save or discard is still running.
        case busy
        /// The draft does not belong to the session that is open now.
        case notCurrent
    }

    @ObservationIgnored weak var companion: (any WorkoutCompanion)?
    @ObservationIgnored private let database: PulseDatabase
    @ObservationIgnored private let live: LiveMonitor
    @ObservationIgnored private let history: HistoryStore
    @ObservationIgnored private let health: HealthController
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let locations: any WorkoutLocationSource
    @ObservationIgnored private let activityController = WorkoutLiveActivityController()

    @ObservationIgnored private var liveLoad: LiveLoad?
    @ObservationIgnored private var lastReading: (bpm: Double, date: Date)?
    @ObservationIgnored private var lastMapRefresh = Date.distantPast
    @ObservationIgnored private var readings: Task<Void, Never>?
    @ObservationIgnored private var positions: Task<Void, Never>?
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var restWatch: Task<Void, Never>?
    @ObservationIgnored private var writer: Task<Void, Never>?
    /// Set while the saved session is being removed, so that a late write cannot bring it back.
    @ObservationIgnored private(set) var isEnding = false
    /// This object graph is being replaced and must not write any more.
    @ObservationIgnored private var isSuspended = false

    convenience init(database: PulseDatabase, live: LiveMonitor, history: HistoryStore, health: HealthController,
                     preferences: Preferences, isDemo: Bool) {
        self.init(database: database, live: live, history: history, health: health, preferences: preferences,
                  locations: isDemo ? SimulatedLocationSource() : SystemLocationSource())
    }

    init(database: PulseDatabase, live: LiveMonitor, history: HistoryStore, health: HealthController,
         preferences: Preferences, locations: any WorkoutLocationSource) {
        self.database = database
        self.live = live
        self.history = history
        self.health = health
        self.preferences = preferences
        self.locations = locations
        reference = StrengthReference(database: database)
        restNotifier = RestNotifier(preferences: preferences)
    }

    isolated deinit {
        for task in [readings, positions, heartbeat, restWatch] { task?.cancel() }
    }

    private var now: Date { history.currentDate }

    // MARK: - Recovery

    /// Picks up a session that was running when the app was closed.
    func restore() async {
        guard session == nil, unfinished == nil else { return }
        await reference.loadLibrary()
        #if DEBUG
        await TrainStage.storeUnreadable(in: database)
        if let staged = await TrainStage.session(now: now, database: database, reference: reference) {
            if staged.isStale(at: now) { unfinished = staged } else { await begin(staged) }
            return
        }
        #endif
        do {
            let data = try await database.activeSession()
            isUnreadable = false
            guard let data else { return activityController.end() }
            let stored = try StoredWorkoutSession(data: data).session
            guard stored.isRunning || stored.isPaused else { return try await clear() }
            if stored.isStale(at: now) {
                activityController.end()
                unfinished = stored
            } else {
                await begin(stored, isResuming: true)
            }
        } catch {
            activityController.end()
            isUnreadable = true
            Self.log.error("Could not restore the workout: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Continues the recovered session. The time nobody was recording becomes a pause.
    func continueUnfinished() async {
        guard var stored = unfinished else { return }
        unfinished = nil
        stored.pause(at: stored.lastActivity)
        stored.resume(at: now)
        await begin(stored, isResuming: true)
    }

    func draftFromUnfinished() -> Draft? {
        guard var stored = unfinished else { return nil }
        stored.finish(at: stored.lastActivity)
        return Self.draft(stored)
    }

    // MARK: - Starting

    func start(_ activity: ActivityType, title: String? = nil) async {
        await begin(WorkoutSession(activity: activity, title: title, start: now, timeZoneIdentifier: zoneIdentifier))
    }

    func start(template: WorkoutTemplate) async {
        await prepareReference(template.entries.map(\.exerciseID))
        let log = StrengthLog(template: template, previous: reference.previous)
        await begin(WorkoutSession(activity: .strength, title: template.name, start: now, timeZoneIdentifier: zoneIdentifier, strength: log, templateID: template.id))
    }

    /// Starts the same kind of workout again. Strength sessions bring their exercises and last loads.
    func start(repeating workout: Workout) async {
        var log = StrengthLog()
        if workout.activity == .strength, let sets = try? await database.sets(for: workout.id) {
            log = StrengthLog(sets: sets).repeated()
            await prepareReference(log.items.map(\.exerciseID))
        }
        await begin(WorkoutSession(activity: workout.activity, title: workout.title, start: now, timeZoneIdentifier: zoneIdentifier, strength: log))
    }

    private var zoneIdentifier: String { history.timeline.timeZone(at: now).identifier }

    private func prepareReference(_ ids: [String]) async {
        await reference.loadLibrary()
        await reference.loadPrevious(ids, excluding: nil, before: now)
    }

    private func begin(_ new: WorkoutSession, isResuming: Bool = false) async {
        guard !isOccupied else { return }
        session = new
        endedElsewhere = nil
        if reference.exercises.isEmpty { await reference.loadLibrary() }
        await reference.loadPrevious(new.strength.items.map(\.exerciseID), excluding: nil, before: new.start)
        await prepareLoad(for: new)
        refreshMap(force: true)
        listenToReadings()
        updatePositions()
        startHeartbeat()
        watchRest()
        let state = activityState(at: now)
        if isResuming {
            activityController.resume(title: lockScreenTitle(new), symbolName: new.activity.symbolName, state: state, at: now)
        } else {
            activityController.start(title: lockScreenTitle(new), symbolName: new.activity.symbolName, state: state, at: now)
        }
        await persist()
        if isResuming { companion?.workoutContinued() } else { companion?.workoutStarted(new.id, new.activity, at: new.start) }
        // Not awaited: the answer comes from another process and only decides whether a hint is shown.
        if new.activity == .strength { Task { await restNotifier.refresh() } }
    }

    /// Resting heart rate from today, or the most recent day that has one.
    private func prepareLoad(for session: WorkoutSession) async {
        let resting = history.recent.last { $0.values[.restingHeartRate] != nil }?.values[.restingHeartRate]
        zones = HeartRateZoneModel.zones(profile: history.profile, restingHeartRate: resting, on: session.start)
        liveLoad = zones.map { LiveLoad(zones: $0, sex: history.profile.sex) }
        guard now.timeIntervalSince(session.start) > 60 else { return }
        let span = DateInterval(start: session.start, end: now)
        do {
            let minutes = try await database.heartRateMinutes(in: DateInterval(start: span.start.addingTimeInterval(-60), end: span.end), priority: history.priority)
            liveLoad?.seed(minutes: minutes, in: span, pauses: session.pauses)
            load = liveLoad?.score
        } catch { Self.log.error("Stored heart rate not loaded: \(error.localizedDescription, privacy: .public)") }
    }

    // MARK: - While it runs

    func pause() {
        pause(at: now)
        companion?.workoutPaused()
    }

    func resume() {
        resume(at: now)
        companion?.workoutResumed()
    }

    /// Also called when the user paused on the companion. Does nothing when it is paused already.
    func pause(at date: Date) {
        guard session?.isRunning == true else { return }
        session?.pause(at: date)
        changed(isUrgent: true)
        updatePositions()
    }

    func resume(at date: Date) {
        guard session?.isPaused == true else { return }
        session?.resume(at: date)
        changed(isUrgent: true)
        updatePositions()
    }

    func rename(_ title: String) {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        session?.title = text.isEmpty ? nil : text
        changed()
    }

    private func changed(isUrgent: Bool = false) {
        activityController.update(activityState(at: now), at: now, isUrgent: isUrgent)
        save()
    }

    private func listenToReadings() {
        readings?.cancel()
        let updates = live.provider.updates()
        readings = Task { [weak self] in
            for await update in updates {
                guard case .heartRate(let sample) = update else { continue }
                self?.receive(sample)
            }
        }
    }

    private func receive(_ sample: HeartRateSample) {
        guard let session, sample.quality != .suspect, sample.timestamp >= session.start else { return }
        lastReading = (sample.bpm, sample.timestamp)
        if session.isRunning, !history.priority.disabled.contains(sample.sourceID) {
            liveLoad?.add(bpm: sample.bpm, at: sample.timestamp, sourceID: sample.sourceID, pauses: session.pauses)
            let score = liveLoad?.score
            // The screen shows whole numbers; anything finer would only cause needless redraws.
            if score?.score.rounded() != load?.score.rounded() || load == nil { load = score }
        }
        activityController.update(activityState(at: now), at: now)
    }

    /// The demo's heart works harder during a workout.
    private func updateSimulatedEffort() {
        guard let simulator = live.provider as? SimulatedWearableProvider else { return }
        let isExercising = session?.isRunning == true && !isEnding
        Task { await simulator.setExercising(isExercising) }
    }

    /// GPS runs only during an outdoor workout that is not paused.
    private func updatePositions() {
        updateSimulatedEffort()
        positions?.cancel()
        positions = nil
        guard let session, session.activity.supportsRoute, session.isRunning else {
            if locationStatus != .denied { locationStatus = .off }
            return
        }
        let events = locations.events(for: session.activity)
        positions = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled, let self else { return }
                switch event {
                case .status(let status): if status != locationStatus { locationStatus = status }
                case .point(let point): receive(point)
                }
            }
        }
    }

    private func receive(_ point: RoutePoint) {
        let outcome = session?.add(point)
        if case .ignored(.inaccurate)? = outcome {
            if session?.track.samples.isEmpty == true, locationStatus != .searching { locationStatus = .searching }
            return
        }
        if outcome != nil, locationStatus != .tracking { locationStatus = .tracking }
        guard outcome == .added else { return }
        refreshMap()
        activityController.update(activityState(at: now), at: now)
    }

    private func refreshMap(force: Bool = false) {
        guard let session, session.activity.supportsRoute, force || now.timeIntervalSince(lastMapRefresh) >= 4 else { return }
        lastMapRefresh = now
        mapSegments = session.track.segments.map { RouteGeometry.thinned($0, to: 600) }
        if session.activity.profile.isDownhill {
            snow = SnowAnalysis(session.track)
        } else if session.activity.profile.rate != nil {
            splits = session.track.splits(every: history.profile.units.splitMeters)
        }
    }

    private func startHeartbeat() {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            var beats = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.saveInterval)
                guard let self, let session else { return }
                beats += 1
                // A workout without GPS changes only through taps, which save by themselves.
                guard !Task.isCancelled, session.activity.supportsRoute || beats.isMultiple(of: 4) else { continue }
                self.session?.note(now)
                await persist()
            }
        }
    }

    // MARK: - Strength

    func editStrength(_ change: (inout StrengthLog) -> Void) {
        session?.editStrength(at: now, change)
        changed()
    }

    func completeSet(_ id: UUID) {
        session?.completeSet(id, at: now)
        restChanged()
    }

    func reopenSet(_ id: UUID) {
        session?.reopenSet(id, at: now)
        restChanged()
    }

    func startRest(seconds: TimeInterval) {
        session?.startRest(seconds: seconds, at: now)
        restChanged()
    }

    func adjustRest(by seconds: TimeInterval) {
        session?.adjustRest(by: seconds, at: now)
        restChanged()
    }

    func skipRest() {
        session?.endRest()
        restChanged()
    }

    /// Adds exercises with last time's sets ready to go.
    func addExercises(_ ids: [String]) async {
        await reference.loadLibrary()
        await reference.loadPrevious(ids, excluding: session?.id, before: now)
        editStrength { log in
            for id in ids { log.add(.init(exerciseID: id, sets: PreviousPerformance.plan(from: reference.previous[id] ?? []))) }
        }
    }

    func replaceExercise(_ item: UUID, with id: String) async {
        await reference.loadLibrary()
        await reference.loadPrevious([id], excluding: session?.id, before: now)
        editStrength { log in
            let rest = log.item(item)?.restSeconds ?? 120
            log.replaceItem(item, with: .init(exerciseID: id, restSeconds: rest, sets: PreviousPerformance.plan(from: reference.previous[id] ?? [])))
        }
    }

    private func restChanged() {
        changed(isUrgent: true)
        watchRest()
    }

    private func watchRest() {
        restWatch?.cancel()
        guard let rest = session?.rest else { return restNotifier.cancel() }
        let left = rest.remaining(at: now)
        guard left > 0 else { session?.endRest(); return restNotifier.cancel() }
        updateRestAlert()
        restWatch = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(left))) != nil, let self, session?.rest?.end == rest.end else { return }
            session?.endRest()
            restsFinished += 1
            changed(isUrgent: true)
        }
    }

    /// Also called when the notification settings change, so that the pending alert follows them.
    func updateRestAlert() {
        guard let rest = session?.rest else { return }
        restNotifier.schedule(end: rest.end, nextUp: nextSetText, now: now)
    }

    private var nextSetText: String? {
        guard let log = session?.strength, let id = log.nextSetID, let item = log.item(containing: id), let set = log.set(id) else { return nil }
        let load = [set.weightKilograms.map { history.formatter.lifted($0).joined }, set.reps.map { "\($0) reps" }].compactMap(\.self)
        return ([reference.name(item.exerciseID)] + load).joined(separator: ", ")
    }

    // MARK: - Finishing

    /// The workout as it would be stored if it ended now. The session keeps running until `save(_:)`, so going back loses nothing.
    func makeDraft() -> Draft? {
        guard var finished = session else { return nil }
        finished.finish(at: now)
        return Self.draft(finished)
    }

    /// Ended on the companion. Stored right away, since nobody may be looking at the iPhone; everything can still be edited later.
    func finish(_ id: UUID, at date: Date) async {
        guard var finished = session ?? unfinished, finished.id == id, !isEnding else { return }
        finished.finish(at: date)
        guard let draft = Self.draft(finished) else { return }
        do {
            try await save(draft)
            endedElsewhere = id
        } catch { Self.log.error("Could not save the workout: \(error.localizedDescription, privacy: .public)") }
    }

    private static func draft(_ session: WorkoutSession) -> Draft? {
        session.workout(sourceID: .derived).map {
            Draft(workout: $0, sets: session.exerciseSets, route: session.track.points, strength: session.strength, templateID: session.templateID)
        }
    }

    /// Stores the workout, ends the session and offers it to Apple Health.
    func save(_ draft: Draft) async throws {
        if draft.id == endedElsewhere { return try await addEdits(of: draft) }
        guard !isEnding else { throw EndError.busy }
        guard draft.id == (session ?? unfinished)?.id else { throw EndError.notCurrent }
        isEnding = true
        defer { isEnding = false }
        var workout = draft.workout
        let span = DateInterval(start: workout.start.addingTimeInterval(-60), end: max(workout.end, workout.start))
        let minutes = try await database.heartRateMinutes(in: span, priority: history.priority)
        if let summary = minutes.heartRateSummary(in: workout.interval, pauses: workout.pauses) {
            workout.averageHeartRate = summary.average
            workout.maximumHeartRate = summary.maximum
        }
        // Saved before the review had counted them. Never asks: that belongs to a moment when someone reads the question.
        if workout.activity.profile.countsSteps, workout[.steps] == nil, StepCounter.isAllowed, !preferences.isDemo,
           let steps = await StepCounter.count(in: workout.activeIntervals) { workout.add(steps) }
        workout.exportedHealthKitID = companion?.healthKitID(for: workout.id)
        // The workout appears and the running session disappears in one step. A failure leaves everything as it was.
        try await end { [database, workout] in
            try await database.save(workout: workout, sets: draft.sets, route: draft.route, endsActiveSession: true)
        }
        companion?.workoutEnded(workout.id, at: workout.end, isDiscarded: false)
        await health.export(workout)
    }

    /// The review was open when the workout ended on the companion. What was typed there is added; what was measured stays.
    private func addEdits(of draft: Draft) async throws {
        guard var stored = try await database.workout(id: draft.id) else { throw EndError.notCurrent }
        let edited = draft.workout
        (stored.title, stored.notes, stored.perceivedExertion) = (edited.title, edited.notes, edited.perceivedExertion)
        stored.distanceMeters = stored.distanceMeters ?? edited.distanceMeters
        for metric in stored.activity.profile.metrics where stored[metric] == nil { stored[metric] = edited[metric] }
        try await database.save(workout: stored)
    }

    /// - Parameter id: The workout under review. It may have ended and been stored in the meantime.
    func discard(_ id: UUID? = nil) async throws {
        if let id, id == endedElsewhere {
            try await database.deleteWorkout(id: id)
            endedElsewhere = nil
            return
        }
        guard !isEnding else { throw EndError.busy }
        isEnding = true
        defer { isEnding = false }
        let discarded = (session ?? unfinished)?.id
        try await clear()
        if let discarded { companion?.workoutEnded(discarded, at: now, isDiscarded: true) }
    }

    /// Saves the workout and stops listening, before this object graph is replaced. `restore()` picks it up again.
    func suspend() async {
        await persist()
        isSuspended = true
        stopWork()
        await restNotifier.cancelAndWait()
        activityController.end()
    }

    private func stopWork() {
        for task in [readings, positions, heartbeat, restWatch] { task?.cancel() }
        (readings, positions, heartbeat, restWatch) = (nil, nil, nil, nil)
    }

    private func clear() async throws { try await end { [database] in try await database.saveActiveSession(nil) } }

    /// `removal` takes the stored session away. Nothing here changes unless that works.
    /// Callers other than `restore()` set `isEnding` first, so that only one of them can be under way.
    private func end(_ removal: () async throws -> Void) async throws {
        await writer?.value
        try await removal()
        stopWork()
        restNotifier.cancel()
        activityController.end()
        session = nil
        unfinished = nil
        isUnreadable = false
        updateSimulatedEffort()
        liveLoad = nil
        lastReading = nil
        load = nil
        mapSegments = []
        splits = []
        snow = nil
        locationStatus = .off
        isSaveFailing = false
    }

    // MARK: - Saving

    /// Writes the current state and returns once it is on disk.
    func persist() async {
        save()
        await writer?.value
    }

    /// Each write waits for the one before it and then takes the newest state, so an old one can never win.
    private func save() {
        guard session != nil, !isEnding, !isSuspended else { return }
        writer = Task { [writer] in
            await writer?.value
            guard let session else { return }
            do {
                try await database.saveActiveSession(Self.encode(session))
                if isSaveFailing { isSaveFailing = false }
            } catch {
                isSaveFailing = true
                Self.log.error("Could not save the running workout: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @concurrent private static func encode(_ session: WorkoutSession) async throws -> Data { try StoredWorkoutSession(session).encoded() }

    // MARK: - Lock Screen

    /// Follows a change of the privacy setting at once. A title is fixed once shown, so a different one needs a new activity.
    func refreshLockScreen() {
        guard let session else { return }
        activityController.resume(title: lockScreenTitle(session), symbolName: session.activity.symbolName, state: activityState(at: now), at: now)
    }

    /// A name the user chose is as private as the values.
    func lockScreenTitle(_ session: WorkoutSession) -> String {
        preferences.showsHealthOnLockScreen ? session.displayTitle : session.activity.title
    }

    func activityState(at date: Date) -> WorkoutActivityAttributes.ContentState {
        guard let session else { return .init(timerStart: date) }
        var state = WorkoutActivityAttributes.ContentState(timerStart: session.timerStart, pausedElapsed: session.isPaused ? session.activeTime(at: date) : nil)
        if preferences.showsHealthOnLockScreen, let reading = lastReading, date.timeIntervalSince(reading.date) < WorkoutLiveActivityController.freshness {
            state.heartRate = Int(reading.bpm.rounded())
            state.zone = zones?.zone(for: reading.bpm)
        }
        if !preferences.showsHealthOnLockScreen {
            // Only the clock and the rest countdown.
        } else if session.activity == .strength {
            let log = session.strength
            if let id = log.nextSetID, let item = log.item(containing: id) {
                state.detail = "Set \(log.completedSetCount + 1) of \(log.setCount), \(reference.name(item.exerciseID))"
            }
        } else if session.activity.profile.isDownhill {
            if let snow, !snow.runs.isEmpty {
                state.detail = (snow.runs.count == 1 ? "1 run, " : "\(snow.runs.count) runs, ") + history.formatter.elevation(snow.descent).joined + " down"
            }
        } else if session.track.distance > 0 {
            state.detail = history.formatter.distance(session.track.distance).joined
        }
        state.restStartedAt = session.rest?.start
        state.restEndsAt = session.rest?.end
        return state
    }
}
