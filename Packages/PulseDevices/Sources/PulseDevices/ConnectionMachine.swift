import Foundation

public enum BluetoothPower: String, Hashable, Sendable, Codable {
    case unknown, resetting, unsupported, off, on
}

public enum BluetoothAuthorization: String, Hashable, Sendable, Codable {
    case notDetermined, denied, restricted, allowed
}

/// What the Bluetooth link is doing. Whether the data is current is a separate question: see `DataFreshness`.
public enum ConnectionState: Hashable, Sendable {
    public enum EndReason: String, Hashable, Sendable, Codable {
        /// iOS no longer knows this identifier. The sensor has to be added again.
        case deviceNotFound
        /// The sensor and the iPhone disagree about pairing. Only the user can clear that, in Settings.
        case pairingRejected
    }

    /// No usable Bluetooth hardware, or the Bluetooth system is restarting.
    case bluetoothUnavailable
    case bluetoothOff
    case waitingForAuthorization
    case unauthorized
    case idle
    case scanning
    case connecting
    case discoveringServices
    case subscribing
    /// Subscribed, first reading not here yet.
    case connected
    case receiving
    /// The link is up but no valid reading has arrived since `since`.
    case connectedWithoutMeasurements(since: Date)
    /// Trying to get the link back. `nextRetry` is nil while a connection request is pending with iOS;
    /// that request has no timeout and completes when the sensor is in range again.
    case recovering(attempt: Int, nextRetry: Date?)
    case disconnected(EndReason)
    /// The device has no Heart Rate Service.
    case unsupported
    case userDisconnected

    /// The Bluetooth link itself is up.
    public var isLinked: Bool {
        switch self {
        case .discoveringServices, .subscribing, .connected, .receiving, .connectedWithoutMeasurements: true
        default: false
        }
    }

    /// Stable name for diagnostics.
    public var name: String {
        switch self {
        case .bluetoothUnavailable: "bluetoothUnavailable"
        case .bluetoothOff: "bluetoothOff"
        case .waitingForAuthorization: "waitingForAuthorization"
        case .unauthorized: "unauthorized"
        case .idle: "idle"
        case .scanning: "scanning"
        case .connecting: "connecting"
        case .discoveringServices: "discoveringServices"
        case .subscribing: "subscribing"
        case .connected: "connected"
        case .receiving: "receiving"
        case .connectedWithoutMeasurements: "connectedWithoutMeasurements"
        case .recovering: "recovering"
        case .disconnected: "disconnected"
        case .unsupported: "unsupported"
        case .userDisconnected: "userDisconnected"
        }
    }
}

public enum ConnectionEvent: Hashable, Sendable {
    public enum FailureReason: String, Hashable, Sendable, Codable {
        case generic, pairingRejected
    }

    // From the user or the app
    /// The app started. `remembered` is the sensor to reconnect to, if any.
    case started(remembered: UUID?)
    case scanRequested
    case scanStopRequested
    case connectRequested(UUID)
    case disconnectRequested
    case forgetRequested(UUID)

    // From Bluetooth
    case authorizationChanged(BluetoothAuthorization)
    case powerChanged(BluetoothPower)
    /// iOS relaunched the app and handed back a peripheral.
    case restored(UUID, isConnected: Bool)
    case connected(UUID)
    case connectionFailed(UUID, FailureReason)
    case disconnected(UUID)
    case deviceNotFound(UUID)
    case servicesDiscovered(UUID, hasHeartRate: Bool)
    case serviceDiscoveryFailed(UUID)
    case servicesInvalidated(UUID)
    case subscribed(UUID)
    case subscriptionFailed(UUID)
    /// A notification with a valid heart rate arrived.
    case measurementReceived(UUID)

    case timerFired
}

public enum ConnectionCommand: Hashable, Sendable {
    case startScan
    case stopScan
    /// Leaves a request with iOS that never times out.
    case connect(UUID)
    case cancelConnection(UUID)
    case discoverServices(UUID)
    case subscribe(UUID)
    /// Turns notifications off and on again.
    case resubscribe(UUID)
    /// Reads battery and device information, and subscribes to battery changes.
    case readDetails(UUID)
    /// Sends `timerFired` at this time. Replaces any earlier request, so at most one timer exists.
    case wake(at: Date)
    case cancelWake
}

