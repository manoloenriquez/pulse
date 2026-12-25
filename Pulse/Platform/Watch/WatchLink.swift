import Foundation
import HealthKit
import Observation
import OSLog
import PulseCore
import PulseDevices
import PulseStore
import WatchConnectivity

/// The part of a mirrored `HKWorkoutSession` that the link uses. Mirroring only works between real devices, so tests play the watch.
protocol MirroredWorkout: AnyObject, Sendable {
    var activity: ActivityType { get }
    var startDate: Date? { get }
    var state: HKWorkoutSessionState { get }
    func pause()
    func resume()
    func stopActivity(with date: Date?)
    func send(_ data: Data) async throws
}

extension HKWorkoutSession: MirroredWorkout {
    var activity: ActivityType { workoutConfiguration.activity }
    func send(_ data: Data) async throws { try await sendToRemoteWorkoutSession(data: data) }
}

/// The iPhone's side of a workout that runs on an Apple Watch. The watch owns the workout session and mirrors it here,
/// which also wakes Pulse in the background.
///
/// Started on the iPhone, or matching a workout that runs here: the iPhone keeps the record, and the watch adds heart rate
/// and saves to Apple Health. Started on the watch alone: the iPhone only shows it, and the record comes from Apple Health.
///
/// The link can break and return at any time, and one workout can begin while the last one is still being saved. So every event
/// names its session, both sides name the workout they mean, and `SharedWorkout` remembers what the watch has not heard yet.
@Observable
final class WatchLink {
    struct Recording: Equatable {
        var activity: ActivityType
        var start: Date
        /// Start of a clock without the pauses.
        var timerStart: Date
        var pausedAt: Date?
    }

    static let device = WearableDevice(id: UUID(uuidString: "5A1C0F0E-3D43-4B0C-9A53-0E9A5C6B7D21") ?? UUID(), name: "Apple Watch", kind: .appleWatch,
                                       capabilities: [.liveHeartRate], reconnectsAutomatically: false)

    /// A workout on the watch, whoever keeps its record.
    private(set) var recording: Recording?
    /// Pulse is installed on a paired watch.
    private(set) var isAvailable = false
    /// The workout on this iPhone that the watch takes part in.
    private(set) var joinedID: UUID?

    private static let log = Logger(subsystem: "Pulse", category: "watch")
    /// Longer than the watch takes to save. After that a session that never reported its end is forgotten.
    private static let closingTime: Duration = .seconds(20)

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private let relay = Relay()
    @ObservationIgnored private let startWatchApp: (HKHealthStore, HKWorkoutConfiguration) async throws -> Void
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private weak var services: AppServices?

    @ObservationIgnored private var session: (any MirroredWorkout)?
    /// What the watch said about the session. Nothing is decided before that.
    @ObservationIgnored private var status: WatchMessage.Status?
    /// Ended on one side and not yet on the other. Nothing may join it any more.
    @ObservationIgnored private var isClosing = false
    /// The last pause or continuation asked for here that the session has not confirmed.
    @ObservationIgnored private var wantsPause: Bool?
    /// A workout began while the previous session was closing.
    @ObservationIgnored private var asksAfterClosing = false
    /// The watch ended a shared workout while its data was not open.
    @ObservationIgnored private var missedEnd: (id: UUID, date: Date)?

    init(startWatchApp: @escaping (HKHealthStore, HKWorkoutConfiguration) async throws -> Void = { try await $0.startWatchApp(toHandle: $1) }) {
        self.startWatchApp = startWatchApp
    }

    private var provider: LinkedWearableProvider? { services?.provider as? LinkedWearableProvider }

    /// At every launch, also in the background: a mirrored session is offered only once.
    func activate() {
        guard HKHealthStore.isHealthDataAvailable() else { return }
        store.workoutSessionMirroringStartHandler = { [relay] session in
            session.delegate = relay
            relay.send(.mirrored(session))
        }
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = relay
        WCSession.default.activate()
    }

    /// Follows the data that is open now, or none. The demo never hears from a real watch.
    func attach(_ services: AppServices?) {
        self.services?.workouts.companion = nil
        self.services = services?.isDemo == true ? nil : services
        self.services?.workouts.companion = self
        relay.send(.attached)
        guard consumer == nil else { return }
        let events = relay.events
        // One at a time and in order: a reading must not overtake the start it belongs to.
        consumer = Task { [weak self] in
            for await event in events { await self?.handle(event) }
        }
    }

    // MARK: - From the watch

