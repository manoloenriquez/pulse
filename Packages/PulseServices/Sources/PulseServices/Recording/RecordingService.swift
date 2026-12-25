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
    private var knownDevices: [UUID: WearableDevice] = [:]
    private var consumer: Task<Void, Never>?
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
        consumer = Task { [weak self] in
            for await update in updates {
                guard let self else { return }
                await self.handle(update)
            }
            await self?.write()
        }
        do {
            let devices = try await database.devices()
            knownDevices = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            await provider.start(remembering: devices)
        } catch {
            Self.log.error("Could not load remembered devices: \(error.localizedDescription, privacy: .public)")
            await provider.start(remembering: [])
        }
    }

    public func stop() async {
        let last = consumer
        consumer = nil
        last?.cancel()
        // An update may still be on its way to the store.
        await last?.value
        await write()
    }

    /// Stores everything collected so far, including intervals the sensor session is still assembling.
    public func flush() async {
        await provider.flush()
        // The flushed run arrives through the update stream; give the consumer a turn before writing.
        await Task.yield()
        await write()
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
        case .discovered, .invalidMeasurement:
            break
        }
    }

    private func remember(_ device: WearableDevice) async {
        knownDevices[device.id] = device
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
