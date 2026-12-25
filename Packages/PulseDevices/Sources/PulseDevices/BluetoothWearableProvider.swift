import Dispatch
import Foundation
import PulseCore

/// Connects to a heart rate sensor through the standard Bluetooth Heart Rate Service.
///
/// **Isolation.** The actor's executor *is* the serial queue on which CoreBluetooth delivers its callbacks.
/// A callback therefore already runs with the actor's isolation, which `assumeIsolated` verifies at run
/// time. State changes happen in the order events arrive, with no hop in between, and no
/// `@unchecked Sendable` is needed.
///
/// Thread Sanitizer reports races between callbacks and actor calls here (Swift 6.4). They are false: it
/// does not see that Swift jobs and Dispatch blocks on the same serial queue are ordered. An actor with a
/// single counter gives the same report, while 200,000 mixed operations on it never overlap.
///
/// **Permission.** The CoreBluetooth manager is what triggers the system prompt, so it is created only by
/// `startScan`, `connect(to:)`, or `start(remembering:)` when there is a device to reconnect to.
///
/// **Background.** Create the provider and call `start(remembering:)` early in every launch, including
/// background launches. iOS hands a restored connection back only once the manager exists again.
/// Reconnecting relies on requests that stay pending with iOS, not on keeping the app awake.
///
/// Keep one instance per process. iOS does not support two managers with one restoration identifier.
public actor BluetoothWearableProvider: WearableProvider {
    typealias CentralFactory = @Sendable (DispatchQueue, @escaping (CentralEvent) -> Void) -> any BluetoothCentral

    private nonisolated let queue: DispatchSerialQueue
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private nonisolated let broadcaster = UpdateBroadcaster()
    private let makeCentral: CentralFactory
    private let authorization: @Sendable () -> BluetoothAuthorization
    private let now: @Sendable () -> Date

    private var session: WearableSession
    private var central: (any BluetoothCentral)?
    /// The only timer. While readings arrive it wakes at most once per silence timeout.
    private var watchdog: Task<Void, Never>?
    /// Events that arrived while another was being handled.
    private var backlog: [CentralEvent] = []
    private var isHandlingEvent = false

    public init(restorationIdentifier: String = "pulse.central") {
        self.init(
            makeCentral: { queue, send in
                CoreBluetoothCentral(queue: queue, restorationIdentifier: restorationIdentifier, send: send)
            },
            authorization: { CoreBluetoothCentral.authorization }, now: { Date() },
            configuration: .init(jitterSeed: .random(in: .min ... .max)))
    }

    init(makeCentral: @escaping CentralFactory, authorization: @escaping @Sendable () -> BluetoothAuthorization,
         now: @escaping @Sendable () -> Date, configuration: WearableSession.Configuration) {
        queue = DispatchSerialQueue(label: "pulse.bluetooth")
        self.makeCentral = makeCentral
        self.authorization = authorization
        self.now = now
        session = WearableSession(configuration: configuration)
    }

    deinit { watchdog?.cancel() }

    // MARK: - WearableProvider

    public nonisolated func updates() -> AsyncStream<WearableUpdate> { broadcaster.stream() }

    public func start(remembering devices: [WearableDevice]) {
        checkAuthorization()
        apply(session.start(remembering: devices, at: now()))
        if session.needsBluetooth { activate() }
    }

    public func startScan() {
        checkAuthorization()
        apply(session.startScan(at: now()))
        activate()
    }

    public func stopScan() { apply(session.stopScan(at: now())) }

    public func connect(to id: UUID) {
        checkAuthorization()
        apply(session.connect(to: id, at: now()))
        activate()
    }

    public func disconnect() { apply(session.disconnect(at: now())) }
    public func forget(_ id: UUID) { apply(session.forget(id, at: now())) }
    public func flush(_ marker: UUID) { broadcaster.send(session.flush() + [.flushed(marker)]) }
    public func snapshot() -> WearableSnapshot { session.snapshot }
    public func diagnostics() -> DiagnosticsReport { session.report(at: now()) }

    // MARK: - Private

    /// Reading the authorization does not prompt. Once the manager exists, it reports changes itself.
    private func checkAuthorization() {
        if central == nil { receive(.link(.authorizationChanged(authorization()))) }
    }

    private func activate() {
        guard central == nil else { return }
        central = makeCentral(queue) { [weak self] event in
            // CoreBluetooth calls on `queue`; `perform` calls from the actor itself. Both are this actor's executor.
            self?.assumeIsolated { $0.receive(event) }
        }
    }

    /// Handles events strictly one after another. A command can produce an event before `perform` returns,
    /// and that event must wait until the remaining commands are carried out.
    private func receive(_ event: CentralEvent) {
        backlog.append(event)
        drainBacklog()
    }

    private func drainBacklog() {
        while !isHandlingEvent, !backlog.isEmpty {
            apply(session.handle(backlog.removeFirst(), at: now()))
        }
    }

    private func apply(_ output: WearableSession.Output) {
        isHandlingEvent = true
        broadcaster.send(output.updates)
        for command in output.commands {
            switch command {
            case .wake(let date): wake(at: date)
            case .cancelWake: watchdog?.cancel()
            default: central?.perform(command)
            }
        }
        isHandlingEvent = false
        drainBacklog()
    }

    private func wake(at date: Date) {
        watchdog?.cancel()
        let delay = max(0, date.timeIntervalSince(now()))
        watchdog = Task { [weak self] in
            // Tolerance lets iOS combine this wake with others.
            guard (try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(min(1, delay / 10)))) != nil
            else { return }
            await self?.watchdogFired()
        }
    }

    private func watchdogFired() {
        // A cancelled wake may already have been on its way.
        guard !Task.isCancelled else { return }
        receive(.link(.timerFired))
    }
}