    func handle(_ event: Event) async {
        switch event {
        case .availability(let isAvailable): self.isAvailable = isAvailable
        case .attached: await resumeAfterAttaching()
        case .mirrored(let session):
            self.session = session
            (status, isClosing, wantsPause, joinedID) = (nil, false, nil, nil)
            await beginReceiving()
        case .state(let state, let date, let session):
            if session === self.session { await follow(state, at: date) }
        case .messages(let messages, let session):
            for message in messages { await receive(message, from: session) }
        case .disconnected(let session):
            if session === self.session { await forgetSession() }
        }
    }

    /// The data was exchanged, or opened after the watch had already called.
    private func resumeAfterAttaching() async {
        guard let services else { return }
        if let (id, date) = missedEnd {
            missedEnd = nil
            await services.workouts.finish(id, at: date)
        }
        guard session != nil else { return }
        await beginReceiving()
        if joinedID != services.workouts.session?.id { joinedID = nil }
        if joinedID == nil, !isClosing { settle() }
    }

    private func beginReceiving() async {
        guard let services, let provider else { return }
        do { try await services.database.upsert(source: Self.device.source) } catch { Self.log.error("Source not stored: \(error.localizedDescription, privacy: .public)") }
        await provider.link(Self.device)
    }

    private func follow(_ state: HKWorkoutSessionState, at date: Date) async {
        switch state {
        case .paused:
            // Continued here before the pause had made its way back.
            if wantsPause == false { session?.resume(); return }
            wantsPause = nil
            if recording?.pausedAt == nil { recording?.pausedAt = date }
            if joinedID != nil { services?.workouts.pause(at: date) }
        case .running:
            if wantsPause == true { session?.pause(); return }
            wantsPause = nil
            if let from = recording?.pausedAt {
                recording?.timerStart.addTimeInterval(date.timeIntervalSince(from))
                recording?.pausedAt = nil
            }
            if joinedID != nil { services?.workouts.resume(at: date) }
        case .stopped:
            beginClosing()
            guard let id = joinedID else { return }
            joinedID = nil
            guard let services else { missedEnd = (id, date); return }
            // Otherwise the average would miss the last readings.
            await services.recorder.flush()
            await services.workouts.finish(id, at: date)
        case .ended: await forgetSession()
        default: break
        }
    }

    private func receive(_ message: WatchMessage, from sender: any MirroredWorkout) async {
        // Says which workout it means, so it counts even if another session has begun.
        switch message {
        case .saved(let copy, let id?): return await note(.saved(copy), for: id)
        case .notSaved(let id?): return await note(.failed, for: id)
        default: break
        }
        guard sender === session else { return }
        switch message {
        case .recording(let status):
            guard !isClosing else { return }
            self.status = status
            recording = Recording(activity: status.activity, start: status.start, timerStart: status.date.addingTimeInterval(-status.elapsed),
                                  pausedAt: status.isPaused ? status.date : nil)
            settle()
        case .readings(let readings):
            for reading in readings {
                await provider?.receive(HeartRateSample(timestamp: reading.date, bpm: reading.bpm, sourceID: Self.device.sourceID, origin: .healthKitImport))
            }
        case .saved, .notSaved, .joined, .discard: break
        }
    }

    /// Decides whose workout this is: the one that runs here, one that ended here while the watch could not hear it, or its own.
    private func settle() {
        guard let services, let status else { return }
        if let local = services.workouts.session,
           status.workoutID.map({ $0 == local.id }) ?? (local.activity.healthActivity == status.activity.healthActivity) {
            var shared = services.preferences.shared(local.id) ?? SharedWorkout(id: local.id, activity: local.activity, start: local.start)
            shared.hasJoined = true
            services.preferences.keep(shared)
            joinedID = local.id
            send(.joined(local.activity, workoutID: local.id))
            // The iPhone keeps the record, so its state counts, also after a time apart.
            if local.isPaused != (recording?.pausedAt != nil) { ask(toPause: local.isPaused) }
        } else if let ended = services.preferences.sharedWorkouts.last(where: { $0.wasMeant(by: status) }) {
            close(ended)
        }
    }

    private func close(_ shared: SharedWorkout) {
        beginClosing()
        // Never joined: the iPhone has dealt with it alone, so the watch must not add a second one.
        if shared.isDiscarded || !shared.hasJoined {
            send(.discard)
        } else {
            session?.stopActivity(with: shared.end)
        }
    }

    private func note(_ copy: SharedWorkout.Copy, for id: UUID) async {
        guard let services, var shared = services.preferences.shared(id) else { return }
        shared.copy = copy
        services.preferences.keep(shared)
        // Still running here: noted when it is stored.
        if shared.end != nil { await noteCopy(of: shared, in: services) }
    }

    private func noteCopy(of shared: SharedWorkout, in services: AppServices) async {
        do {
            if !shared.isDiscarded { try await services.database.markExported(shared.id, as: shared.healthKitID) }
            services.preferences.forgetShared(shared.id)
        } catch { Self.log.error("Copy not noted: \(error.localizedDescription, privacy: .public)") }
    }

