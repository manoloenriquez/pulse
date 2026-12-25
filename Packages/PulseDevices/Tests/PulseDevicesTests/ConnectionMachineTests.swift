import Foundation
import Testing
@testable import PulseDevices

/// Drives a machine and remembers the time.
private struct Driver {
    var machine: ConnectionMachine
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var wake: Date?
    let id = UUID()

    init(seed: UInt64 = 1) { machine = ConnectionMachine(jitterSeed: seed) }

    var state: ConnectionState { machine.state }

    /// Returns the commands other than timer requests.
    @discardableResult
    mutating func send(_ event: ConnectionEvent, after delay: TimeInterval = 0) -> [ConnectionCommand] {
        now += delay
        // Whoever owns the timer has none left once it fires.
        if event == .timerFired { wake = nil }
        return machine.handle(event, at: now).filter { command in
            switch command {
            case .wake(let date): wake = date; return false
            case .cancelWake: wake = nil; return false
            default: return true
            }
        }
    }

    /// Lets time pass, firing timers when they are due.
    @discardableResult
    mutating func wait(_ seconds: TimeInterval) -> [ConnectionCommand] {
        let end = now + seconds
        var commands: [ConnectionCommand] = []
        while let next = wake, next <= end {
            now = max(now, next)
            wake = nil
            commands += send(.timerFired)
        }
        now = end
        return commands
    }

    mutating func powerOn() {
        send(.authorizationChanged(.allowed))
        send(.powerChanged(.on))
    }

    mutating func reach(_ goal: ConnectionState) {
        powerOn()
        let steps: [(ConnectionState, ConnectionEvent)] = [
            (.connecting, .connectRequested(id)), (.discoveringServices, .connected(id)),
            (.subscribing, .servicesDiscovered(id, hasHeartRate: true)), (.connected, .subscribed(id)),
            (.receiving, .measurementReceived(id)),
        ]
        for (state, event) in steps {
            send(event)
            #expect(self.state == state)
            if state == goal { return }
        }
    }

    /// Receives once a second.
    mutating func receive(for seconds: Int) {
        for _ in 0..<seconds {
            wait(1)
            send(.measurementReceived(id))
        }
    }
}

struct ConnectionMachineTests {
    private var driver = Driver()

    // MARK: Availability

    @Test mutating func doesNothingUntilAsked() {
        #expect(driver.state == .idle)
        #expect(driver.send(.authorizationChanged(.notDetermined)).isEmpty)
        #expect(driver.state == .idle)
        #expect(driver.send(.authorizationChanged(.allowed)).isEmpty)
        #expect(driver.send(.powerChanged(.on)).isEmpty)
        #expect(driver.state == .idle)
        #expect(driver.wake == nil)
    }

    @Test mutating func waitsForAuthorizationThenConnects() {
        driver.send(.connectRequested(driver.id))
        #expect(driver.state == .waitingForAuthorization)
        driver.send(.authorizationChanged(.allowed))
        #expect(driver.send(.powerChanged(.on)) == [.connect(driver.id)])
        #expect(driver.state == .connecting)
    }

    @Test(arguments: [BluetoothAuthorization.denied, .restricted])
    mutating func unauthorized(_ value: BluetoothAuthorization) {
        driver.send(.scanRequested)
        #expect(driver.send(.authorizationChanged(value)).isEmpty)
        #expect(driver.state == .unauthorized)
        driver.send(.powerChanged(.on))
        #expect(driver.state == .unauthorized)
        #expect(driver.send(.authorizationChanged(.allowed)) == [.startScan])
        #expect(driver.state == .scanning)
    }

    @Test mutating func revokedWhileReceiving() {
        driver.reach(.receiving)
        driver.send(.authorizationChanged(.denied))
        #expect(driver.state == .unauthorized)
        #expect(driver.wake == nil)
        #expect(driver.send(.authorizationChanged(.allowed)) == [.connect(driver.id)])
    }

    @Test(arguments: [(BluetoothPower.off, ConnectionState.bluetoothOff), (.resetting, .bluetoothUnavailable), (.unsupported, .bluetoothUnavailable)])
    mutating func powerCycleReconnects(_ power: BluetoothPower, _ state: ConnectionState) {
        driver.reach(.receiving)
        #expect(driver.send(.powerChanged(power)).isEmpty)
        #expect(driver.state == state)
        #expect(driver.wake == nil)
        // Leftovers from before the switch change nothing.
        #expect(driver.send(.disconnected(driver.id)).isEmpty)
        #expect(driver.send(.measurementReceived(driver.id)).isEmpty)
        #expect(driver.send(.connected(driver.id)).isEmpty)
        #expect(driver.state == state)
        #expect(driver.send(.powerChanged(.on)) == [.connect(driver.id)])
        #expect(driver.state == .connecting)
    }

