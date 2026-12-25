import Dispatch
import Foundation
import PulseCore
import Synchronization
import Testing
@testable import PulseDevices

/// Stands in for CoreBluetooth. Test-only `@unchecked Sendable`: `send` is written once, on the provider's
/// queue before any event, and every later access happens on that queue.
private final class FakeRadio: @unchecked Sendable {
    private var queue: DispatchQueue?
    private var send: ((CentralEvent) -> Void)?
    private let state = Mutex((commands: [ConnectionCommand](), created: 0))
    let isKnown: Bool

    init(isKnown: Bool = true) { self.isKnown = isKnown }

    var commands: [ConnectionCommand] { state.withLock(\.commands) }
    var created: Int { state.withLock(\.created) }

    func makeProvider(authorization: BluetoothAuthorization = .allowed, silenceTimeout: TimeInterval = 15) -> BluetoothWearableProvider {
        var configuration = WearableSession.Configuration(jitterSeed: 1)
        configuration.connection.silenceTimeout = silenceTimeout
        return BluetoothWearableProvider(
            makeCentral: { queue, send in
                self.queue = queue
                self.send = send
                self.state.withLock { $0.created += 1 }
                return FakeCentral(radio: self, send: send)
            }, authorization: { authorization }, now: { Date() }, configuration: configuration)
    }

    func record(_ command: ConnectionCommand) { state.withLock { $0.commands.append(command) } }

    /// Delivers events the way CoreBluetooth does: as plain callbacks on the queue.
    func emit(_ events: CentralEvent...) {
        queue!.sync { for event in events { send!(event) } }
    }

    func connect(_ id: UUID) {
        emit(.link(.powerChanged(.on)), .name(id, "WHOOP 5AG0000000"), .link(.connected(id)),
             .link(.servicesDiscovered(id, hasHeartRate: true)), .link(.subscribed(id)))
    }
}

private final class FakeCentral: BluetoothCentral {
    private let radio: FakeRadio
    private let send: (CentralEvent) -> Void

    init(radio: FakeRadio, send: @escaping (CentralEvent) -> Void) {
        self.radio = radio
        self.send = send
    }

    func perform(_ command: ConnectionCommand) {
        radio.record(command)
        if case .connect(let id) = command, !radio.isKnown { send(.link(.deviceNotFound(id))) }
    }
}

struct BluetoothProviderTests {
    private let id = UUID()
    private let realPacket = Data([0x10, 0x51, 0xE5, 0x02, 0xEC, 0x02])

    @Test func bluetoothIsNotTouchedWithoutAReason() async {
        let radio = FakeRadio()
        let provider = radio.makeProvider(authorization: .notDetermined)
        _ = provider.updates()
        await provider.start(remembering: [])
        await provider.start(remembering: [WearableDevice(id: id, name: "H10", kind: .bluetoothHeartRate, reconnectsAutomatically: false)])
        await provider.disconnect()
        await provider.stopScan()
        await provider.flush()
        await provider.forget(id)
        _ = await provider.diagnostics()
        #expect(await provider.snapshot().connection == .idle)
        #expect(radio.created == 0)
        await provider.startScan()
        await provider.startScan()
        #expect(radio.created == 1)
        #expect(await provider.snapshot().connection == .waitingForAuthorization)
    }

    @Test func rememberedDeviceStartsBluetooth() async {
        let radio = FakeRadio()
        let provider = radio.makeProvider()
        let older = WearableDevice(id: UUID(), name: "Old", kind: .bluetoothHeartRate, lastConnectedAt: .distantPast)
        let recent = WearableDevice(id: id, name: "New", kind: .bluetoothHeartRate, lastConnectedAt: .now)
        await provider.start(remembering: [older, recent])
        #expect(radio.created == 1)
        radio.emit(.link(.powerChanged(.on)))
        #expect(radio.commands == [.connect(id)])
    }

    @Test func realPacketFromAConnectedBand() async throws {
        let radio = FakeRadio()
        let provider = radio.makeProvider()
        var updates = provider.updates().makeAsyncIterator()
        await provider.connect(to: id)
        radio.connect(id)
        radio.emit(.heartRate(id, realPacket), .battery(id, Data([74])), .information(id, .firmwareRevision, Data("50.43.2.0".utf8)))
        #expect(radio.commands == [.connect(id), .discoverServices(id), .subscribe(id), .readDetails(id)])

        let snapshot = await provider.snapshot()
        #expect(snapshot.connection == .receiving)
        #expect(snapshot.freshness == .live)
        let device = try #require(snapshot.device)
        #expect(device.kind == .whoop)
        #expect(device.batteryPercent == 74)
        #expect(device.firmwareRevision == "50.43.2.0")
        #expect(device.capabilities == [.liveHeartRate, .heartbeatIntervals, .battery, .deviceInformation])

        await provider.flush()
        while let update = await updates.next() {
            guard case .heartbeatIntervals(let run) = update else { continue }
            #expect(run.milliseconds == [723.6328125, 730.46875])
            #expect(run.origin == .liveBluetooth)
            break
        }
    }

    @Test func eventsFromInsideACommandWaitTheirTurn() async {
        let radio = FakeRadio(isKnown: false)
        let provider = radio.makeProvider()
        await provider.connect(to: id)
        radio.emit(.link(.powerChanged(.on)))
        #expect(await provider.snapshot().connection == .disconnected(.deviceNotFound))
        #expect(radio.commands == [.connect(id), .cancelConnection(id)])
    }

    @Test func latePacketsAreIgnored() async {
        let radio = FakeRadio()
        let provider = radio.makeProvider()
        await provider.connect(to: id)
        radio.connect(id)
        radio.emit(.heartRate(UUID(), realPacket))
        #expect(await provider.snapshot().connection == .connected)
        await provider.disconnect()
        radio.emit(.heartRate(id, realPacket), .battery(id, Data([50])), .link(.disconnected(id)))
        let snapshot = await provider.snapshot()
        #expect(snapshot.connection == .userDisconnected)
        #expect(snapshot.device?.batteryPercent == nil)
        #expect(await provider.diagnostics().counters.packets == 0)
    }

    @Test(.timeLimit(.minutes(1))) func watchdogNoticesSilence() async {
        let radio = FakeRadio()
        let provider = radio.makeProvider(silenceTimeout: 0.2)
        let updates = provider.updates()
        await provider.connect(to: id)
        radio.connect(id)
        radio.emit(.heartRate(id, realPacket))
        for await case .snapshot(let snapshot) in updates {
            if case .connectedWithoutMeasurements = snapshot.connection {
                #expect(snapshot.freshness == .stale)
                break
            }
        }
    }

    @Test func concurrentUseIsSafe() async {
        let radio = FakeRadio()
        let provider = radio.makeProvider()
        await provider.connect(to: id)
        radio.connect(id)
        await withDiscardingTaskGroup { group in
            for index in 0..<200 {
                group.addTask { [realPacket, id] in
                    if index.isMultiple(of: 4) { _ = await provider.snapshot() } else { radio.emit(.heartRate(id, realPacket)) }
                    if index.isMultiple(of: 9) { await provider.flush() }
                }
            }
        }
        #expect(await provider.diagnostics().counters.packets == 150)
    }
}
