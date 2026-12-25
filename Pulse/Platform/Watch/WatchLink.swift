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
    var activityType: HKWorkoutActivityType { get }
    var startDate: Date? { get }
    var state: HKWorkoutSessionState { get }
    func pause()
    func resume()
    func stopActivity(with date: Date?)
    func send(_ data: Data) async throws
}

extension HKWorkoutSession: MirroredWorkout {
    var activity: ActivityType { workoutConfiguration.activity }
    var activityType: HKWorkoutActivityType { workoutConfiguration.activityType }
    func send(_ data: Data) async throws { try await sendToRemoteWorkoutSession(data: data) }
}

/// The iPhone's side of a workout that runs on an Apple Watch. The watch owns the workout session and mirrors it here,
/// which also wakes Pulse in the background.
///
/// Started on the iPhone, or matching a workout that runs here: the iPhone keeps the record, and the watch adds heart rate
/// and saves to Apple Health. Started on the watch alone: the iPhone only shows it, and the record comes from Apple Health.
@Observable
final class WatchLink {
    struct Recording: Equatable {
        var activity: ActivityType
        var start: Date
        /// Start of a clock without the pauses.
        var timerStart: Date
        var pausedAt: Date?
    }

    /// Marks a workout whose copy in Apple Health belongs to the watch, until the watch tells its identifier. It stays if the
    /// watch cannot tell: a workout too many in Apple Health would be worse than one whose copy Pulse does not know.
    static let pendingExport = "watch"
    static let device = WearableDevice(id: UUID(uuidString: "5A1C0F0E-3D43-4B0C-9A53-0E9A5C6B7D21") ?? UUID(), name: "Apple Watch", kind: .appleWatch,
                                       capabilities: [.liveHeartRate], reconnectsAutomatically: false)

    /// A workout on the watch, whoever keeps its record.
    private(set) var recording: Recording?
    /// Pulse is installed on a paired watch.
    private(set) var isAvailable = false
    /// The workout on this iPhone that the watch takes part in.
    private(set) var joinedID: UUID?

    private static let log = Logger(subsystem: "Pulse", category: "watch")
    @ObservationIgnored private let store = HKHealthStore()
    @ObservationIgnored private let relay = Relay()
    @ObservationIgnored private var session: (any MirroredWorkout)?
    @ObservationIgnored private var consumer: Task<Void, Never>?
    @ObservationIgnored private weak var services: AppServices?
    /// Joined workouts whose saved copy the watch has not reported yet.
    @ObservationIgnored private var lastJoinedID: UUID?
    @ObservationIgnored private let startWatchApp: (HKHealthStore, HKWorkoutConfiguration) async throws -> Void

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

    /// Follows the data that is open now. The demo never hears from a real watch.
    func attach(_ services: AppServices?) {
        self.services = services?.isDemo == true ? nil : services
        self.services?.workouts.companion = self
        guard consumer == nil else { return }
        let events = relay.events
        // One at a time and in order: a reading must not overtake the start it belongs to.
        consumer = Task { [weak self] in
            for await event in events { await self?.handle(event) }
        }
    }

    func handle(_ event: Event) async {
        switch event {
        case .availability(let isAvailable):
            self.isAvailable = isAvailable
        case .mirrored(let session):
            self.session = session
            let start = session.startDate ?? .now
            // The same workout again after a lost connection keeps its clock.
            if recording?.start != start { recording = Recording(activity: session.activity, start: start, timerStart: start) }
            await beginReceiving()
            join()
        case .state(let state, let date): await follow(state, at: date)
        case .messages(let messages): for message in messages { await receive(message) }
        case .disconnected: await end()
        }
    }

    private func beginReceiving() async {
        guard let services, let provider else { return }
        do { try await services.database.upsert(source: Self.device.source) } catch { Self.log.error("Source not stored: \(error.localizedDescription, privacy: .public)") }
        await provider.link(Self.device)
    }

    /// The iPhone's workout and the one on the watch are the same if they are of the same kind.
    private func join() {
        guard let session, let local = services?.workouts.session, local.activity.healthActivity == session.activityType else { return }
        joinedID = local.id
        lastJoinedID = local.id
        send(.joined(local.activity))
        if local.isPaused, session.state == .running { session.pause() }
    }