/// The whole connection policy as a value: events in, commands out, no clock and no I/O.
///
/// **Reconnecting.** A connection request to iOS never times out and survives suspension, while the
/// app's own timers stop when it is suspended. So when a working link drops, the machine asks iOS for the
/// connection *immediately* and waits without a timer. Timers only space out attempts that fail at once
/// (a refused connection, or a link that dies within seconds), where retrying without a pause would spin.
/// Those delays are capped well below the ten seconds or so iOS grants after a Bluetooth event.
///
/// Events that make no sense in the current state, or that belong to another device, are ignored.
public struct ConnectionMachine: Hashable, Sendable {
    public struct Configuration: Hashable, Sendable {
        public var initialRetryDelay: TimeInterval = 0.5
        public var maximumRetryDelay: TimeInterval = 5
        /// Delays vary by up to this fraction in either direction, then the cap applies.
        public var retryJitter = 0.2
        /// A link that lasted less than this counts as a failed attempt.
        public var shortLinkDuration: TimeInterval = 5
        /// Receiving for this long clears the count of attempts.
        public var stableAfter: TimeInterval = 10
        /// How long to show "connecting" before showing that the sensor is out of reach. The request stays pending.
        public var connectNotice: TimeInterval = 20
        /// Service discovery and subscribing each get this long.
        public var setupTimeout: TimeInterval = 10
        /// Sensors notify about once a second; fifteen missing in a row is not radio noise.
        public var silenceTimeout: TimeInterval = 15
        /// After this much silence, subscribe again. If that does not help within another `silenceTimeout`,
        /// connect again. Each happens once per silence: a sensor that nobody wears is silent for hours.
        public var resubscribeAfter: TimeInterval = 45
        public var scanDuration: TimeInterval = 120

        public init() {}
    }

    public private(set) var state: ConnectionState = .idle
    /// The device the machine is connected to, or trying to reach.
    public private(set) var target: UUID?
    public private(set) var isScanning = false

    private let configuration: Configuration
    private var jitter: SeededGenerator
    private var authorization: BluetoothAuthorization = .notDetermined
    private var power: BluetoothPower = .unknown

    private var wantsScan = false
    /// The state to show when Bluetooth works and there is nothing to do.
    private var restingState: ConnectionState = .idle
    private var attempt = 0
    private var linkedSince: Date?
    private var receivingSince: Date?
    private var lastMeasurement: Date?
    private var detailsRequested = false
    private var hasResubscribed = false
    /// Survives the new link, unlike everything else about a link. Cleared by a reading or by the user.
    private var hasRelinked = false
    private var restoredLink: UUID?
    private var strayPeripherals: Set<UUID> = []

    private var linkDeadline: Date?
    private var scanDeadline: Date?
    private var scheduledWake: Date?

    /// Sleeping is not exact to the microsecond; a timer this close to its deadline counts as on time.
    private static let timerSlack: TimeInterval = 0.05

    public init(configuration: Configuration = .init(), jitterSeed: UInt64) {
        self.configuration = configuration
        jitter = SeededGenerator(seed: jitterSeed)
    }

    private var isSilent: Bool { if case .connectedWithoutMeasurements = state { true } else { false } }
    private var isReady: Bool { authorization == .allowed && power == .on }

    public mutating func handle(_ event: ConnectionEvent, at now: Date) -> [ConnectionCommand] {
        var commands: [ConnectionCommand] = []
        switch event {
        case .started(let remembered):
            guard target == nil, let remembered else { break }
            aim(at: remembered)
            settle(at: now, &commands)
        case .scanRequested:
            wantsScan = true
            settle(at: now, &commands)
        case .scanStopRequested:
            stopScan(&commands)
            settle(at: now, &commands)
        case .connectRequested(let id):
            requestConnection(id, at: now, &commands)
        case .disconnectRequested:
            guard target != nil else { break }
            release(to: .userDisconnected, &commands)
            settle(at: now, &commands)
        case .forgetRequested(let id):
            guard target == id else { break }
            release(to: .idle, &commands)
            settle(at: now, &commands)

        case .authorizationChanged(let value):
            authorization = value
            settle(at: now, &commands)
        case .powerChanged(let value):
            changePower(value, at: now, &commands)
        case .restored(let id, let isConnected):
            if id != target { strayPeripherals.insert(id) } else if isConnected { restoredLink = id }
            settle(at: now, &commands)

        case .connected(let id):
            guard id == target else {
                // Asked for before the user changed their mind.
                commands.append(.cancelConnection(id))
                break
            }
            guard isReady, isAwaitingLink else { break }
            linkUp(id, at: now, &commands)
        case .connectionFailed(let id, let reason):
            guard id == target, isAwaitingLink else { break }
            if reason == .pairingRejected {
                release(to: .disconnected(.pairingRejected), &commands)
                settle(at: now, &commands)
            } else {
                retryAfterDelay(at: now)
            }
        case .disconnected(let id):
            guard id == target else { break }
            linkDown(id, at: now, &commands)
        case .deviceNotFound(let id):
            guard id == target, isAwaitingLink else { break }
            release(to: .disconnected(.deviceNotFound), &commands)
            settle(at: now, &commands)

        case .servicesDiscovered(let id, let hasHeartRate):
            guard id == target, state == .discoveringServices else { break }
            if hasHeartRate {
                state = .subscribing
                linkDeadline = now.addingTimeInterval(configuration.setupTimeout)
                commands.append(.subscribe(id))
            } else {
                release(to: .unsupported, &commands)
                settle(at: now, &commands)
            }
        case .serviceDiscoveryFailed(let id):
            guard id == target, state == .discoveringServices else { break }
            abandonLink(id, at: now, &commands)
        case .servicesInvalidated(let id):
            guard id == target, state.isLinked, state != .discoveringServices else { break }
            discover(id, at: now, &commands)
        case .subscribed(let id):
            guard id == target else { break }
            if state == .subscribing {
                state = .connected
                linkDeadline = now.addingTimeInterval(configuration.silenceTimeout)
            }
            if state.isLinked, state != .discoveringServices { requestDetails(id, &commands) }
        case .subscriptionFailed(let id):
            guard id == target, state == .subscribing || isSilent else { break }
            if isSilent {
                // Connecting again happens once per silence, whichever way it came to that.
                guard !hasRelinked else { break }
                hasRelinked = true
            }
            abandonLink(id, at: now, &commands)

        case .measurementReceived(let id):
            guard id == target else { break }
            measurementReceived(at: now)

        case .timerFired:
            scheduledWake = nil
            timerFired(at: now, &commands)
        }
        scheduleWake(&commands)
        return commands
    }

