import Foundation
import PulseCore

/// A wearable that exists only in software. It feeds real GATT payload bytes through the same session as
/// `BluetoothWearableProvider`, and is reproducible: the same scenario, seed, start date and calls
/// give the same updates, record IDs included.
public actor SimulatedWearableProvider: WearableProvider {
    public enum Pace: Hashable, Sendable {
        /// Follows the clock, `speed` times faster than real life. For demos.
        case realTime(speed: Double)
        /// Time stands still until `advance(by:)`, which returns as soon as the work is done. For tests and previews.
        case manual
    }

    public nonisolated let scenario: SimulationScenario
    /// The one sensor this provider can find.
    public nonisolated let deviceID: UUID

    private nonisolated let broadcaster = UpdateBroadcaster()
    private let pace: Pace
    private let startDate: Date
    private let startInstant = ContinuousClock.now

    private var peripheral: SimulatedPeripheral
    private var session: WearableSession
    private var isActive = false
    /// Virtual seconds since `startDate`.
    private var time = 0.0
    private var wakeTime: Double?
    private var runner: Task<Void, Never>?

    public init(scenario: SimulationScenario = .steady, seed: UInt64 = 1, startDate: Date = Date(),
                pace: Pace = .realTime(speed: 1)) {
        self.scenario = scenario
        self.pace = if case .realTime(let speed) = pace { .realTime(speed: max(speed, 0.01)) } else { pace }
        self.startDate = startDate
        var generator = SeededGenerator(seed: seed)
        peripheral = SimulatedPeripheral(scenario: scenario, seed: generator.next())
        deviceID = peripheral.id
        session = WearableSession(configuration: .init(
            origin: .simulation, fixedKind: .simulated, identifiers: .seeded(generator.next()),
            jitterSeed: generator.next()))
        // A simulation needs no permission, but can show what happens without one.
        _ = session.handle(.link(.authorizationChanged(scenario == .accessDenied ? .denied : .allowed)), at: startDate)
    }

    deinit { runner?.cancel() }

    // MARK: - WearableProvider

    public nonisolated func updates() -> AsyncStream<WearableUpdate> { broadcaster.stream() }

    public func start(remembering devices: [WearableDevice]) {
        catchUp()
        apply(session.start(remembering: devices, at: date))
        if session.needsBluetooth { activate() }
        resume()
    }

    public func startScan() {
        catchUp()
        apply(session.startScan(at: date))
        activate()
        resume()
    }

    public func stopScan() {
        catchUp()
        apply(session.stopScan(at: date))
        resume()
    }

    public func connect(to id: UUID) {
        catchUp()
        apply(session.connect(to: id, at: date))
        activate()
        resume()
    }

    public func disconnect() {
        catchUp()
        apply(session.disconnect(at: date))
        resume()
    }

    public func forget(_ id: UUID) {
        catchUp()
        apply(session.forget(id, at: date))
        resume()
    }

    public func flush(_ marker: UUID) { broadcaster.send(session.flush() + [.flushed(marker)]) }
    public func snapshot() -> WearableSnapshot { session.snapshot }
    public func diagnostics() -> DiagnosticsReport { session.report(at: date) }

    // MARK: - Time

    /// Moves virtual time forward and delivers everything that happens on the way, without waiting.
    /// Does nothing when following the real clock.
    public func advance(by seconds: TimeInterval) {
        guard pace == .manual, seconds > 0 else { return }
        run(until: time + seconds)
    }

    /// Acts as the system would when the user switches Bluetooth off or on.
    public func setBluetooth(isOn: Bool) {
        catchUp()
        peripheral.setRadio(isOn: isOn, at: time)
        apply(session.handle(.link(.powerChanged(isOn ? .on : .off)), at: date))
        resume()
    }

    /// Lets heart rate follow a workout in the demo.
    public func setExercising(_ isExercising: Bool) {
        catchUp()
        peripheral.setExercising(isExercising, at: time)
        resume()
    }

    private var date: Date { startDate.addingTimeInterval(time) }

    private func activate() {
        guard !isActive else { return }
        isActive = true
        apply(session.handle(.link(.powerChanged(scenario == .bluetoothOff ? .off : .on)), at: date))
    }

    private func run(until end: Double) {
        while true {
            if let wakeTime, wakeTime <= min(end, peripheral.nextTime ?? .infinity) {
                self.wakeTime = nil
                time = max(time, wakeTime)
                apply(session.handle(.link(.timerFired), at: date))
            } else if let next = peripheral.next(until: end) {
                time = max(time, next.time)
                for event in next.events { apply(session.handle(event, at: date)) }
            } else {
                break
            }
        }
        time = max(time, end)
    }

    private func apply(_ output: WearableSession.Output) {
        broadcaster.send(output.updates)
        for command in output.commands {
            switch command {
            case .wake(let date): wakeTime = date.timeIntervalSince(startDate)
            case .cancelWake: wakeTime = nil
            default: peripheral.perform(command, at: time)
            }
        }
    }

    // MARK: - Following the clock

    private func catchUp() {
        guard case .realTime(let speed) = pace else { return }
        let elapsed = startInstant.duration(to: .now) / .seconds(1)
        run(until: elapsed * speed)
    }

    /// Sleeps until the next thing happens.
    private func resume() {
        guard case .realTime(let speed) = pace else { return }
        runner?.cancel()
        runner = nil
        guard let next = [peripheral.nextTime, wakeTime].compactMap(\.self).min() else { return }
        let deadline = startInstant.advanced(by: .seconds(next / speed))
        runner = Task { [weak self] in
            guard (try? await Task.sleep(until: deadline, clock: .continuous)) != nil else { return }
            await self?.tick()
        }
    }

    private func tick() {
        guard !Task.isCancelled else { return }
        catchUp()
        resume()
    }
}