    @Test mutating func powerCycleClearsAttempts() {
        driver.reach(.connecting)
        for _ in 0..<5 { driver.send(.connectionFailed(driver.id, .generic)) }
        driver.send(.powerChanged(.off))
        driver.send(.powerChanged(.on))
        driver.send(.connectionFailed(driver.id, .generic))
        guard case .recovering(attempt: 1, .some) = driver.state else { Issue.record("\(driver.state)"); return }
    }

    // MARK: Scanning

    @Test mutating func scanStartsStopsAndTimesOut() {
        driver.powerOn()
        #expect(driver.send(.scanRequested) == [.startScan])
        #expect(driver.state == .scanning)
        #expect(driver.send(.scanRequested).isEmpty)
        #expect(driver.send(.scanStopRequested) == [.stopScan])
        #expect(driver.state == .idle)
        #expect(driver.send(.scanStopRequested).isEmpty)
        driver.send(.scanRequested)
        #expect(driver.wait(119).isEmpty)
        #expect(driver.wait(2) == [.stopScan])
        #expect(driver.state == .idle)
        #expect(driver.wake == nil)
    }

    @Test mutating func connectingEndsTheScan() {
        driver.powerOn()
        driver.send(.scanRequested)
        #expect(driver.send(.connectRequested(driver.id)) == [.stopScan, .connect(driver.id)])
        #expect(!driver.machine.isScanning)
    }

    @Test mutating func scanningNextToAConnection() {
        driver.reach(.receiving)
        #expect(driver.send(.scanRequested) == [.startScan])
        #expect(driver.state == .receiving)
        #expect(driver.machine.isScanning)
        #expect(driver.send(.scanStopRequested) == [.stopScan])
        #expect(driver.state == .receiving)
    }

    @Test mutating func scanResumesAfterPowerCycle() {
        driver.powerOn()
        driver.send(.scanRequested)
        driver.send(.powerChanged(.off))
        #expect(!driver.machine.isScanning)
        #expect(driver.send(.powerChanged(.on)) == [.startScan])
    }

    // MARK: Setting up

    @Test mutating func normalPath() {
        driver.powerOn()
        let id = driver.id
        #expect(driver.send(.connectRequested(id)) == [.connect(id)])
        #expect(driver.send(.connected(id)) == [.discoverServices(id)])
        #expect(driver.send(.servicesDiscovered(id, hasHeartRate: true)) == [.subscribe(id)])
        #expect(driver.send(.subscribed(id)) == [.readDetails(id)])
        #expect(driver.send(.measurementReceived(id)).isEmpty)
        #expect(driver.state == .receiving)
    }

    @Test mutating func measurementBeforeSubscriptionIsConfirmed() {
        driver.reach(.subscribing)
        driver.send(.measurementReceived(driver.id))
        #expect(driver.state == .receiving)
        #expect(driver.send(.subscribed(driver.id)) == [.readDetails(driver.id)])
        #expect(driver.send(.subscribed(driver.id)).isEmpty)
        #expect(driver.state == .receiving)
    }

    @Test mutating func deviceWithoutHeartRateIsLeftAlone() {
        driver.reach(.discoveringServices)
        #expect(driver.send(.servicesDiscovered(driver.id, hasHeartRate: false)) == [.cancelConnection(driver.id)])
        #expect(driver.state == .unsupported)
        #expect(driver.send(.disconnected(driver.id)).isEmpty)
        #expect(driver.wait(600).isEmpty)
        #expect(driver.state == .unsupported)
        driver.send(.connectRequested(driver.id))
        #expect(driver.state == .connecting)
    }

    @Test(arguments: [ConnectionState.discoveringServices, .subscribing])
    mutating func setupThatHangsIsAbandoned(_ state: ConnectionState) {
        driver.reach(state)
        #expect(driver.wait(9.9).isEmpty)
        let commands = driver.wait(1.5)
        #expect(commands == [.cancelConnection(driver.id), .connect(driver.id)])
        #expect(driver.state == .recovering(attempt: 1, nextRetry: nil))
        // The callback for the cancelled link must not lose the new request.
        #expect(driver.send(.disconnected(driver.id)) == [.connect(driver.id)])
        #expect(driver.state == .recovering(attempt: 1, nextRetry: nil))
    }