    // MARK: - Intent

    private mutating func aim(at id: UUID) {
        target = id
        attempt = 0
        hasRelinked = false
        restingState = .idle
    }

    private mutating func requestConnection(_ id: UUID, at now: Date, _ commands: inout [ConnectionCommand]) {
        // Asking again while the sensor is silent means: start over.
        let wasSilent = isSilent
        if id == target, state.isLinked && !wasSilent || state == .connecting { return }
        stopScan(&commands)
        if let target, target != id || wasSilent, isReady { commands.append(.cancelConnection(target)) }
        resetLink()
        aim(at: id)
        if isReady { connect(id, at: now, &commands) } else { settle(at: now, &commands) }
    }

    /// Gives up on the current device and records why.
    private mutating func release(to resting: ConnectionState, _ commands: inout [ConnectionCommand]) {
        if let target, isReady { commands.append(.cancelConnection(target)) }
        target = nil
        restoredLink = nil
        attempt = 0
        restingState = resting
        resetLink()
    }

    private mutating func stopScan(_ commands: inout [ConnectionCommand]) {
        wantsScan = false
        scanDeadline = nil
        if isScanning {
            isScanning = false
            commands.append(.stopScan)
        }
    }

    // MARK: - Bluetooth availability

    private mutating func changePower(_ value: BluetoothPower, at now: Date, _ commands: inout [ConnectionCommand]) {
        let previous = power
        power = value
        if value != .on, value != .unknown || previous == .on {
            // iOS has dropped every connection, request and scan.
            resetLink()
            attempt = 0
            isScanning = false
            scanDeadline = nil
            restoredLink = nil
        }
        settle(at: now, &commands)
    }

    /// Brings `state` in line with what Bluetooth allows, then acts on what the user wants.
    private mutating func settle(at now: Date, _ commands: inout [ConnectionCommand]) {
        let hasIntent = target != nil || wantsScan
        switch authorization {
        case .denied, .restricted:
            resetLink()
            isScanning = false
            scanDeadline = nil
            state = .unauthorized
            return
        case .notDetermined:
            state = hasIntent ? .waitingForAuthorization : restingState
            return
        case .allowed: break
        }
        switch power {
        case .off:
            state = .bluetoothOff
            return
        case .unsupported, .resetting:
            state = .bluetoothUnavailable
            return
        case .unknown:
            state = restingState
            return
        case .on: break
        }

        for id in strayPeripherals.sorted(by: { $0.uuidString < $1.uuidString }) where id != target {
            commands.append(.cancelConnection(id))
        }
        strayPeripherals = []

        if wantsScan, !isScanning {
            isScanning = true
            scanDeadline = now.addingTimeInterval(configuration.scanDuration)
            commands.append(.startScan)
        }
        guard let target else {
            state = isScanning ? .scanning : restingState
            return
        }
        guard !state.isLinked, !isAwaitingLink else { return }
        if restoredLink == target {
            restoredLink = nil
            linkUp(target, at: now, &commands)
        } else {
            connect(target, at: now, &commands)
        }
    }

    // MARK: - Link

    private var isAwaitingLink: Bool {
        switch state {
        case .connecting, .recovering: true
        default: false
        }
    }

    private mutating func resetLink() {
        linkedSince = nil
        receivingSince = nil
        lastMeasurement = nil
        detailsRequested = false
        hasResubscribed = false
        linkDeadline = nil
    }

    private mutating func connect(_ id: UUID, at now: Date, _ commands: inout [ConnectionCommand]) {
        state = .connecting
        linkDeadline = now.addingTimeInterval(configuration.connectNotice)
        commands.append(.connect(id))
    }

