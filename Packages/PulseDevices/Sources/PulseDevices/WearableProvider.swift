import Foundation
import PulseCore
import Synchronization

/// Whether readings are current. Separate from `ConnectionState`, because a link can be up while no data arrives.
public enum DataFreshness: String, Hashable, Sendable, Codable {
    /// Nothing received from this device yet.
    case none
    case live
    /// The latest reading is old. Never show it as the current heart rate.
    case stale
}

public struct WearableSnapshot: Hashable, Sendable {
    public var connection: ConnectionState
    /// Can be true next to any connection state, for example while adding a second sensor.
    public var isScanning: Bool
    public var freshness: DataFreshness
    /// The device being used or reached. After a deliberate disconnect, the one last used.
    public var device: WearableDevice?
    public var contact: SensorContact
    public var lastMeasurementAt: Date?
    /// When heartbeat intervals last arrived.
    public var lastIntervalAt: Date?

    public init(connection: ConnectionState = .idle, isScanning: Bool = false, freshness: DataFreshness = .none,
                device: WearableDevice? = nil, contact: SensorContact = .notSupported,
                lastMeasurementAt: Date? = nil, lastIntervalAt: Date? = nil) {
        self.connection = connection
        self.isScanning = isScanning
        self.freshness = freshness
        self.device = device
        self.contact = contact
        self.lastMeasurementAt = lastMeasurementAt
        self.lastIntervalAt = lastIntervalAt
    }

    /// The snapshot without the values that change with every reading.
    var withoutReadingTimes: WearableSnapshot {
        var copy = self
        copy.lastMeasurementAt = nil
        copy.lastIntervalAt = nil
        copy.device?.lastMeasurementAt = nil
        return copy
    }
}

public struct DiscoveredWearable: Hashable, Sendable, Identifiable {
    public let id: UUID
    public var name: String
    public var kind: SourceKind
    /// Signal strength in dBm. Nil for a sensor that is already connected to this iPhone.
    public var signalStrength: Int?
    /// Another app, or iOS itself, already has this sensor connected. Pulse can use it as well.
    public var isConnectedToPhone: Bool

    public init(id: UUID, name: String, kind: SourceKind, signalStrength: Int? = nil, isConnectedToPhone: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.signalStrength = signalStrength
        self.isConnectedToPhone = isConnectedToPhone
    }
}

/// A packet that decoded but held no usable heart rate. Reported so that it can be counted and explained.
public struct InvalidMeasurement: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case heartRate(HeartRateMeasurement.Validity)
        case malformed(HeartRateParseError)
    }

    public var timestamp: Date
    public var sourceID: SourceID
    public var reason: Reason
}

public enum WearableUpdate: Hashable, Sendable {
    /// Sent when anything but the time of the latest reading changes.
    case snapshot(WearableSnapshot)
    /// Every sensor found by the current scan.
    case discovered([DiscoveredWearable])
    case heartRate(HeartRateSample)
    case heartbeatIntervals(RRRun)
    /// Readings are back after an interruption.
    case gapClosed(RecordingGap)
    /// Name, details, battery, capabilities or reconnection preference changed. Also sent about once a
    /// minute while recording, so that `lastMeasurementAt` can be saved. Safe to upsert.
    case deviceUpdated(WearableDevice)
    case invalidMeasurement(InvalidMeasurement)
    /// Everything collected before the call to `flush(_:)` with this marker has been sent.
    case flushed(UUID)
}

public protocol WearableProvider: Sendable {
    /// Each call returns an independent stream that begins with the current snapshot.
    ///
    /// Buffering is unbounded: a slow consumer never loses a sample or an R-R run, because either would
    /// leave a silent hole in the record. At about one small value per second, a consumer that stops
    /// reading for a whole night holds a few megabytes. Cancel the consuming task to release it.
    func updates() -> AsyncStream<WearableUpdate>

    /// Tells the provider which devices were used before, and reconnects to the most recent one that
    /// still reconnects automatically. Without one, nothing happens and no permission is requested.
    func start(remembering devices: [WearableDevice]) async
    func startScan() async
    func stopScan() async
    func connect(to id: UUID) async
    /// A deliberate disconnect. The device will not reconnect until `connect(to:)` is called.
    func disconnect() async
    func forget(_ id: UUID) async
    /// Hands out heartbeat intervals that are still being collected, without interrupting the recording.
    /// Call it when the app moves to the background, so that termination loses as little as possible.
    /// Ends with `.flushed(marker)`, so a consumer knows when it has seen everything.
    func flush(_ marker: UUID) async

    func snapshot() async -> WearableSnapshot
    func diagnostics() async -> DiagnosticsReport
}

extension WearableProvider {
    public func flush() async { await flush(UUID()) }
}

/// Delivers every update to every stream, in order.
final class UpdateBroadcaster: Sendable {
    private struct State {
        var continuations: [UUID: AsyncStream<WearableUpdate>.Continuation] = [:]
        var snapshot = WearableSnapshot()
    }

    private let state = Mutex(State())

    func stream() -> AsyncStream<WearableUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: WearableUpdate.self, bufferingPolicy: .unbounded)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            // Hold the removed continuation until the lock is released.
            let removed = self?.state.withLock { $0.continuations.removeValue(forKey: id) }
            _ = removed
        }
        // One critical section, so no update can fall between the first snapshot and the ones that follow.
        state.withLock {
            continuation.yield(.snapshot($0.snapshot))
            $0.continuations[id] = continuation
        }
        return stream
    }

    func send(_ updates: [WearableUpdate]) {
        guard !updates.isEmpty else { return }
        state.withLock { state in
            for update in updates {
                if case .snapshot(let snapshot) = update { state.snapshot = snapshot }
                for continuation in state.continuations.values { continuation.yield(update) }
            }
        }
    }

    deinit {
        let continuations = state.withLock { $0.continuations.values.map(\.self) }
        continuations.forEach { $0.finish() }
    }
}
