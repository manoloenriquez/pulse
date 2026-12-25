import Foundation
import PulseCore
import PulseDevices

/// The sensor as the screens see it: link state, nearby devices and the current reading.
@Observable
final class LiveMonitor {
    struct Reading: Hashable {
        var date: Date
        var bpm: Double
    }

    let provider: any WearableProvider
    private(set) var snapshot = WearableSnapshot()
    private(set) var discovered: [DiscoveredWearable] = []
    private(set) var latest: Reading?
    /// The last ten minutes, for the live trace.
    private(set) var recent: [Reading] = []
    /// False while the readings cannot be written, which in practice means that the iPhone is full.
    var isSaving = true

    @ObservationIgnored private var consumer: Task<Void, Never>?

    init(provider: any WearableProvider) { self.provider = provider }
    isolated deinit { consumer?.cancel() }

    /// The current heart rate, or `nil` when the last reading is too old to be called current.
    var heartRate: Double? { snapshot.freshness == .live ? latest?.bpm : nil }

    func start() {
        guard consumer == nil else { return }
        let updates = provider.updates()
        consumer = Task { [weak self] in
            for await update in updates { self?.apply(update) }
        }
    }

    private func apply(_ update: WearableUpdate) {
        switch update {
        case .snapshot(let value): snapshot = value
        case .discovered(let value): discovered = value
        case .heartRate(let sample):
            let reading = Reading(date: sample.timestamp, bpm: sample.bpm)
            latest = reading
            recent.append(reading)
            let limit = sample.timestamp.addingTimeInterval(-600)
            if let first = recent.first, first.date < limit.addingTimeInterval(-30) { recent.removeAll { $0.date < limit } }
        case .deviceUpdated(let device):
            if snapshot.device?.id == device.id { snapshot.device = device }
        case .heartbeatIntervals, .gapClosed, .invalidMeasurement, .flushed: break
        }
    }
}

extension WearableSnapshot {
    /// One plain sentence for the current link state.
    var statusText: String {
        switch connection {
        case .bluetoothUnavailable: "Bluetooth is not available"
        case .bluetoothOff: "Bluetooth is off"
        case .waitingForAuthorization: "Waiting for permission"
        case .unauthorized: "Bluetooth access is off"
        case .idle: "No sensor connected"
        case .scanning: "Looking for sensors"
        case .connecting: "Connecting"
        case .discoveringServices, .subscribing: "Setting up"
        case .connected: "Connected, waiting for a reading"
        case .receiving:
            switch freshness {
            case .live: contact == .notDetected ? "Connected, no skin contact" : "Live"
            case .stale: "Connected, last reading is old"
            case .none: "Connected, waiting for a reading"
            }
        case .connectedWithoutMeasurements: "Connected, but no readings arrive"
        case .recovering: "Out of reach, reconnecting"
        case .disconnected(.deviceNotFound): "Sensor needs to be added again"
        case .disconnected(.pairingRejected): "Pairing was rejected"
        case .unsupported: "Not a heart rate sensor"
        case .userDisconnected: "Disconnected"
        }
    }
}