    private mutating func linkUp(_ id: UUID, at now: Date, _ commands: inout [ConnectionCommand]) {
        resetLink()
        linkedSince = now
        discover(id, at: now, &commands)
    }

    private mutating func discover(_ id: UUID, at now: Date, _ commands: inout [ConnectionCommand]) {
        state = .discoveringServices
        detailsRequested = false
        receivingSince = nil
        linkDeadline = now.addingTimeInterval(configuration.setupTimeout)
        commands.append(.discoverServices(id))
    }

    private mutating func linkDown(_ id: UUID, at now: Date, _ commands: inout [ConnectionCommand]) {
        guard isReady else { return }
        guard state.isLinked else {
            // The end of a link we had already given up on. If a request is meant to be pending, make
            // sure this did not take it down too; asking twice is harmless.
            switch state {
            case .connecting, .recovering(_, nextRetry: nil): commands.append(.connect(id))
            default: break
            }
            return
        }
        let duration = linkedSince.map(now.timeIntervalSince) ?? 0
        if duration < configuration.shortLinkDuration {
            retryAfterDelay(at: now)
        } else {
            attempt += 1
            resetLink()
            state = .recovering(attempt: attempt, nextRetry: nil)
            commands.append(.connect(id))
        }
    }

    /// The link is up but unusable.
    private mutating func abandonLink(_ id: UUID, at now: Date, _ commands: inout [ConnectionCommand]) {
        commands.append(.cancelConnection(id))
        retryAfterDelay(at: now)
    }

    private mutating func retryAfterDelay(at now: Date) {
        attempt += 1
        resetLink()
        let doubled = configuration.initialRetryDelay * pow(2, Double(min(attempt - 1, 16)))
        let varied = doubled * (1 + configuration.retryJitter * (2 * jitter.unit() - 1))
        let retry = now.addingTimeInterval(min(varied, configuration.maximumRetryDelay))
        state = .recovering(attempt: attempt, nextRetry: retry)
        linkDeadline = retry
    }

    private mutating func requestDetails(_ id: UUID, _ commands: inout [ConnectionCommand]) {
        guard !detailsRequested else { return }
        detailsRequested = true
        commands.append(.readDetails(id))
    }

    private mutating func measurementReceived(at now: Date) {
        switch state {
        case .subscribing, .connected, .connectedWithoutMeasurements:
            state = .receiving
            receivingSince = now
        case .receiving:
            if let receivingSince, now.timeIntervalSince(receivingSince) >= configuration.stableAfter { attempt = 0 }
        default:
            return
        }
        lastMeasurement = now
        hasResubscribed = false
        hasRelinked = false
        linkDeadline = now.addingTimeInterval(configuration.silenceTimeout)
    }

    // MARK: - Timer

    private mutating func timerFired(at now: Date, _ commands: inout [ConnectionCommand]) {
        let limit = now.addingTimeInterval(Self.timerSlack)
        if let scanDeadline, scanDeadline <= limit {
            stopScan(&commands)
            settle(at: now, &commands)
        }
        guard let deadline = linkDeadline, deadline <= limit, let target else { return }
        linkDeadline = nil
        switch state {
        case .connecting:
            attempt = max(attempt, 1)
            state = .recovering(attempt: attempt, nextRetry: nil)
        case .recovering(let attempt, .some):
            state = .recovering(attempt: attempt, nextRetry: nil)
            commands.append(.connect(target))
        case .discoveringServices, .subscribing:
            abandonLink(target, at: now, &commands)
        case .connected, .receiving:
            let since = lastMeasurement ?? deadline.addingTimeInterval(-configuration.silenceTimeout)
            state = .connectedWithoutMeasurements(since: since)
            receivingSince = nil
            linkDeadline = since.addingTimeInterval(configuration.resubscribeAfter)
        case .connectedWithoutMeasurements:
            if !hasResubscribed {
                hasResubscribed = true
                commands.append(.resubscribe(target))
                if !hasRelinked { linkDeadline = now.addingTimeInterval(configuration.silenceTimeout) }
            } else {
                hasRelinked = true
                abandonLink(target, at: now, &commands)
            }
        default:
            break
        }
    }

    private mutating func scheduleWake(_ commands: inout [ConnectionCommand]) {
        guard let next = [linkDeadline, scanDeadline].compactMap(\.self).min() else {
            if scheduledWake != nil {
                scheduledWake = nil
                commands.append(.cancelWake)
            }
            return
        }
        // While readings arrive the deadline keeps moving later. The earlier wake is left in place and
        // simply schedules the next one, instead of replacing a timer every second.
        if let scheduledWake, scheduledWake <= next { return }
        scheduledWake = next
        commands.append(.wake(at: next))
    }
}
