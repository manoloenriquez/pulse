import Foundation
import PulseCore

/// Everything a Bluetooth stack, real or simulated, can report.
enum CentralEvent: Hashable, Sendable {
    case link(ConnectionEvent)
    case discovered(id: UUID, name: String?, signalStrength: Int?, isConnectedToPhone: Bool)
    case name(UUID, String)
    case heartRate(UUID, Data)
    case battery(UUID, Data)
    case information(UUID, DeviceInformationField, Data)
}

/// The logic shared by the Bluetooth provider and the simulator: `ConnectionMachine`, parser, assembler,
/// capability detection, gap tracking and diagnostics. A value with no clock and no I/O; whoever owns it
/// supplies the time and carries out the commands.
struct WearableSession: Sendable {
    struct Output: Sendable {
        var commands: [ConnectionCommand] = []
        var updates: [WearableUpdate] = []
    }

    struct Configuration: Sendable {
        var origin: CaptureOrigin = .liveBluetooth
        /// Overrides recognition by name. The simulator uses it to mark its devices as simulated.
        var fixedKind: SourceKind?
        var connection = ConnectionMachine.Configuration()
        var assembler = RRAssembler.Configuration()
        /// Interruptions shorter than this are not worth a line in the record.
        var minimumGap: TimeInterval = 5
        var deviceSaveInterval: TimeInterval = 60
        var identifiers = IdentifierSource.random
        var jitterSeed: UInt64
    }

    private let configuration: Configuration
    private(set) var machine: ConnectionMachine
    private(set) var log = DiagnosticsLog()
    private var identifiers: IdentifierSource

    private var known: [UUID: WearableDevice] = [:]
    private var device: WearableDevice?
    /// True once the device has shown a Heart Rate Service. Until then it is not worth saving.
    private var isDeviceConfirmed = false
    private var detector = CapabilityDetector()
    private var assembler: RRAssembler?

    private var contact = SensorContact.notSupported
    private var lastIntervalAt: Date?
    private var lastGoodMeasurement: Date?
    private var interruption: RecordingGap.Reason?

    private var discoveries: [DiscoveredWearable] = []
    private var sentSnapshot = WearableSnapshot()
    private var sentDevice: WearableDevice?

    init(configuration: Configuration) {
        self.configuration = configuration
        machine = ConnectionMachine(configuration: configuration.connection, jitterSeed: configuration.jitterSeed)
        identifiers = configuration.identifiers
    }

    /// True when there is a reason to use Bluetooth, and so to ask for permission.
    var needsBluetooth: Bool { machine.target != nil }

    var snapshot: WearableSnapshot {
        let freshness: DataFreshness = if machine.state == .receiving {
            .live
        } else {
            device?.lastMeasurementAt == nil ? .none : .stale
        }
        return WearableSnapshot(connection: machine.state, isScanning: machine.isScanning, freshness: freshness,
                                device: device, contact: contact, lastMeasurementAt: device?.lastMeasurementAt,
                                lastIntervalAt: lastIntervalAt)
    }

    // MARK: - From the app

    mutating func start(remembering devices: [WearableDevice], at now: Date) -> Output {
        var output = Output()
        for device in devices { known[device.id] = device }
        guard machine.target == nil,
              let latest = devices.filter(\.reconnectsAutomatically)
                  .max(by: { ($0.lastConnectedAt ?? .distantPast) < ($1.lastConnectedAt ?? .distantPast) })
        else { return output }
        use(latest, isConfirmed: true)
        interruption = lastGoodMeasurement == nil ? nil : .appNotRunning
        run(.started(remembered: latest.id), at: now, &output)
        return finish(output, at: now)
    }

    mutating func startScan(at now: Date) -> Output {
        var output = Output()
        if !machine.isScanning { discoveries = [] }
        run(.scanRequested, at: now, &output)
        output.updates.append(.discovered(discoveries))
        return finish(output, at: now)
    }

    mutating func stopScan(at now: Date) -> Output { handle(.link(.scanStopRequested), at: now) }