    @Test mutating func setupErrorsAreRetried() {
        driver.reach(.discoveringServices)
        #expect(driver.send(.serviceDiscoveryFailed(driver.id)) == [.cancelConnection(driver.id)])
        #expect(driver.send(.disconnected(driver.id)).isEmpty)
        #expect(driver.wait(1) == [.connect(driver.id)])
        driver.send(.connected(driver.id))
        driver.send(.servicesDiscovered(driver.id, hasHeartRate: true))
        #expect(driver.send(.subscriptionFailed(driver.id)) == [.cancelConnection(driver.id)])
        guard case .recovering(attempt: 2, .some) = driver.state else { Issue.record("\(driver.state)"); return }
    }

    @Test mutating func changedServicesAreDiscoveredAgain() {
        driver.reach(.receiving)
        #expect(driver.send(.servicesInvalidated(driver.id)) == [.discoverServices(driver.id)])
        #expect(driver.state == .discoveringServices)
        #expect(driver.send(.servicesInvalidated(driver.id)).isEmpty)
    }

    // MARK: Recovering

    @Test mutating func droppedLinkIsRequestedAtOnceAndWithoutATimer() {
        driver.reach(.receiving)
        driver.receive(for: 30)
        #expect(driver.send(.disconnected(driver.id), after: 1) == [.connect(driver.id)])
        #expect(driver.state == .recovering(attempt: 1, nextRetry: nil))
        #expect(driver.wake == nil)
        // Out of range for a night: nothing is polled, and the pending request completes.
        #expect(driver.wait(8 * 3600).isEmpty)
        #expect(driver.send(.connected(driver.id)) == [.discoverServices(driver.id)])
    }

