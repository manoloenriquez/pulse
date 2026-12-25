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
/// names its session, both sides name the workout they mean, whatever matters is repeated until the other side shows that it
/// arrived, and `SharedWorkout` remembers what is still open.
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
    /// Longer than the watch takes to save. After so much silence a session that never reported its end is forgotten.
    private static let closingTime: Duration = .seconds(20)

    private static let retryTime: Duration = .seconds(2)

    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private let relay = Relay()
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let startWatchApp: (HKHealthStore, HKWorkoutConfiguration) async throws -> Void
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private weak var services: AppServices?

    @ObservationIgnored private var session: (any MirroredWorkout)?
    /// What the watch said about the session. Nothing is decided before that.
    @ObservationIgnored private var status: WatchMessage.Status?
    /// Ended on one side and not yet on the other. Nothing may join it any more.
    @ObservationIgnored private var isClosing = false
    /// What the watch was told to end, until it does.
    @ObservationIgnored private var closing: SharedWorkout?
    @ObservationIgnored private var lastHeard = ContinuousClock.now
    /// The last pause or continuation asked for here that the session has not confirmed.
    @ObservationIgnored private var wantsPause: Bool?
    /// A workout began while the previous session was closing.
    @ObservationIgnored private var asksAfterClosing = false

    init(preferences: Preferences, startWatchApp: @escaping (HKHealthStore, HKWorkoutConfiguration) async throws -> Void = { try await $0.startWatchApp(toHandle: $1) }) {
        self.preferences = preferences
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
            (status, isClosing, closing, wantsPause, joinedID, lastHeard) = (nil, false, nil, nil, nil, .now)
            await beginReceiving()
        case .state(let state, let date, let session):
            if session === self.session { await follow(state, at: date) }
        case .messages(let messages, let session):
            for message in messages { await receive(message, from: session) }
        case .delivered(let message):
            if case .ended(let id, let date, let copy) = message { await workoutEndedOnWatch(id, at: date, copy: copy) }
        case .disconnected(let session):
            if session === self.session { await forgetSession() }
        }
    }

    /// The data was exchanged, or opened after the watch had already called.
    private func resumeAfterAttaching() async {
        guard let services else { return }
        for shared in preferences.sharedWorkouts {
            if let end = shared.endOnWatch { await endHere(shared.id, at: end, in: services) }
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
            let id = joinedID ?? status?.workoutID
            joinedID = nil
            beginClosing()
            closing = nil
            if let id { await workoutEndedOnWatch(id, at: date, copy: nil) }
        case .ended: await forgetSession()
        default: break
        }
    }

    /// Says which workout it means, so it counts even if another session has begun. Arrives up to three times.
    private func workoutEndedOnWatch(_ id: UUID, at date: Date, copy: WatchMessage.Copy?) async {
        guard var shared = preferences.shared(id) else { return }
        shared.copy = copy ?? shared.copy
        if shared.end == nil { shared.endOnWatch = shared.endOnWatch ?? date }
        preferences.keep(shared)
        // Without the data, `resumeAfterAttaching` does the rest.
        guard let services else { return }
        if shared.end == nil { await endHere(id, at: date, in: services) } else if copy != nil { await noteCopy(of: shared, in: services) }
    }

    private func endHere(_ id: UUID, at date: Date, in services: AppServices) async {
        // Otherwise the average would miss the last readings.
        await services.recorder.flush()
        await services.workouts.finish(id, at: date)
    }

    private func receive(_ message: WatchMessage, from sender: any MirroredWorkout) async {
        if case .ended(let id, let date, let copy) = message { return await workoutEndedOnWatch(id, at: date, copy: copy) }
        if session == nil, [.running, .paused].contains(sender.state) {
            // Given up as lost, but it is still going. Without its description nothing is decided.
            await handle(.mirrored(sender))
            send(.describe)
        }
        guard sender === session else { return }
        lastHeard = .now
        if isClosing {
            // It still measures, so it has not heard that the workout is over.
            if let closing { tellEnd(of: closing) }
            return
        }
        switch message {
        case .recording(let status):
            self.status = status
            recording = Recording(activity: status.activity, start: status.start, timerStart: status.date.addingTimeInterval(-status.elapsed),
                                  pausedAt: status.isPaused ? status.date : nil)
            settle()
        case .readings(let readings):
            // Not joined yet: the save of an older workout was in the way. Joined, but the watch does not know: tell it again.
            if status != nil, joinedID == nil || status?.workoutID != joinedID { settle() }
            for reading in readings {
                await provider?.receive(HeartRateSample(timestamp: reading.date, bpm: reading.bpm, sourceID: Self.device.sourceID, origin: .healthKitImport))
            }
        case .ended, .joined, .discard, .describe: break
        }
    }

    /// Decides whose workout this is: the one that runs here, one that ended here while the watch could not hear it, or its own.
    private func settle() {
        guard let services, let status, !isClosing else { return }
        if let local = services.workouts.session,
           status.workoutID.map({ $0 == local.id }) ?? (local.activity.healthActivity == status.activity.healthActivity) {
            // While it is being saved, it is settled already that the iPhone writes it to Apple Health. `workoutEnded` goes on from there.
            guard !services.workouts.isEnding else { return }
            var shared = preferences.shared(local.id) ?? SharedWorkout(id: local.id, activity: local.activity, start: local.start)
            if !shared.hasJoined {
                shared.hasJoined = true
                preferences.keep(shared)
                Task { [database = services.database] in
                    do { try await database.noteShared(local.id) } catch { Self.log.error("Not noted: \(error.localizedDescription, privacy: .public)") }
                }
            }
            joinedID = local.id
            if status.workoutID != local.id { send(.joined(local.activity, workoutID: local.id)) }
            // The iPhone keeps the record, so its state counts, also after a time apart.
            if local.isPaused != (recording?.pausedAt != nil) { ask(toPause: local.isPaused) }
        } else if let ended = preferences.sharedWorkouts.last(where: { $0.wasMeant(by: status) }) {
            close(ended)
        }
    }

    private func close(_ shared: SharedWorkout) {
        beginClosing()
        closing = shared
        // The watch ignored the request for the workout that runs here now, because it was busy with this one.
        if let local = services?.workouts.session, preferences.shared(local.id)?.hasJoined == false { asksAfterClosing = true }
        tellEnd(of: shared)
    }

    private func tellEnd(of shared: SharedWorkout) {
        // Never joined: the iPhone has dealt with it alone, so the watch must not add a second one.
        if shared.isDiscarded || !shared.hasJoined {
            send(.discard)
        } else if let session, [.running, .paused].contains(session.state) {
            session.stopActivity(with: shared.end)
        }
    }

    private func noteCopy(of shared: SharedWorkout, in services: AppServices) async {
        do {
            if !shared.isDiscarded { try await services.database.markExported(shared.id, as: shared.healthKitID) }
            preferences.forgetShared(shared.id)
        } catch { Self.log.error("Copy not noted: \(error.localizedDescription, privacy: .public)") }
    }

    // MARK: - The end of a session

    private func beginClosing() {
        recording = nil
        lastHeard = .now
        guard !isClosing, let last = session else { return }
        isClosing = true
        Task { [weak self] in
            while let self, isClosing, session === last {
                let silence = ContinuousClock.now - lastHeard
                if silence >= Self.closingTime { return await forgetSession() }
                try? await Task.sleep(for: Self.closingTime - silence)
            }
        }
    }

    private func forgetSession() async {
        (session, status, isClosing, closing, wantsPause, joinedID, recording) = (nil, nil, false, nil, nil, nil, nil)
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
            do { try await session.send(data) } catch {
                Self.log.error("Not sent: \(error.localizedDescription, privacy: .public)")
                // The watch would go on with a workout that is gone here. Everything else is repeated when the watch speaks.
                guard message == .discard else { return }
                try? await Task.sleep(for: Self.retryTime)
                if session === self.session, closing != nil { send(message) }
            }
        }
    }
}