    mutating func connect(to id: UUID, at now: Date) -> Output {
        var output = Output()
        if device?.id != id {
            endRecording(.disconnected, at: now, &output)
            if let device, isDeviceConfirmed { output.updates.append(.deviceUpdated(device)) }
            let found = discoveries.first { $0.id == id }
            let saved = known[id]
            use(saved ?? WearableDevice(
                id: id, name: found?.name ?? Self.unnamed,
                kind: configuration.fixedKind ?? found?.kind ?? .bluetoothHeartRate, addedAt: now),
                isConfirmed: saved != nil)
            interruption = saved?.reconnectsAutomatically == false ? .userDisconnected : .disconnected
        }
        device?.reconnectsAutomatically = true
        run(.connectRequested(id), at: now, &output)
        return finish(output, at: now)
    }

    mutating func disconnect(at now: Date) -> Output {
        var output = Output()
        guard machine.target != nil else { return output }
        device?.reconnectsAutomatically = false
        run(.disconnectRequested, at: now, &output)
        interrupt(.userDisconnected)
        return finish(output, at: now)
    }

    mutating func forget(_ id: UUID, at now: Date) -> Output {
        var output = Output()
        run(.forgetRequested(id), at: now, &output)
        known[id] = nil
        discoveries.removeAll { $0.id == id }
        if device?.id == id {
            endRecording(.disconnected, at: now, &output)
            device = nil
            sentDevice = nil
            assembler = nil
            lastGoodMeasurement = nil
            interruption = nil
            lastIntervalAt = nil
            contact = .notSupported
        }
        return finish(output, at: now)
    }

    mutating func flush() -> [WearableUpdate] {
        let runs = assembler?.flush() ?? []
        log.count { $0.intervalRuns += runs.count }
        return runs.map(WearableUpdate.heartbeatIntervals)
    }

    func report(at now: Date) -> DiagnosticsReport { log.report(for: snapshot, generatedAt: now) }

    // MARK: - From Bluetooth

    mutating func handle(_ event: CentralEvent, at now: Date) -> Output {
        var output = Output()
        switch event {
        case .link(let event):
            run(event, at: now, &output)
        case .discovered(let id, let name, let signalStrength, let isConnectedToPhone):
            discovered(id, name: name, signalStrength: signalStrength, isConnectedToPhone: isConnectedToPhone, &output)
        case .name(let id, let name):
            guard id == device?.id, !name.isEmpty else { break }
            device?.name = name
            recognizeKind()
        case .heartRate(let id, let data):
            guard accepts(id) else { break }
            receive(data, from: id, at: now, &output)
        case .battery(let id, let data):
            guard accepts(id), let level = try? BatteryLevelParser.parse(data) else { break }
            device?.batteryPercent = level
            device?.batteryUpdatedAt = now
            if detector.observeBattery() { log.record(.capability, DeviceCapability.battery.rawValue, at: now) }
        case .information(let id, let field, let data):
            guard accepts(id), let text = try? DeviceInformationParser.parse(data) else { break }
            switch field {
            case .manufacturer: device?.manufacturer = text
            case .model: device?.model = text
            case .firmwareRevision: device?.firmwareRevision = text
            case .hardwareRevision: device?.hardwareRevision = text
            }
            recognizeKind()
            if detector.observeDeviceInformation() {
                log.record(.capability, DeviceCapability.deviceInformation.rawValue, at: now)
            }
        }
        return finish(output, at: now)
    }

    /// Late packets from a link that has ended, or from another device, are not used.
    private func accepts(_ id: UUID) -> Bool { id == machine.target && machine.state.isLinked }

