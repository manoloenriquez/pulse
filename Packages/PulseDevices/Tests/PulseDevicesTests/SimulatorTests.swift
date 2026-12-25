import Foundation
import PulseCore
import Testing
@testable import PulseDevices

/// Everything a consumer saw.
private struct Transcript {
    var updates: [WearableUpdate] = []

    var samples: [HeartRateSample] { updates.compactMap { if case .heartRate(let value) = $0 { value } else { nil } } }
    var runs: [RRRun] { updates.compactMap { if case .heartbeatIntervals(let value) = $0 { value } else { nil } } }
    var gaps: [RecordingGap] { updates.compactMap { if case .gapClosed(let value) = $0 { value } else { nil } } }
    var snapshots: [WearableSnapshot] { updates.compactMap { if case .snapshot(let value) = $0 { value } else { nil } } }
    var devices: [WearableDevice] { updates.compactMap { if case .deviceUpdated(let value) = $0 { value } else { nil } } }
    var invalid: [InvalidMeasurement] { updates.compactMap { if case .invalidMeasurement(let value) = $0 { value } else { nil } } }
    var discoveries: [[DiscoveredWearable]] { updates.compactMap { if case .discovered(let value) = $0 { value } else { nil } } }
    var states: [ConnectionState] { snapshots.map(\.connection).reduce(into: []) { if $0.last != $1 { $0.append($1) } } }
}

private let start = Date(timeIntervalSince1970: 1_800_000_000)

private func collect(_ provider: consuming SimulatedWearableProvider, _ body: (SimulatedWearableProvider) async -> Void) async -> Transcript {
    let stream = provider.updates()
    await body(provider)
    // Releasing the provider finishes its streams.
    _ = consume provider
    var transcript = Transcript()
    for await update in stream {
        // Markers are random.
        if case .flushed = update { continue }
        transcript.updates.append(update)
    }
    return transcript
}

private func play(_ scenario: SimulationScenario, seconds: Double, seed: UInt64 = 7) async -> Transcript {
    await collect(SimulatedWearableProvider(scenario: scenario, seed: seed, startDate: start, pace: .manual)) { provider in
        await provider.connect(to: provider.deviceID)
        await provider.advance(by: seconds)
        await provider.flush()
    }
}

struct SimulatorTests {
    @Test func steady() async throws {
        let transcript = await play(.steady, seconds: 600)
        #expect(transcript.states == [.idle, .connecting, .discoveringServices, .subscribing, .connected, .receiving])
        #expect((590...600).contains(transcript.samples.count))
        #expect(transcript.samples.allSatisfy { $0.origin == .simulation && $0.quality == .good && (50...70).contains($0.bpm) })
        #expect(Set(transcript.runs.map(\.recordingID)).count == 1)
        #expect(transcript.runs.reduce(0) { $0 + $1.duration } > 590)
        #expect(transcript.gaps.isEmpty && transcript.invalid.isEmpty)

        let device = try #require(transcript.devices.last)
        #expect(device.kind == .simulated)
        #expect(device.firmwareRevision == "1.0")
        #expect(device.batteryPercent == 82)
        #expect(device.capabilities == [.liveHeartRate, .heartbeatIntervals, .sensorContact, .battery, .deviceInformation])
        #expect(Set((transcript.samples.map(\.sourceID) + transcript.runs.map(\.sourceID))) == [device.sourceID])
        // Snapshots and saves are rare compared with readings.
        #expect(transcript.snapshots.count < 20)
        #expect((9...16).contains(transcript.devices.count))
        #expect(transcript.snapshots.last?.freshness == .live)
    }