/// The controller tells the watch what the user did on the iPhone.
extension WatchLink: WorkoutCompanion {
    func workoutStarted(_ id: UUID, _ activity: ActivityType, at start: Date) {
        guard isAvailable, preferences.usesAppleWatch, activity.runsOnWatch else { return settle() }
        preferences.keep(SharedWorkout(id: id, activity: activity, start: start))
        if session == nil { askWatch(toStart: activity) } else if isClosing { asksAfterClosing = true } else { settle() }
    }

    func workoutContinued() { settle() }
    func workoutPaused() { ask(toPause: true) }
    func workoutResumed() { ask(toPause: false) }

    func workoutEnded(_ id: UUID, at end: Date, isDiscarded: Bool) {
        guard let services, var shared = preferences.shared(id) else { return }
        shared.end = end
        shared.endOnWatch = nil
        shared.isDiscarded = isDiscarded
        preferences.keep(shared)
        asksAfterClosing = false
        // The watch may have reported while the workout was being stored.
        if shared.copy != nil { Task { await noteCopy(of: shared, in: services) } }
        guard !isClosing, session != nil else { return }
        // Otherwise the watch connected while this was being saved, or is about to.
        guard joinedID == id || status?.workoutID == id else { return settle() }
        joinedID = nil
        close(shared)
    }

    func healthKitID(for id: UUID) -> String? { preferences.shared(id)?.healthKitID }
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
        /// Arrived on its own, perhaps long after the session.
        case delivered(WatchMessage)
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

        func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
            if let data = info[WatchMessage.userInfoKey] as? Data, let message = WatchMessage(data) { send(.delivered(message)) }
        }
        private func note(_ session: WCSession) { send(.availability(session.activationState == .activated && session.isPaired && session.isWatchAppInstalled)) }
        func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) { note(session) }
        func sessionWatchStateDidChange(_ session: WCSession) { note(session) }
        func sessionDidBecomeInactive(_ session: WCSession) {}
        func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    }
}