    private mutating func receive(_ data: Data, from id: UUID, at now: Date, _ output: inout Output) {
        guard let device else { return }
        log.countPacket(at: now)

        let measurement: HeartRateMeasurement
        do {
            measurement = try HeartRateMeasurementParser.parse(data)
        } catch {
            log.count { $0.malformedPackets += 1 }
            log.record(.malformedPacket, "\(error)", at: now)
            // Whatever intervals it held are lost, so the next beat does not follow the previous one.
            endRecording(.malformedPacket, at: now, &output)
            output.updates.append(.invalidMeasurement(
                InvalidMeasurement(timestamp: now, sourceID: device.sourceID, reason: .malformed(error))))
            return
        }

        let assembled = assembler?.ingest(measurement, at: now) ?? .init()
        guard !assembled.isDuplicate else {
            log.count { $0.repeatedPackets += 1 }
            return
        }
        collect(assembled, at: now, &output)
        if measurement.trailingByteCount > 0 {
            log.count { $0.malformedPackets += 1 }
            log.record(.malformedPacket, "trailingBytes", at: now)
        }

        let before = detector.capabilities
        detector.observe(measurement)
        for capability in detector.capabilities.subtracting(before).sorted(by: { $0.rawValue < $1.rawValue }) {
            log.record(.capability, capability.rawValue, at: now)
        }
        contact = measurement.contact
        let isWorn = measurement.contact != .notDetected
        if !isWorn { interrupt(.sensorContactLost) }

        guard measurement.validity == .valid else {
            log.count { $0.invalidHeartRates += 1 }
            output.updates.append(.invalidMeasurement(
                InvalidMeasurement(timestamp: now, sourceID: device.sourceID, reason: .heartRate(measurement.validity))))
            return
        }

        if !measurement.rrTicks.isEmpty, isWorn {
            log.count { $0.packetsWithIntervals += 1 }
            lastIntervalAt = now
        }
        self.device?.lastMeasurementAt = now
        // Many sensors repeat their last value or guess once they lose contact.
        output.updates.append(.heartRate(HeartRateSample(
            timestamp: now, bpm: Double(measurement.bpm), sourceID: device.sourceID,
            quality: isWorn ? .good : .suspect, contact: measurement.contact, origin: configuration.origin)))

        if isWorn { closeGap(sourceID: device.sourceID, at: now, &output) }
        run(.measurementReceived(id), at: now, &output)
    }

    private mutating func discovered(_ id: UUID, name: String?, signalStrength: Int?, isConnectedToPhone: Bool,
                                     _ output: inout Output) {
        guard machine.isScanning else { return }
        let index = discoveries.firstIndex { $0.id == id }
        let previous = index.map { discoveries[$0] }
        let resolvedName = name ?? previous?.name ?? known[id]?.name
        let found = DiscoveredWearable(
            id: id, name: resolvedName ?? Self.unnamed,
            kind: configuration.fixedKind ?? DeviceRecognizer.kind(name: resolvedName, manufacturer: nil),
            signalStrength: signalStrength ?? previous?.signalStrength,
            isConnectedToPhone: isConnectedToPhone || previous?.isConnectedToPhone == true)
        guard found != previous else { return }
        if let index { discoveries[index] = found } else { discoveries.append(found) }
        output.updates.append(.discovered(discoveries))
    }

    // MARK: - Connection

    private mutating func run(_ event: ConnectionEvent, at now: Date, _ output: inout Output) {
        let before = machine.state
        let wasScanning = machine.isScanning
        output.commands += machine.handle(event, at: now)
        let after = machine.state

        switch event {
        case .powerChanged(let power): log.record(.power, power.rawValue, at: now)
        case .authorizationChanged(let value): log.record(.authorization, value.rawValue, at: now)
        case .restored(_, let isConnected): log.record(.restored, isConnected ? "connected" : "pending", at: now)
        case .connectionFailed(_, let reason):
            log.count { $0.failedConnections += 1 }
            log.record(.connectionFailed, reason.rawValue, at: now)
        case .serviceDiscoveryFailed: log.record(.serviceDiscoveryFailed, at: now)
        case .subscriptionFailed: log.record(.subscriptionFailed, at: now)
        default: break
        }
        if wasScanning != machine.isScanning { log.record(.scan, machine.isScanning ? "started" : "stopped", at: now) }
        guard before != after else { return }

        if before.isLinked != after.isLinked {
            if after.isLinked {
                log.count { $0.linksEstablished += 1 }
                device?.lastConnectedAt = now
            } else {
                log.count { $0.linksEnded += 1 }
                log.record(.linkEnded, at: now)
                log.linkEnded()
                endRecording(.disconnected, at: now, &output)
                contact = .notSupported
                switch after {
                case .bluetoothOff, .bluetoothUnavailable, .unauthorized: interrupt(.bluetoothOff)
                default: interrupt(.disconnected)
                }
            }
        }
        if after == .subscribing { isDeviceConfirmed = true }
        if case .connectedWithoutMeasurements = after {
            endRecording(.silence, at: now, &output)
            interrupt(.noMeasurements)
        }
        log.record(.state, after.name, at: now)
    }