    private func follow(_ state: HKWorkoutSessionState, at date: Date) async {
        switch state {
        case .paused where recording?.pausedAt == nil:
            recording?.pausedAt = date
            if joinedID != nil { services?.workouts.pause(at: date) }
        case .running:
            if let from = recording?.pausedAt {
                recording?.timerStart.addTimeInterval(date.timeIntervalSince(from))
                recording?.pausedAt = nil
            }
            if joinedID != nil { services?.workouts.resume(at: date) }
        case .stopped:
            if let id = joinedID { await services?.workouts.finish(id, at: date) }
            joinedID = nil
            recording = nil
        case .ended: await end()
        default: break
        }
    }

    private func receive(_ message: WatchMessage) async {
        switch message {
        case .recording(let activity, _): recording?.activity = activity
        case .readings(let readings):
            for reading in readings {
                await provider?.receive(HeartRateSample(timestamp: reading.date, bpm: reading.bpm, sourceID: Self.device.sourceID, origin: .healthKitImport))
            }
        case .saved(let id): await noteExport(id?.uuidString ?? Self.pendingExport)
        case .notSaved: await noteExport(nil)
        case .joined, .discard: break
        }
    }

    /// `nil` lets the iPhone save the workout to Apple Health after all, if the user wants that.
    private func noteExport(_ healthKitID: String?) async {
        guard let id = lastJoinedID, let database = services?.database else { return }
        lastJoinedID = nil
        do { try await database.markExported(id, as: healthKitID) } catch { Self.log.error("Export not noted: \(error.localizedDescription, privacy: .public)") }
    }

    private func end() async {
        session = nil
        joinedID = nil
        recording = nil
        await provider?.unlink()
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
    func workoutStarted(_ activity: ActivityType) {
        guard joinedID == nil else { return }
        // Already running there.
        if session != nil { return join() }
        guard isAvailable, services?.preferences.usesAppleWatch == true, activity.runsOnWatch else { return }
        let configuration = HKWorkoutConfiguration(activity)
        Task {
            do { try await startWatchApp(store, configuration) } catch { Self.log.error("Watch did not start: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func workoutPaused() { if joinedID != nil, session?.state == .running { session?.pause() } }
    func workoutResumed() { if joinedID != nil, session?.state == .paused { session?.resume() } }

    func workoutEnded(isDiscarded: Bool) {
        guard joinedID != nil else { return }
        joinedID = nil
        recording = nil
        if isDiscarded {
            lastJoinedID = nil
            send(.discard)
        } else if session?.state == .running || session?.state == .paused {
            // Ended on the watch otherwise, which is what led here.
            session?.stopActivity(with: .now)
        }
    }

    func savesToHealth(_ id: UUID) -> Bool { lastJoinedID == id }
}

extension WatchLink {
    enum Event: Sendable {
        case availability(Bool)
        case mirrored(any MirroredWorkout)
        case state(HKWorkoutSessionState, Date)
        case messages([WatchMessage])
        case disconnected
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

        func workoutSession(_ session: HKWorkoutSession, didChangeTo state: HKWorkoutSessionState, from: HKWorkoutSessionState, date: Date) { send(.state(state, date)) }
        func workoutSession(_ session: HKWorkoutSession, didFailWithError error: any Error) { send(.disconnected) }
        func workoutSession(_ session: HKWorkoutSession, didReceiveDataFromRemoteWorkoutSession data: [Data]) { send(.messages(data.compactMap { WatchMessage($0) })) }
        func workoutSession(_ session: HKWorkoutSession, didDisconnectFromRemoteDeviceWithError error: (any Error)?) { send(.disconnected) }

        private func note(_ session: WCSession) { send(.availability(session.activationState == .activated && session.isPaired && session.isWatchAppInstalled)) }
        func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: (any Error)?) { note(session) }
        func sessionWatchStateDidChange(_ session: WCSession) { note(session) }
        func sessionDidBecomeInactive(_ session: WCSession) {}
        func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    }
}