    @Test func intervalsArePlausibleAndMatchTheHeartRate() async throws {
        let transcript = await play(.steady, seconds: 300)
        let intervals = transcript.runs.flatMap(\.milliseconds).map(Double.init)
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        let bpm = transcript.samples.map(\.bpm).reduce(0, +) / Double(transcript.samples.count)
        #expect(abs(60000 / mean - bpm) < 1.5)
        let differences = zip(intervals, intervals.dropFirst()).map { $1 - $0 }
        let rmssd = (differences.map { $0 * $0 }.reduce(0, +) / Double(differences.count)).squareRoot()
        #expect((20...90).contains(rmssd))
        #expect(Set(intervals).count > 50)
    }

    @Test func workout() async throws {
        let samples = await play(.workout, seconds: 1300).samples
        let peak = try #require(samples.map(\.bpm).max())
        #expect((155...175).contains(peak))
        #expect(try #require(samples.first?.bpm) < 80)
        #expect(try #require(samples.last?.bpm) < 105)
    }

    @Test func heartRateOnly() async throws {
        let transcript = await play(.heartRateOnly, seconds: 120)
        #expect(transcript.samples.count > 100)
        #expect(transcript.runs.isEmpty)
        let device = try #require(transcript.devices.last)
        #expect(device.capabilities.contains(.liveHeartRate))
        #expect(!device.capabilities.contains(.heartbeatIntervals))
        #expect(transcript.snapshots.last?.lastIntervalAt == nil)
    }

    @Test func contactLoss() async throws {
        let transcript = await play(.contactLoss, seconds: 170)
        let gap = try #require(transcript.gaps.first)
        #expect(transcript.gaps.count == 1)
        #expect(gap.reason == .sensorContactLost)
        #expect((29...33).contains(gap.end.timeIntervalSince(gap.start)))
        #expect(Set(transcript.runs.map(\.recordingID)).count == 2)
        let unworn = transcript.samples.filter { $0.contact == .notDetected }
        #expect(unworn.count >= 29)
        #expect(unworn.allSatisfy { $0.quality == .suspect })
        #expect(transcript.runs.allSatisfy { $0.end <= gap.start + 1 || $0.start >= gap.end - 2 })
        #expect(transcript.snapshots.map(\.contact).contains(.notDetected))
        #expect(transcript.snapshots.last?.contact == .detected)
    }

    @Test func dropouts() async throws {
        let transcript = await play(.dropouts, seconds: 400)
        #expect(transcript.gaps.count == 2)
        #expect(transcript.gaps.allSatisfy { $0.reason == .disconnected && (40...45).contains($0.end.timeIntervalSince($0.start)) })
        #expect(transcript.states.contains(.recovering(attempt: 1, nextRetry: nil)))
        #expect(transcript.states.last == .receiving)
        #expect(Set(transcript.runs.map(\.recordingID)).count == 3)
        #expect(transcript.snapshots.contains { $0.freshness == .stale })
    }

    @Test func silentBand() async throws {
        let provider = SimulatedWearableProvider(scenario: .silent, startDate: start, pace: .manual)
        await provider.connect(to: provider.deviceID)
        await provider.advance(by: 300)
        let snapshot = await provider.snapshot()
        guard case .connectedWithoutMeasurements = snapshot.connection else { Issue.record("\(snapshot.connection)"); return }
        #expect(snapshot.freshness == .none)
        #expect(snapshot.device?.capabilities.contains(.liveHeartRate) == false)
        #expect(Troubleshooter.advice(for: snapshot).contains { $0.id == "whoopBroadcast" })
        let mode = OperatingModeResolver.resolve(capabilities: snapshot.device?.capabilities ?? [], hasRecentHealthKitData: false)
        #expect(mode.mode == .manual)
    }

    @Test func malformedPackets() async {
        let transcript = await play(.malformedPackets, seconds: 400)
        let reasons = Set(transcript.invalid.map(\.reason))
        #expect(reasons == [.malformed(.empty), .malformed(.truncatedHeartRate), .heartRate(.zero)])
        #expect(transcript.samples.allSatisfy { $0.bpm > 0 })
        #expect(transcript.states.last == .receiving)
        // Every damaged packet ends a recording.
        #expect(Set(transcript.runs.map(\.recordingID)).count >= 39)
    }