    private mutating func use(_ newDevice: WearableDevice, isConfirmed: Bool) {
        device = newDevice
        sentDevice = isConfirmed ? newDevice : nil
        isDeviceConfirmed = isConfirmed
        detector = CapabilityDetector(known: newDevice.capabilities)
        assembler = RRAssembler(sourceID: newDevice.sourceID, origin: configuration.origin,
                                configuration: configuration.assembler, identifiers: identifiers.split())
        contact = .notSupported
        lastIntervalAt = nil
        lastGoodMeasurement = newDevice.lastMeasurementAt
        recognizeKind()
    }

    private mutating func recognizeKind() {
        guard let device else { return }
        let recognized = DeviceRecognizer.kind(name: device.name, manufacturer: device.manufacturer)
        if let fixedKind = configuration.fixedKind {
            self.device?.kind = fixedKind
        } else if recognized == .whoop {
            self.device?.kind = .whoop
        }
    }

    // MARK: - Recording

    private mutating func endRecording(_ reason: RRAssembler.BreakReason, at now: Date, _ output: inout Output) {
        collect(assembler?.interrupt(reason) ?? .init(), at: now, &output)
    }

    private mutating func collect(_ assembled: RRAssembler.Output, at now: Date, _ output: inout Output) {
        output.updates += assembled.runs.map(WearableUpdate.heartbeatIntervals)
        log.count { $0.intervalRuns += assembled.runs.count }
        for reason in assembled.breaks {
            log.count { $0.recordingBreaks[reason.rawValue, default: 0] += 1 }
            log.record(.recordingBreak, reason.rawValue, at: now)
        }
    }

    /// Remembers why readings stopped. The first cause stands, except that a deliberate disconnect or a
    /// switched-off radio explains the missing time better than whatever preceded it.
    private mutating func interrupt(_ reason: RecordingGap.Reason) {
        guard lastGoodMeasurement != nil else { return }
        switch (interruption, reason) {
        case (nil, _), (_, .userDisconnected): interruption = reason
        case (.userDisconnected, _): break
        case (_, .bluetoothOff): interruption = reason
        default: break
        }
    }

    private mutating func closeGap(sourceID: SourceID, at now: Date, _ output: inout Output) {
        defer {
            lastGoodMeasurement = now
            interruption = nil
        }
        guard let last = lastGoodMeasurement else { return }
        let length = now.timeIntervalSince(last)
        // The app may have been suspended through a silence, in which case no timer noticed it.
        let reason = interruption ?? (length >= configuration.connection.silenceTimeout ? .noMeasurements : nil)
        guard let reason, length >= configuration.minimumGap else { return }
        log.record(.gapClosed, reason.rawValue, at: now)
        output.updates.append(.gapClosed(
            RecordingGap(id: identifiers.next(), start: last, end: now, reason: reason, sourceID: sourceID)))
    }

    // MARK: - Updates

    private mutating func finish(_ output: Output, at now: Date) -> Output {
        var output = output
        device?.capabilities = detector.capabilities
        if let device { known[device.id] = isDeviceConfirmed ? device : known[device.id] }

        if let device, isDeviceConfirmed, shouldSend(device) {
            sentDevice = device
            output.updates.append(.deviceUpdated(device))
        }
        let current = snapshot
        if current.withoutReadingTimes != sentSnapshot.withoutReadingTimes {
            sentSnapshot = current
            output.updates.append(.snapshot(current))
        }
        return output
    }

    private func shouldSend(_ device: WearableDevice) -> Bool {
        guard var sent = sentDevice else { return true }
        let sinceSaved = (device.lastMeasurementAt ?? .distantPast)
            .timeIntervalSince(sent.lastMeasurementAt ?? .distantPast)
        sent.lastMeasurementAt = device.lastMeasurementAt
        return sent != device || sinceSaved >= configuration.deviceSaveInterval
    }

    private static let unnamed = "Heart rate sensor"
}
