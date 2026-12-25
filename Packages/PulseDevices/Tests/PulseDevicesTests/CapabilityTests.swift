import Foundation
import PulseCore
import Testing
@testable import PulseDevices

struct CapabilityDetectorTests {
    private var detector = CapabilityDetector()

    @Test mutating func intervalsNeedEvidence() {
        detector.observe(HeartRateMeasurement(bpm: 60))
        #expect(detector.capabilities == [.liveHeartRate])
        detector.observe(HeartRateMeasurement(bpm: 60, rrTicks: [0]))
        #expect(!detector.capabilities.contains(.heartbeatIntervals))
        var learned = detector.observe(HeartRateMeasurement(bpm: 60, rrTicks: [1024]))
        #expect(learned)
        #expect(detector.capabilities == [.liveHeartRate, .heartbeatIntervals])
        learned = detector.observe(HeartRateMeasurement(bpm: 61, rrTicks: [1000]))
        #expect(!learned)
    }

    @Test mutating func unusableReadingsProveNothing() {
        detector.observe(HeartRateMeasurement(bpm: 0, rrTicks: [1024]))
        detector.observe(HeartRateMeasurement(bpm: 300, rrTicks: [1024]))
        #expect(detector.capabilities.isEmpty)
        detector.observe(HeartRateMeasurement(bpm: 60, contact: .notDetected, rrTicks: [1024]))
        #expect(detector.capabilities == [.sensorContact])
    }

    @Test mutating func otherCapabilities() {
        detector.observe(HeartRateMeasurement(bpm: 60, contact: .detected, energyExpendedKilojoules: 0))
        let learned = [detector.observeBattery(), detector.observeBattery()]
        #expect(learned == [true, false])
        detector.observeDeviceInformation()
        #expect(detector.capabilities == [.liveHeartRate, .sensorContact, .energyExpended, .battery, .deviceInformation])
        #expect(!detector.capabilities.contains(.historicalRecordings))
    }

    @Test(arguments: [
        ("WHOOP 5AG0000000", nil, SourceKind.whoop), ("Alex's Whoop", nil, .whoop), ("Band", "WHOOP Inc.", .whoop),
        ("Polar H10 12345678", "Polar Electro Oy", .bluetoothHeartRate), ("Forerunner 965", "Garmin", .bluetoothHeartRate),
        (nil, nil, .bluetoothHeartRate),
    ] as [(String?, String?, SourceKind)])
    func recognition(_ name: String?, _ manufacturer: String?, _ kind: SourceKind) {
        #expect(DeviceRecognizer.kind(name: name, manufacturer: manufacturer) == kind)
    }
}

struct OperatingModeTests {
    private static let live: Set<DeviceCapability> = [.liveHeartRate, .heartbeatIntervals]

    @Test(arguments: [
        ([], false, false, OperatingMode.manual), ([], true, false, .healthKit),
        (live, false, false, .live), (live, true, false, .hybrid), ([.liveHeartRate], true, false, .hybrid),
        (live.union([.historicalRecordings]), true, false, .full), (live.union([.historicalRecordings]), false, false, .full),
        ([.battery, .deviceInformation], false, false, .manual), ([.historicalRecordings], false, false, .manual),
        (live, true, true, .demo),
    ] as [(Set<DeviceCapability>, Bool, Bool, OperatingMode)])
    func resolves(_ capabilities: Set<DeviceCapability>, _ health: Bool, _ demo: Bool, _ mode: OperatingMode) {
        let status = OperatingModeResolver.resolve(capabilities: capabilities, hasRecentHealthKitData: health, isDemo: demo)
        #expect(status.mode == mode)
        #expect(!status.title.isEmpty && !status.explanation.isEmpty && !status.works.isEmpty)
        let copy = ([status.title, status.explanation] + status.works + status.limitations).joined()
        #expect(!copy.contains("\u{2014}"))
    }

    @Test func missingIntervalsAreExplained() {
        let without = OperatingModeResolver.resolve(capabilities: [.liveHeartRate], hasRecentHealthKitData: false)
        #expect(without.limitations.contains { $0.contains("heartbeat intervals") })
        #expect(!without.works.contains { $0.contains("variability") })
        let with = OperatingModeResolver.resolve(capabilities: Self.live, hasRecentHealthKitData: false)
        #expect(with.works.contains { $0.contains("variability") })
        #expect(with.limitations.contains { $0.contains("stored on the sensor") })
    }
}

struct TroubleshooterTests {
    private func device(_ name: String, _ kind: SourceKind, _ capabilities: Set<DeviceCapability> = []) -> WearableDevice {
        WearableDevice(id: UUID(), name: name, kind: kind, capabilities: capabilities)
    }

    private static let states: [ConnectionState] = [
        .bluetoothUnavailable, .bluetoothOff, .waitingForAuthorization, .unauthorized, .idle, .scanning, .connecting,
        .discoveringServices, .subscribing, .connected, .receiving, .connectedWithoutMeasurements(since: .now),
        .recovering(attempt: 2, nextRetry: nil), .disconnected(.deviceNotFound), .disconnected(.pairingRejected),
        .unsupported, .userDisconnected,
    ]

    @Test func silentWhoopBand() {
        let snapshot = WearableSnapshot(connection: .connectedWithoutMeasurements(since: .now), device: device("WHOOP 5", .whoop))
        #expect(Troubleshooter.advice(for: snapshot).map(\.id) ==
            ["wearSensor", "closeWhoopApp", "whoopBroadcast", "reconnect", "whoopStorage"])
    }

    @Test func genericSensorsHearNothingAboutWhoop() {
        for state in Self.states {
            let steps = Troubleshooter.advice(for: WearableSnapshot(connection: state, device: device("Polar H10", .bluetoothHeartRate)))
            #expect(!steps.contains { ($0.title + $0.detail).localizedCaseInsensitiveContains("whoop") })
        }
    }

    @Test func stepsAreShortAndUnique() {
        for state in Self.states {
            for device in [device("WHOOP", .whoop), device("H10", .bluetoothHeartRate)] {
                let steps = Troubleshooter.advice(for: WearableSnapshot(connection: state, device: device))
                #expect(Set(steps.map(\.id)).count == steps.count)
                #expect(steps.count <= 5)
                for step in steps {
                    #expect(step.title.count <= 50 && step.detail.count <= 200)
                    #expect(!(step.title + step.detail).contains("\u{2014}"))
                }
            }
        }
    }

    @Test func whileReceiving() {
        let full = device("H10", .bluetoothHeartRate, [.liveHeartRate, .heartbeatIntervals])
        #expect(Troubleshooter.advice(for: .init(connection: .receiving, device: full, contact: .detected)).isEmpty)
        #expect(Troubleshooter.advice(for: .init(connection: .receiving, device: full, contact: .notDetected)).map(\.id) == ["improveContact"])
        let watch = device("Watch", .bluetoothHeartRate, [.liveHeartRate])
        #expect(Troubleshooter.advice(for: .init(connection: .receiving, device: watch)).map(\.id) == ["noIntervals"])
    }
}
