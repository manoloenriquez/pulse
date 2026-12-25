import CoreLocation
import Foundation
import HealthKit
import Observation
import OSLog
import PulseCore
import WatchConnectivity

/// Runs one workout on the watch: Apple Health measures, this shows it, mirrors it to the iPhone and saves it at the end.
@Observable
final class WatchWorkout {
    struct Summary: Equatable {
        var activity: ActivityType
        var duration: TimeInterval
        var averageHeartRate: Double?
        var distance: Double?
        var energy: Double?
        var isSaved: Bool
        var phone: PhoneRecord
    }

    /// The iPhone's own record of the workout: there is none, it has heard of the end, or it will when it is in reach.
    enum PhoneRecord { case none, reached, waiting }

    /// What Apple Health does not know about a running workout. Kept on disk, in case the app closes during it.
    private struct Notes: Codable {
        var activity = ActivityType.custom
        var isRequested = false
        /// The iPhone's workout that this one belongs to.
        var workoutID: UUID?

        static let key = "running"
        static var saved: Notes? { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Notes.self, from: $0) } }
        func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
    }

    enum Phase: Equatable {
        case idle, preparing, active, saving
        case finished(Summary)
        case failed(String)
    }

    private(set) var phase = Phase.idle
    private var notes = Notes()
    var activity: ActivityType { notes.activity }
    private(set) var isPaused = false
    private(set) var heartRate: WatchMessage.Reading?
    private(set) var distance: Double?
    private(set) var energy: Double?
    /// The iPhone records this workout too.
    var isJoined: Bool { notes.workoutID != nil }

    private static let log = Logger(subsystem: "Pulse", category: "watch.workout")
    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private let relay = Relay()
    @ObservationIgnored private var session: HKWorkoutSession?
    @ObservationIgnored private var builder: HKLiveWorkoutBuilder?
    @ObservationIgnored private var route: RouteRecorder?
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private var lastMirrorAttempt = Date.distantPast
    /// The link was opened at least once.
    @ObservationIgnored private var isMirroring = false
    /// The last message got through. watchOS reports a started link even when the iPhone is out of reach.
    @ObservationIgnored private var isReachable = false
    /// The iPhone has received what kind of workout this is. Until then it can do nothing with the link.
    @ObservationIgnored private var isDescribed = false
    /// Waits for the connection to the iPhone's app, which opens a moment after launch.
    @ObservationIgnored private var undelivered: [WatchMessage] = []
    @ObservationIgnored private var isDiscarding = false
    /// The iPhone began another workout while this one was still being saved.
    @ObservationIgnored private var next: ActivityType?

    /// Time without pauses, for a clock that updates itself.
    func elapsed(at date: Date) -> TimeInterval { builder?.elapsedTime(at: date) ?? 0 }

    /// At launch.
    func activate() {
        guard WCSession.isSupported() else { return }
        listen()
        WCSession.default.delegate = relay
        WCSession.default.activate()
    }

    // MARK: - Beginning

    func start(_ activity: ActivityType, isRequestedByPhone: Bool = false) async {
        guard session == nil, phase != .preparing else {
            if phase == .saving, isRequestedByPhone { next = activity }
            return
        }
        phase = .preparing
        isDiscarding = false
        notes = Notes(activity: activity, isRequested: isRequestedByPhone)
        do {
            try await requestAccess()
            guard store.authorizationStatus(for: .workoutType()) == .sharingAuthorized else {
                phase = .failed("Pulse needs to save workouts to Apple Health to run one. Allow it on your iPhone, in the Health app under Apps.")
                return
            }
            let session = try HKWorkoutSession(healthStore: store, configuration: HKWorkoutConfiguration(activity))
            let builder = session.associatedWorkoutBuilder()
            builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: session.workoutConfiguration)
            follow(session, builder)
            let start = Date.now
            session.startActivity(with: start)
            try await builder.beginCollection(at: start)
            if activity.supportsRoute { beginRoute() }
            notes.save()
            phase = .active
            await mirror()
        } catch {
            Self.log.error("Could not start: \(error.localizedDescription, privacy: .public)")
            session?.end()
            reset()
            phase = .failed("The workout could not start. Try again.")
        }
    }

    func recover() async {
        guard session == nil, let session = try? await store.recoverActiveWorkoutSession() else { return }
        let builder = session.associatedWorkoutBuilder()
        builder.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: session.workoutConfiguration)
        let configured = session.workoutConfiguration.activity
        // Notes of another workout must not rename this one.
        notes = Notes.saved.flatMap { $0.activity.healthActivity == configured.healthActivity ? $0 : nil } ?? Notes(activity: configured)
        follow(session, builder)
        isPaused = session.state == .paused
        // Closed while it was being saved. No event will come for that any more.
        if session.state == .stopped { return await finish(at: session.endDate ?? .now) }
        if activity.supportsRoute { beginRoute() }
        phase = .active
        refresh()
        await mirror()
    }

    private func requestAccess() async throws {
        let distances = Set(ActivityType.allCases.filter(\.runsOnWatch).compactMap(\.healthDistance)).map { HKQuantityType($0) }
        let measured = [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)] + distances
        try await store.requestAuthorization(toShare: Set([.workoutType(), HKSeriesType.workoutRoute(), HKQuantityType(.activeEnergyBurned)] + distances),
                                             read: Set(measured))
    }

    private func follow(_ session: HKWorkoutSession, _ builder: HKLiveWorkoutBuilder) {
        self.session = session
        self.builder = builder
        session.delegate = relay
        builder.delegate = relay
        listen()
    }

    private func listen() {
        guard consumer == nil else { return }
        let events = relay.events
        consumer = Task { [weak self] in
            for await event in events { await self?.handle(event) }
        }
    }

    private func beginRoute() {
        guard let builder, let series = builder.seriesBuilder(for: .workoutRoute()) as? HKWorkoutRouteBuilder else { return }
        route = RouteRecorder(series)
        route?.start()
    }

    // MARK: - While it runs

    func togglePause() { if isPaused { session?.resume() } else { session?.pause() } }
    func end() {
        guard phase == .active else { return }
        phase = .saving
        session?.stopActivity(with: .now)
    }
    func discard() {
        guard phase == .active else { return }
        isDiscarding = true
        end()
    }
    func close() { if session == nil { phase = .idle } }

    private func handle(_ event: Event) async {
        switch event {
        case .collected: refresh()
        case .state(let state, let date, let id):
            guard id == session.map(ObjectIdentifier.init) else { return }
            isPaused = state == .paused
            if state == .stopped { await finish(at: date) }
        case .failed(let id):
            guard id == session.map(ObjectIdentifier.init), phase == .active || phase == .saving else { return }
            await finish(at: .now)
        case .messages(let messages, let id):
            guard id == session.map(ObjectIdentifier.init) else { return }
            for message in messages {
                switch message {
                case .joined(let exact, let workoutID):
                    notes.activity = exact
                    notes.workoutID = workoutID
                    notes.save()
                    // The iPhone asks until it knows that this arrived.
                    describe()
                case .discard: discard()
                case .describe: describe()
                default: break
                }
            }
        case .disconnected(let id): if id == session.map(ObjectIdentifier.init) { (isReachable, isDescribed) = (false, false) }
        case .activated:
            undelivered.forEach(deliver)
            undelivered = []
        }
    }

    private func refresh() {
        guard let builder else { return }
        if let statistics = builder.statistics(for: HKQuantityType(.heartRate)), let quantity = statistics.mostRecentQuantity(),
           let date = statistics.mostRecentQuantityDateInterval()?.end, date != heartRate?.date {
            let reading = WatchMessage.Reading(date: date, bpm: quantity.doubleValue(for: .count().unitDivided(by: .minute())))
            heartRate = reading
            send(.readings([reading]))
        }
        distance = activity.healthDistance.flatMap { builder.statistics(for: HKQuantityType($0))?.sumQuantity()?.doubleValue(for: .meter()) }
        energy = builder.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?.doubleValue(for: .kilocalorie())
        if isReachable, !isDescribed { describe() }
        if !isReachable, Date.now.timeIntervalSince(lastMirrorAttempt) > 30 { Task { await mirror() } }
    }

    // MARK: - The iPhone

    /// Tried again now and then, because the iPhone may come into reach later.
    private func mirror() async {
        guard let session, !isReachable else { return }
        lastMirrorAttempt = .now
        do {
            try await session.startMirroringToCompanionDevice()
            isMirroring = true
            (isReachable, isDescribed) = (true, false)
            describe()
        } catch { Self.log.info("Not mirrored: \(error.localizedDescription, privacy: .public)") }
    }

    private func describe() {
        guard let session else { return }
        let now = Date.now
        send(.recording(.init(activity: activity, start: session.startDate ?? now, elapsed: elapsed(at: now), date: now,
                              isPaused: session.state == .paused, isRequested: notes.isRequested, workoutID: notes.workoutID)))
    }

    /// Reaches the iPhone even if it is away or the app there is closed, but at a time of the system's choosing.
    private func deliver(_ message: WatchMessage) {
        guard WCSession.default.activationState == .activated else { undelivered.append(message); return }
        guard let data = message.data else { return }
        WCSession.default.transferUserInfo([WatchMessage.userInfoKey: data])
    }

    private func send(_ message: WatchMessage) {
        guard isMirroring, let session, let data = message.data else { return }
        Task {
            do {
                try await session.sendToRemoteWorkoutSession(data: data)
                guard session === self.session else { return }
                isReachable = true
                if case .recording = message { isDescribed = true }
            } catch { if session === self.session { isReachable = false } }
        }
    }

    // MARK: - Ending

    private func finish(at end: Date) async {
        guard let session, let builder else { return }
        phase = .saving
        await route?.stop()
        var saved: HKWorkout?, isSaved = false
        if isDiscarding {
            builder.discardWorkout()
        } else {
            do {
                var metadata: [String: Any] = [HKMetadataKeyTimeZone: TimeZone.current.identifier, PulseMetadata.activity: activity.rawValue]
                if let id = notes.workoutID { metadata[PulseMetadata.workoutID] = id.uuidString }
                if activity == .padel { metadata[HKMetadataKeyWorkoutBrandName] = activity.title }
                try await builder.addMetadata(metadata)
                try await builder.endCollection(at: end)
                // Without an error it is saved, even if the watch is locked and hands out no workout.
                saved = try await builder.finishWorkout()
                isSaved = true
            } catch { Self.log.error("Could not save: \(error.localizedDescription, privacy: .public)") }
        }
        var phone = PhoneRecord.none
        if let id = notes.workoutID {
            let message = WatchMessage.ended(workoutID: id, at: end, copy: isSaved ? .saved(saved?.uuid) : .failed)
            deliver(message)
            phone = .waiting
            // Quicker, but only before the session ends, which also closes the link to the iPhone.
            if isMirroring, let data = message.data {
                do {
                    try await session.sendToRemoteWorkoutSession(data: data)
                    phone = .reached
                } catch { Self.log.info("The end waits for the iPhone: \(error.localizedDescription, privacy: .public)") }
            }
        }
        let perMinute = HKUnit.count().unitDivided(by: .minute())
        let summary = Summary(activity: activity, duration: saved?.duration ?? builder.elapsedTime(at: end),
                              averageHeartRate: saved?.statistics(for: HKQuantityType(.heartRate))?.averageQuantity()?.doubleValue(for: perMinute),
                              distance: distance, energy: energy, isSaved: isSaved, phone: phone)
        let wasDiscarded = isDiscarding
        session.end()
        reset()
        phase = wasDiscarded ? .idle : .finished(summary)
        if let next {
            self.next = nil
            await start(next, isRequestedByPhone: true)
        }
    }

    private func reset() {
        session = nil
        builder = nil
        route = nil
        isPaused = false
        heartRate = nil
        distance = nil
        energy = nil
        notes = Notes()
        UserDefaults.standard.removeObject(forKey: Notes.key)
        isMirroring = false
        isReachable = false
        isDescribed = false
        isDiscarding = false
        lastMirrorAttempt = .distantPast
    }
}