    @Test mutating func backoffGrowsToItsCap() {
        driver.reach(.connecting)
        var delays: [TimeInterval] = []
        for attempt in 1...10 {
            #expect(driver.send(.connectionFailed(driver.id, .generic)).isEmpty)
            guard case .recovering(attempt, .some(let retry)) = driver.state else { Issue.record("\(driver.state)"); return }
            delays.append(retry.timeIntervalSince(driver.now))
            #expect(driver.wait(5) == [.connect(driver.id)])
            #expect(driver.state == .recovering(attempt: attempt, nextRetry: nil))
        }
        for (delay, base) in zip(delays, [0.5, 1, 2, 4]) { #expect(abs(delay - base) <= base * 0.2 + 0.001) }
        #expect(delays.allSatisfy { $0 <= 5.001 })
        #expect(delays.suffix(5).allSatisfy { $0 >= 4.9 })
    }

    @Test func jitterIsReproducible() {
        func retries(seed: UInt64) -> [ConnectionState] {
            var driver = Driver(seed: seed)
            driver.reach(.connecting)
            return (0..<4).map { _ in
                driver.send(.connectionFailed(driver.id, .generic))
                return driver.state
            }
        }
        #expect(retries(seed: 4) == retries(seed: 4))
        #expect(retries(seed: 4) != retries(seed: 5))
    }

    @Test mutating func shortLinksAreSpacedOut() {
        driver.reach(.receiving)
        for attempt in 1...4 {
            #expect(driver.send(.disconnected(driver.id), after: 1).isEmpty)
            guard case .recovering(attempt, .some) = driver.state else { Issue.record("\(driver.state)"); return }
            #expect(driver.wait(5) == [.connect(driver.id)])
            driver.send(.connected(driver.id))
            driver.send(.servicesDiscovered(driver.id, hasHeartRate: true))
            driver.send(.subscribed(driver.id))
            driver.send(.measurementReceived(driver.id))
        }
        // Ten steady seconds clear the count.
        driver.receive(for: 12)
        driver.send(.disconnected(driver.id))
        #expect(driver.state == .recovering(attempt: 1, nextRetry: nil))
    }

    @Test mutating func unreachableDeviceKeepsItsRequest() {
        driver.reach(.connecting)
        #expect(driver.wait(3600).isEmpty)
        #expect(driver.state == .recovering(attempt: 1, nextRetry: nil))
        #expect(driver.send(.connected(driver.id)) == [.discoverServices(driver.id)])
    }

    @Test mutating func askingAgainWhileRecoveringTriesNow() {
        driver.reach(.connecting)
        driver.send(.connectionFailed(driver.id, .generic))
        #expect(driver.send(.connectRequested(driver.id)) == [.connect(driver.id)])
        #expect(driver.state == .connecting)
    }

    @Test mutating func pairingProblemsAndUnknownDevicesNeedTheUser() {
        driver.reach(.connecting)
        #expect(driver.send(.connectionFailed(driver.id, .pairingRejected)) == [.cancelConnection(driver.id)])
        #expect(driver.state == .disconnected(.pairingRejected))
        #expect(driver.wait(3600).isEmpty)
        driver.send(.connectRequested(driver.id))
        driver.send(.deviceNotFound(driver.id))
        #expect(driver.state == .disconnected(.deviceNotFound))
        #expect(driver.wait(3600).isEmpty)
    }

    // MARK: Silence

    @Test mutating func silenceAfterReadings() {
        driver.reach(.receiving)
        driver.receive(for: 20)
        let last = driver.now
        #expect(driver.wait(14.9).isEmpty)
        #expect(driver.state == .receiving)
        driver.wait(0.2)
        #expect(driver.state == .connectedWithoutMeasurements(since: last))
        #expect(driver.wait(29) == [])
        #expect(driver.wait(1) == [.resubscribe(driver.id)])
        driver.send(.subscribed(driver.id))
        #expect(driver.state == .connectedWithoutMeasurements(since: last))
        driver.wait(5)
        driver.send(.measurementReceived(driver.id))
        #expect(driver.state == .receiving)
        driver.wait(16)
        #expect(driver.state != .receiving)
        #expect(driver.wait(31) == [.resubscribe(driver.id)])
    }

    /// Subscribing again is not always enough. A new link is tried once, then the sensor is left in peace.
    @Test mutating func aSilentSensorIsConnectedAgainOnce() {
        driver.reach(.receiving)
        #expect(driver.wait(45.1) == [.resubscribe(driver.id)])
        #expect(driver.wait(15) == [.cancelConnection(driver.id)])
        #expect(driver.wait(1) == [.connect(driver.id)])
        driver.send(.disconnected(driver.id))
        #expect(driver.send(.connected(driver.id)) == [.discoverServices(driver.id)])
        #expect(driver.send(.servicesDiscovered(driver.id, hasHeartRate: true)) == [.subscribe(driver.id)])
        driver.send(.subscribed(driver.id))
        #expect(driver.wait(3600) == [.resubscribe(driver.id)])
        #expect(driver.state.isLinked)
        #expect(driver.wake == nil)

        // A reading ends the silence, so the next one gets the full treatment again.
        driver.send(.measurementReceived(driver.id))
        #expect(driver.wait(62) == [.resubscribe(driver.id), .cancelConnection(driver.id), .connect(driver.id)])
    }

    @Test mutating func failingToSubscribeAgainStartsOver() {
        driver.reach(.receiving)
        #expect(driver.wait(45.1) == [.resubscribe(driver.id)])
        #expect(driver.send(.subscriptionFailed(driver.id)) == [.cancelConnection(driver.id)])
        #expect(driver.wait(1) == [.connect(driver.id)])

        // The new link is silent as well and refuses again. It is left alone, however often that happens.
        driver.send(.disconnected(driver.id))
        driver.send(.connected(driver.id))
        driver.send(.servicesDiscovered(driver.id, hasHeartRate: true))
        driver.send(.subscribed(driver.id))
        #expect(driver.wait(3600) == [.resubscribe(driver.id)])
        for _ in 0..<3 { #expect(driver.send(.subscriptionFailed(driver.id), after: 60).isEmpty) }
        #expect(driver.state.isLinked)
        #expect(driver.wake == nil)
    }

    @Test mutating func theUserCanReconnectASilentSensor() {
        driver.reach(.receiving)
        #expect(driver.send(.connectRequested(driver.id)).isEmpty)
        driver.wait(16)
        #expect(driver.send(.connectRequested(driver.id)) == [.cancelConnection(driver.id), .connect(driver.id)])
        #expect(driver.state == .connecting)
    }

    @Test mutating func subscribedButNeverAnyReading() {
        driver.reach(.connected)
        let subscribed = driver.now
        driver.wait(15.1)
        guard case .connectedWithoutMeasurements(let since) = driver.state else { Issue.record("\(driver.state)"); return }
        #expect(abs(since.timeIntervalSince(subscribed)) < 0.1)
    }

    @Test mutating func oneTimerWhileReceiving() {
        driver.reach(.receiving)
        var requests = 0
        for _ in 0..<600 {
            driver.now += 1
            var commands = driver.machine.handle(.measurementReceived(driver.id), at: driver.now)
            if let wake = driver.wake, wake <= driver.now {
                driver.wake = nil
                commands += driver.machine.handle(.timerFired, at: driver.now)
            }
            for case .wake(let date) in commands {
                requests += 1
                driver.wake = date
            }
        }
        #expect(driver.state == .receiving)
        #expect(requests <= 600 / 14)
    }

    @Test mutating func suspendedAppNoticesSilenceLate() {
        driver.reach(.receiving)
        let last = driver.now
        driver.send(.timerFired, after: 900)
        #expect(driver.state == .connectedWithoutMeasurements(since: last))
    }

    // MARK: The user's decisions

    @Test(arguments: [ConnectionState.connecting, .discoveringServices, .subscribing, .connected, .receiving])
    mutating func userDisconnectIsFinal(from state: ConnectionState) {
        driver.reach(state)
        #expect(driver.send(.disconnectRequested) == [.cancelConnection(driver.id)])
        #expect(driver.state == .userDisconnected)
        #expect(driver.send(.disconnected(driver.id)).isEmpty)
        #expect(driver.send(.measurementReceived(driver.id)).isEmpty)
        #expect(driver.wait(3600).isEmpty)
        // A connection that completes late is closed.
        #expect(driver.send(.connected(driver.id)) == [.cancelConnection(driver.id)])
        driver.send(.powerChanged(.off))
        #expect(driver.state == .bluetoothOff)
        #expect(driver.send(.powerChanged(.on)).isEmpty)
        #expect(driver.state == .userDisconnected)
        #expect(driver.send(.connectRequested(driver.id)) == [.connect(driver.id)])
    }

    @Test mutating func disconnectWhileBluetoothIsOff() {
        driver.reach(.receiving)
        driver.send(.powerChanged(.off))
        #expect(driver.send(.disconnectRequested).isEmpty)
        #expect(driver.state == .bluetoothOff)
        #expect(driver.send(.powerChanged(.on)).isEmpty)
        #expect(driver.state == .userDisconnected)
    }

    @Test mutating func forgetting() {
        driver.reach(.receiving)
        #expect(driver.send(.forgetRequested(UUID())).isEmpty)
        #expect(driver.state == .receiving)
        #expect(driver.send(.forgetRequested(driver.id)) == [.cancelConnection(driver.id)])
        #expect(driver.state == .idle)
        #expect(driver.machine.target == nil)
    }

    @Test mutating func switchingDevices() {
        driver.reach(.receiving)
        let other = UUID()
        #expect(driver.send(.connectRequested(other)) == [.cancelConnection(driver.id), .connect(other)])
        #expect(driver.state == .connecting)
        #expect(driver.send(.disconnected(driver.id)).isEmpty)
        #expect(driver.send(.measurementReceived(driver.id)).isEmpty)
        #expect(driver.send(.connected(other)) == [.discoverServices(other)])
    }

    // MARK: Launch and restoration

    @Test mutating func remembersADevice() {
        driver.send(.authorizationChanged(.allowed))
        driver.send(.started(remembered: driver.id))
        #expect(driver.send(.powerChanged(.on)) == [.connect(driver.id)])
        #expect(driver.send(.started(remembered: UUID())).isEmpty)
        #expect(driver.machine.target == driver.id)
    }

    @Test mutating func restoresAConnection() {
        driver.send(.authorizationChanged(.allowed))
        driver.send(.started(remembered: driver.id))
        #expect(driver.send(.restored(driver.id, isConnected: true)).isEmpty)
        #expect(driver.send(.powerChanged(.on)) == [.discoverServices(driver.id)])
        #expect(driver.state == .discoveringServices)
    }

    @Test mutating func restoresAPendingRequest() {
        driver.send(.authorizationChanged(.allowed))
        driver.send(.started(remembered: driver.id))
        driver.send(.restored(driver.id, isConnected: false))
        #expect(driver.send(.powerChanged(.on)) == [.connect(driver.id)])
    }

    @Test mutating func restoredStrangerIsReleased() {
        let stranger = UUID()
        driver.send(.authorizationChanged(.allowed))
        driver.send(.started(remembered: driver.id))
        driver.send(.restored(stranger, isConnected: true))
        #expect(driver.send(.powerChanged(.on)) == [.cancelConnection(stranger), .connect(driver.id)])
    }

    @Test mutating func restoredLinkIsStaleAfterPowerOff() {
        driver.send(.authorizationChanged(.allowed))
        driver.send(.started(remembered: driver.id))
        driver.send(.restored(driver.id, isConnected: true))
        driver.send(.powerChanged(.off))
        #expect(driver.send(.powerChanged(.on)) == [.connect(driver.id)])
    }

    // MARK: Robustness

    @Test mutating func unexpectedEventsAreIgnored() {
        let id = driver.id
        let fromTheDevice: [ConnectionEvent] = [
            .connectionFailed(id, .generic), .disconnected(id), .deviceNotFound(id),
            .servicesDiscovered(id, hasHeartRate: true), .servicesDiscovered(id, hasHeartRate: false),
            .serviceDiscoveryFailed(id), .servicesInvalidated(id), .subscribed(id), .subscriptionFailed(id),
            .measurementReceived(id), .timerFired, .disconnectRequested, .forgetRequested(id), .scanStopRequested,
        ]
        driver.powerOn()
        for event in fromTheDevice {
            #expect(driver.send(event).isEmpty, "\(event)")
            #expect(driver.state == .idle, "\(event)")
        }
        driver.reach(.receiving)
        for event in [ConnectionEvent.connected(id), .connectionFailed(id, .generic), .deviceNotFound(id),
                      .servicesDiscovered(id, hasHeartRate: false), .serviceDiscoveryFailed(id), .subscriptionFailed(id),
                      .connectRequested(id), .timerFired] {
            #expect(driver.send(event).isEmpty, "\(event)")
            #expect(driver.state == .receiving, "\(event)")
        }
    }

    /// Random events in any order keep the promises that matter.
    @Test(arguments: 0..<20) func invariantsHoldForAnyOrder(seed: UInt64) {
        var generator = SeededGenerator(seed: seed)
        var driver = Driver(seed: seed)
        let ids = [driver.id, UUID()]
        for _ in 0..<2000 {
            let id = ids.randomElement(using: &generator)!
            let events: [ConnectionEvent] = [
                .started(remembered: id), .scanRequested, .scanStopRequested, .connectRequested(id), .disconnectRequested,
                .forgetRequested(id), .authorizationChanged(.allowed), .authorizationChanged(.denied), .powerChanged(.on),
                .powerChanged(.on), .powerChanged(.off), .powerChanged(.resetting), .restored(id, isConnected: true),
                .connected(id), .connected(id), .connectionFailed(id, .generic), .connectionFailed(id, .pairingRejected),
                .disconnected(id), .deviceNotFound(id), .servicesDiscovered(id, hasHeartRate: true),
                .servicesDiscovered(id, hasHeartRate: false), .serviceDiscoveryFailed(id), .servicesInvalidated(id),
                .subscribed(id), .subscriptionFailed(id), .measurementReceived(id), .measurementReceived(id), .timerFired,
            ]
            let event = events.randomElement(using: &generator)!
            let hadTarget = driver.machine.target != nil
            let commands = driver.send(event, after: Double.random(in: 0...20, using: &generator))
            if driver.state.isLinked { #expect(driver.machine.target != nil) }
            for case .connect(let requested) in commands { #expect(requested == driver.machine.target) }
            if event == .disconnectRequested { #expect(driver.machine.target == nil) }
            if !hadTarget, driver.machine.target != nil {
                switch event {
                case .started, .connectRequested: break
                default: Issue.record("\(event) chose a device by itself")
                }
            }
            switch driver.state {
            case .bluetoothOff, .bluetoothUnavailable, .unauthorized, .idle, .userDisconnected:
                #expect(!driver.machine.isScanning)
                #expect(driver.wake == nil)
                #expect(commands.allSatisfy { if case .cancelConnection = $0 { true } else { $0 == .stopScan } })
            case .recovering(_, .some): #expect(driver.wake != nil)
            default: break
            }
        }
    }
}