    @Test func batteryDecline() async {
        let levels = await play(.batteryDecline, seconds: 400).devices.compactMap(\.batteryPercent)
        #expect(levels.first == 24)
        #expect(levels.last == 18)
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 >= $1 })
    }

    @Test func unsupportedDeviceIsNeverSaved() async {
        let transcript = await play(.unsupportedDevice, seconds: 60)
        #expect(transcript.states.last == .unsupported)
        #expect(transcript.devices.isEmpty && transcript.samples.isEmpty)
    }

    @Test func scanning() async throws {
        let transcript = await collect(SimulatedWearableProvider(startDate: start, pace: .manual)) { provider in
            await provider.startScan()
            await provider.advance(by: 2)
            await provider.stopScan()
        }
        #expect(transcript.states == [.idle, .scanning, .idle])
        let found = try #require(transcript.discoveries.last?.first)
        #expect(found.kind == .simulated)
        #expect(found.signalStrength != nil)
    }

    @Test func deliberateDisconnect() async throws {
        let transcript = await collect(SimulatedWearableProvider(startDate: start, pace: .manual)) { provider in
            await provider.connect(to: provider.deviceID)
            await provider.advance(by: 30)
            await provider.disconnect()
            await provider.advance(by: 600)
            #expect(await provider.snapshot().connection == .userDisconnected)
            #expect(await provider.snapshot().device?.reconnectsAutomatically == false)
            await provider.connect(to: provider.deviceID)
            await provider.advance(by: 30)
        }
        #expect(transcript.gaps.map(\.reason) == [.userDisconnected])
        #expect(transcript.runs.count >= 1)
        #expect(transcript.devices.contains { !$0.reconnectsAutomatically })
        #expect(transcript.devices.last?.reconnectsAutomatically == true)
    }

    @Test func bluetoothPowerCycle() async {
        let transcript = await collect(SimulatedWearableProvider(startDate: start, pace: .manual)) { provider in
            await provider.connect(to: provider.deviceID)
            await provider.advance(by: 30)
            await provider.setBluetooth(isOn: false)
            await provider.advance(by: 60)
            #expect(await provider.snapshot().connection == .bluetoothOff)
            await provider.setBluetooth(isOn: true)
            await provider.advance(by: 30)
        }
        #expect(transcript.gaps.map(\.reason) == [.bluetoothOff])
        #expect(transcript.states.last == .receiving)
    }

    @Test func relaunchClosesTheGap() async throws {
        let first = SimulatedWearableProvider(startDate: start, pace: .manual)
        await first.connect(to: first.deviceID)
        await first.advance(by: 60)
        let saved = try #require(await first.snapshot().device)

        let transcript = await collect(SimulatedWearableProvider(startDate: start + 3600, pace: .manual)) { provider in
            await provider.start(remembering: [saved])
            await provider.advance(by: 30)
        }
        let gap = try #require(transcript.gaps.first)
        #expect(gap.reason == .appNotRunning)
        #expect(gap.start == saved.lastMeasurementAt)
        #expect(transcript.devices.last?.addedAt == saved.addedAt)
    }

    @Test func startWithoutAReasonDoesNothing() async {
        let provider = SimulatedWearableProvider(startDate: start, pace: .manual)
        await provider.start(remembering: [])
        #expect(await provider.snapshot().connection == .idle)
        await provider.start(remembering: [WearableDevice(id: provider.deviceID, name: "x", kind: .simulated, reconnectsAutomatically: false)])
        await provider.advance(by: 60)
        #expect(await provider.snapshot().connection == .idle)
    }

    @Test func forgetting() async {
        let provider = SimulatedWearableProvider(startDate: start, pace: .manual)
        await provider.connect(to: provider.deviceID)
        await provider.advance(by: 30)
        await provider.forget(provider.deviceID)
        #expect(await provider.snapshot() == WearableSnapshot())
    }

    @Test(arguments: SimulationScenario.allCases) func reproducible(_ scenario: SimulationScenario) async {
        let first = await play(scenario, seconds: 500).updates
        #expect(await play(scenario, seconds: 500).updates == first)
        #expect(await play(scenario, seconds: 500, seed: 8).updates != first)
    }

    @Test(arguments: [(SimulationScenario.bluetoothOff, ConnectionState.bluetoothOff), (.accessDenied, .unauthorized)])
    func showsWhyItCannotConnect(_ scenario: SimulationScenario, _ expected: ConnectionState) async {
        let provider = SimulatedWearableProvider(scenario: scenario, startDate: start, pace: .manual)
        await provider.connect(to: provider.deviceID)
        await provider.advance(by: 60)
        let snapshot = await provider.snapshot()
        #expect(snapshot.connection == expected)
        #expect(!Troubleshooter.advice(for: snapshot).isEmpty)
    }

    @Test func slicingTimeChangesNothing() async {
        let whole = await play(.dropouts, seconds: 300).updates
        let sliced = await collect(SimulatedWearableProvider(scenario: .dropouts, seed: 7, startDate: start, pace: .manual)) { provider in
            await provider.connect(to: provider.deviceID)
            for _ in 0..<1200 { await provider.advance(by: 0.25) }
            await provider.flush()
        }
        #expect(sliced.updates == whole)
    }

    @Test func everyStreamGetsEverythingAndStartsWithASnapshot() async {
        var provider: SimulatedWearableProvider? = SimulatedWearableProvider(startDate: start, pace: .manual)
        let streams = [provider!.updates(), provider!.updates()]
        await provider!.connect(to: provider!.deviceID)
        await provider!.advance(by: 3600)
        let late = provider!.updates()
        provider = nil
        var received: [[WearableUpdate]] = []
        for stream in streams { received.append(await stream.reduce(into: []) { $0.append($1) }) }
        #expect(received[0] == received[1])
        #expect(received[0].count > 3600)
        let lateUpdates = await late.reduce(into: [WearableUpdate]()) { $0.append($1) }
        #expect(lateUpdates.count == 1)
        guard case .snapshot(let snapshot) = lateUpdates.first else { Issue.record("no snapshot"); return }
        #expect(snapshot.connection == .receiving)
    }

    @Test func heartRateFollowsExercise() async {
        let result = await collect(SimulatedWearableProvider(startDate: start, pace: .manual)) { provider in
            await provider.connect(to: provider.deviceID)
            await provider.advance(by: 120)
            await provider.setExercising(true)
            await provider.advance(by: 300)
            await provider.setExercising(false)
            await provider.advance(by: 400)
        }
        let rates = result.updates.compactMap { update -> (Double, Double)? in
            guard case .heartRate(let sample) = update else { return nil }
            return (sample.timestamp.timeIntervalSince(start), sample.bpm)
        }
        func mean(_ range: Range<Double>) -> Double {
            let values = rates.filter { range.contains($0.0) }.map(\.1)
            return values.reduce(0, +) / Double(max(values.count, 1))
        }
        #expect((55...66).contains(mean(20..<110)))
        #expect((132...158).contains(mean(330..<420)))
        #expect((55...70).contains(mean(700..<820)))
    }

    @Test(.timeLimit(.minutes(1))) func followsTheClock() async throws {
        let provider = SimulatedWearableProvider(pace: .realTime(speed: 50))
        let stream = provider.updates()
        await provider.connect(to: provider.deviceID)
        var samples = 0
        for await case .heartRate in stream {
            samples += 1
            if samples == 20 { break }
        }
        #expect(await provider.snapshot().connection == .receiving)
        await provider.advance(by: 1_000_000)
        #expect(await provider.snapshot().connection == .receiving)
    }
}
