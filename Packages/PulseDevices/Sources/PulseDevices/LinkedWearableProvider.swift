import Foundation
import PulseCore

/// Adds a device that sends its heart rate in its own way, such as an Apple Watch running a workout, to another provider.
///
/// One source is live at a time, as everywhere in Pulse. A sensor that is already sending wins, because it was connected
/// on purpose and usually measures better during exercise.
public actor LinkedWearableProvider: WearableProvider {
    /// Heart rate that arrives in groups or with a short delay still counts as current for this long.
    private static let staleAfter: TimeInterval = 20

    public nonisolated let base: any WearableProvider
    private nonisolated let broadcaster = UpdateBroadcaster()
    private var forwarding: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var baseSnapshot = WearableSnapshot()
    private var linked: WearableSnapshot?

    public init(base: any WearableProvider) {
        self.base = base
        let updates = base.updates()
        Task { await self.forward(updates) }
    }

    deinit {
        forwarding?.cancel()
        expiry?.cancel()
    }

    private func forward(_ updates: AsyncStream<WearableUpdate>) {
        forwarding = Task { [weak self] in
            for await update in updates { await self?.pass(on: update) }
        }
    }

    private func pass(on update: WearableUpdate) {
        guard case .snapshot(let snapshot) = update else { return broadcaster.send([update]) }
        baseSnapshot = snapshot
        broadcaster.send([.snapshot(current)])
    }

    private var isSensorLive: Bool { baseSnapshot.connection == .receiving && baseSnapshot.freshness == .live }

    private var current: WearableSnapshot {
        guard var linked, !isSensorLive else { return baseSnapshot }
        linked.isScanning = baseSnapshot.isScanning
        return linked
    }

    // MARK: - The linked device

    public func link(_ device: WearableDevice) {
        linked = WearableSnapshot(connection: .connected, device: device)
        broadcaster.send([.snapshot(current)])
    }

    /// Ignored without a linked device, and while a sensor is live.
    public func receive(_ sample: HeartRateSample, at now: Date = Date()) {
        guard linked != nil else { return }
        linked?.lastMeasurementAt = sample.timestamp
        linked?.device?.lastMeasurementAt = sample.timestamp
        let age = now.timeIntervalSince(sample.timestamp)
        if age < Self.staleAfter {
            linked?.connection = .receiving
            linked?.freshness = .live
            expire(after: Self.staleAfter - max(0, age))
        }
        guard !isSensorLive else { return }
        broadcaster.send([.snapshot(current), .heartRate(sample)])
    }

    public func unlink() {
        guard linked != nil else { return }
        linked = nil
        expiry?.cancel()
        broadcaster.send([.snapshot(current)])
    }

    private func expire(after seconds: TimeInterval) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
            await self?.markStale()
        }
    }

    private func markStale() {
        linked?.freshness = .stale
        broadcaster.send([.snapshot(current)])
    }

    // MARK: - WearableProvider

    public nonisolated func updates() -> AsyncStream<WearableUpdate> { broadcaster.stream() }
    public func start(remembering devices: [WearableDevice]) async { await base.start(remembering: devices) }
    public func startScan() async { await base.startScan() }
    public func stopScan() async { await base.stopScan() }
    public func connect(to id: UUID) async { await base.connect(to: id) }
    public func disconnect() async { await base.disconnect() }
    public func forget(_ id: UUID) async { await base.forget(id) }
    /// The marker passes through the same queue as everything before it, so it still arrives last.
    public func flush(_ marker: UUID) async { await base.flush(marker) }
    public func snapshot() async -> WearableSnapshot { current }
    public func diagnostics() async -> DiagnosticsReport { await base.diagnostics() }
}