private extension WatchWorkout {
    enum Event: Sendable {
        case collected, activated
        case state(HKWorkoutSessionState, Date, ObjectIdentifier)
        case messages([WatchMessage], ObjectIdentifier)
        case failed(ObjectIdentifier), disconnected(ObjectIdentifier)
    }

    /// Lines up what Apple Health reports, in order.
    nonisolated final class Relay: NSObject, HKWorkoutSessionDelegate, HKLiveWorkoutBuilderDelegate, WCSessionDelegate, Sendable {
        let events: AsyncStream<Event>
        private let continuation: AsyncStream<Event>.Continuation

        override init() {
            (events, continuation) = AsyncStream.makeStream(of: Event.self)
            super.init()
        }

        func workoutSession(_ session: HKWorkoutSession, didChangeTo state: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) { continuation.yield(.state(state, date, ObjectIdentifier(session))) }
        func workoutSession(_ session: HKWorkoutSession, didFailWithError error: any Error) { continuation.yield(.failed(ObjectIdentifier(session))) }
        func workoutSession(_ session: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) { continuation.yield(.messages(data.compactMap { WatchMessage($0) }, ObjectIdentifier(session))) }
        func workoutSession(_ session: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) { continuation.yield(.disconnected(ObjectIdentifier(session))) }
        func workoutBuilder(_ builder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) { continuation.yield(.collected) }
        func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) {
            if state == .activated { continuation.yield(.activated) }
        }
        func workoutBuilderDidCollectEvent(_ builder: HKLiveWorkoutBuilder) {}
    }
}

/// Adds positions to the workout while it runs. Uses the location of the watch only during an outdoor workout.
private final class RouteRecorder {
    private let series: HKWorkoutRouteBuilder
    private var updates: Task<Void, Never>?
    private let manager = CLLocationManager()
    /// Keeps positions coming with the wrist down. Ends with the route.
    private var background: CLBackgroundActivitySession?

    init(_ series: HKWorkoutRouteBuilder) { self.series = series }

    func start() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        background = CLBackgroundActivitySession()
        updates = Task { [series] in
            do {
                for try await update in CLLocationUpdate.liveUpdates(.fitness) {
                    guard !Task.isCancelled else { return }
                    guard let location = update.location, (0...50).contains(location.horizontalAccuracy) else { continue }
                    try await series.insertRouteData([location])
                }
            } catch {
                // Without a route the workout is still complete.
            }
        }
    }

    func stop() async {
        updates?.cancel()
        _ = await updates?.value
        background?.invalidate()
        background = nil
    }
}