    // MARK: - The end of a session

    private func beginClosing() {
        isClosing = true
        recording = nil
        guard let closing = session else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.closingTime)
            guard let self, isClosing, session === closing else { return }
            await forgetSession()
        }
    }

    private func forgetSession() async {
        (session, status, isClosing, wantsPause, joinedID, recording) = (nil, nil, false, nil, nil, nil)
        await provider?.unlink()
        guard asksAfterClosing else { return }
        asksAfterClosing = false
        if let local = services?.workouts.session { askWatch(toStart: local.activity) }
    }

    // MARK: - To the watch

    private func askWatch(toStart activity: ActivityType) {
        let configuration = HKWorkoutConfiguration(activity)
        Task {
            do { try await startWatchApp(store, configuration) } catch { Self.log.error("Watch did not start: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// The session answers with an event. Until then this wish decides, so a quick pause and continuation do not get stuck halfway.
    private func ask(toPause: Bool) {
        guard joinedID != nil, !isClosing, let session else { return }
        if (session.state == .paused) != toPause {
            wantsPause = toPause
            if toPause { session.pause() } else { session.resume() }
        } else if wantsPause != nil {
            wantsPause = toPause
        }
    }

    private func send(_ message: WatchMessage) {
        guard let session, let data = message.data else { return }
        Task {
            do { try await session.send(data) } catch { Self.log.error("Not sent: \(error.localizedDescription, privacy: .public)") }
        }
    }
}

/// The controller tells the watch what the user did on the iPhone.
extension WatchLink: WorkoutCompanion {
    func workoutStarted(_ id: UUID, _ activity: ActivityType, at start: Date) {
        guard let services else { return }
        if session != nil, !isClosing { return settle() }
        guard isAvailable, services.preferences.usesAppleWatch, activity.runsOnWatch else { return }
        services.preferences.keep(SharedWorkout(id: id, activity: activity, start: start))
        if session != nil { asksAfterClosing = true } else { askWatch(toStart: activity) }
    }

    func workoutPaused() { ask(toPause: true) }
    func workoutResumed() { ask(toPause: false) }

    func workoutEnded(_ id: UUID, at end: Date, isDiscarded: Bool) {
        guard let services, var shared = services.preferences.shared(id) else { return }
        shared.end = end
        shared.isDiscarded = isDiscarded
        services.preferences.keep(shared)
        asksAfterClosing = false
        // The watch may have reported while the workout was being stored.
        if shared.copy != .expected { Task { await noteCopy(of: shared, in: services) } }
        guard joinedID == id else { return }
        joinedID = nil
        close(shared)
    }

    func healthKitID(for id: UUID) -> String? { services?.preferences.shared(id)?.healthKitID }
}

private extension SharedWorkout {
    /// Ended here, and the watch has not heard of it. Without an identifier only a session that the iPhone asked for can be meant:
    /// one the user started on the watch is never touched.
    func wasMeant(by status: WatchMessage.Status) -> Bool {
        guard end != nil else { return false }
        if let named = status.workoutID { return named == id }
        return status.isRequested && status.start >= start.addingTimeInterval(-5) && activity.healthActivity == status.activity.healthActivity
    }
}

extension WatchLink {
    enum Event: Sendable {
        case availability(Bool)
        case attached
        case mirrored(any MirroredWorkout)
        case state(HKWorkoutSessionState, Date, any MirroredWorkout)
        case messages([WatchMessage], any MirroredWorkout)
        case disconnected(any MirroredWorkout)
    }

    /// Receives callbacks on whatever queue the system chooses and lines them up.
    fileprivate nonisolated final class Relay: NSObject, HKWorkoutSessionDelegate, WCSessionDelegate, Sendable {
        let events: AsyncStream<Event>
        private let continuation: AsyncStream<Event>.Continuation

        override init() {
            (events, continuation) = AsyncStream.makeStream(of: Event.self)
            super.init()
        }

        func send(_ event: Event) { continuation.yield(event) }

        func workoutSession(_ session: HKWorkoutSession, didChangeTo state: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) { send(.state(state, date, session)) }
        func workoutSession(_ session: HKWorkoutSession, didFailWithError error: any Error) { send(.disconnected(session)) }
        func workoutSession(_ session: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) { send(.messages(data.compactMap { WatchMessage($0) }, session)) }
        func workoutSession(_ session: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) { send(.disconnected(session)) }

        private func note(_ session: WCSession) { send(.availability(session.activationState == .activated && session.isPaired && session.isWatchAppInstalled)) }
        func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) { note(session) }
        func sessionWatchStateDidChange(_ session: WCSession) { note(session) }
        func sessionDidBecomeInactive(_ session: WCSession) {}
        func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    }
}
