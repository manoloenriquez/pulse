import Foundation
import OSLog
import PulseCore
import PulseDevices
import PulseStore

/// Writes everything a sensor delivers to the store, in small batches.
///
/// Batching keeps the disk quiet overnight. At most `batchInterval` seconds of readings can be lost if
/// the app is terminated without warning; `flush()` closes that window when the app leaves the foreground.
public actor RecordingService {
    private static let log = Logger(subsystem: "Pulse", category: "recording")
    /// One hour of readings. Beyond this the oldest are dropped, so a full disk cannot exhaust memory.
    private static let maximumPending = 3_600

    private let database: PulseDatabase
    private let provider: any WearableProvider
    private let batchInterval: TimeInterval

    private var pendingHeartRate: [HeartRateSample] = []
    private var pendingRuns: [RRRun] = []
    private var lastWrite = Date.distantPast
    private var consumer: Task<Void, Never>?
    private var isConsuming = false
    /// Callers waiting until everything sent before their marker is stored.
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    private let savingChanged: @Sendable (Bool) -> Void
    /// False after a failed write, for example when the iPhone is full, until the readings held back are stored.
    public private(set) var isSaving = true {
        didSet { if isSaving != oldValue { savingChanged(isSaving) } }
    }

    /// `savingChanged` is called when saving starts to fail and when it works again.
    public init(database: PulseDatabase, provider: any WearableProvider, batchInterval: TimeInterval = 10,
                savingChanged: @escaping @Sendable (Bool) -> Void = { _ in }) {
        self.savingChanged = savingChanged
        self.database = database
        self.provider = provider
        self.batchInterval = batchInterval
    }

    deinit { consumer?.cancel() }

    /// Starts consuming before the provider starts, so no early reading is missed.
    public func start() async {
        guard consumer == nil else { return }
        let updates = provider.updates()
        isConsuming = true
        consumer = Task { [weak self] in
            for await update in updates {
                guard let self else { return }
                await self.handle(update)
            }
            await self?.consumerEnded()
        }
        do {
            let devices = try await database.devices()
            await provider.start(remembering: devices)
        } catch {
            Self.log.error("Could not load remembered devices: \(error.localizedDescription, privacy: .public)")
            await provider.start(remembering: [])
        }
    }

    /// Stores what the sensor has delivered so far, then stops listening.
    public func stop() async {
        await flush()
        let last = consumer
        consumer = nil
        last?.cancel()
        // An update may still be on its way to the store.
        await last?.value
        await write()
    }

    /// Stores everything collected so far, including intervals the sensor session is still assembling.
    /// Returns after the consumer has worked through every update that was sent before.
    public func flush() async {
        guard isConsuming else { return await write() }
        let marker = UUID()
        await withCheckedContinuation { continuation in
            waiting[marker] = continuation
            Task { [provider] in await provider.flush(marker) }
        }
    }

    /// Removes a sensor. Nothing it sent before can arrive in the store afterwards.
    public func forget(_ id: UUID, deletingData: Bool) async throws {
        await provider.forget(id)
        await flush()
        if deletingData {
            // Still here only if they could not be stored.
            let source = SourceID.bluetooth(id)
            pendingHeartRate.removeAll { $0.sourceID == source }
            pendingRuns.removeAll { $0.sourceID == source }
        }
        try await database.deleteDevice(id: id, deleteData: deletingData)
    }

    private func consumerEnded() async {
        isConsuming = false
        // The store refuses writes from a cancelled task. `stop()` writes what is left.
        if !Task.isCancelled { await write() }
        for continuation in waiting.values { continuation.resume() }
        waiting = [:]
    }

    func handle(_ update: WearableUpdate) async {
        switch update {
        case .heartRate(let sample):
            pendingHeartRate.append(sample)
            if sample.timestamp.timeIntervalSince(lastWrite) >= batchInterval { await write() }
        case .heartbeatIntervals(let run):
            pendingRuns.append(run)
            await write()
        case .gapClosed(let gap):
            await write()
            await attempt("gap") { try await self.database.insert(gap: gap) }
        case .deviceUpdated(let device):
            await remember(device)
        case .snapshot(let snapshot):
            if snapshot.freshness != .live { await write() }
        case .flushed(let marker):
            await write()
            waiting.removeValue(forKey: marker)?.resume()
        case .discovered, .invalidMeasurement:
            break
        }
    }

    private func remember(_ device: WearableDevice) async {
        await attempt("device") {
            try await self.database.upsert(source: device.source)
            try await self.database.upsert(device: device)
        }
    }

    private func write() async {
        guard !pendingHeartRate.isEmpty || !pendingRuns.isEmpty else { return }
        // Take the batch before suspending: readings that arrive meanwhile belong to the next one.
        let samples = pendingHeartRate, runs = pendingRuns
        pendingHeartRate = []
        pendingRuns = []
        lastWrite = samples.last?.timestamp ?? lastWrite
        var isStored = true
        do {
            if !samples.isEmpty { _ = try await database.insert(heartRate: samples) }
        } catch {
            keep(&pendingHeartRate, samples)
            failed("heart rate", error)
            isStored = false
        }
        do {
            if !runs.isEmpty { try await database.insert(rr: runs) }
        } catch {
            keep(&pendingRuns, runs)
            failed("intervals", error)
            isStored = false
        }
        isSaving = isStored
    }

    /// Puts an unsaved batch back in front, oldest first. Inserts are idempotent, so retrying is safe.
    private func keep<T>(_ pending: inout [T], _ batch: [T]) {
        pending = Array((batch + pending).suffix(Self.maximumPending))
    }

    private func attempt(_ what: String, _ work: () async throws -> Void) async {
        do { try await work() } catch { failed(what, error) }
    }

    private func failed(_ what: String, _ error: any Error) {
        Self.log.error("Could not store \(what, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
}
