import Foundation
import PulseCore

public enum SimulationScenario: String, Hashable, Sendable, CaseIterable, Codable {
    case steady
    /// Warm-up, a hard effort and a recovery.
    case workout
    /// Like many watches: heart rate without heartbeat intervals.
    case heartRateOnly
    /// The sensor loses skin contact for 30 seconds every 3 minutes.
    case contactLoss
    /// The sensor goes out of range for 40 seconds every 4 minutes.
    case dropouts
    /// Connects and accepts the subscription, then sends nothing. A band whose firmware withholds data looks like this.
    case silent
    /// Every tenth packet is damaged.
    case malformedPackets
    case batteryDecline
    /// Connects, but has no Heart Rate Service.
    case unsupportedDevice
    /// The phone's Bluetooth is switched off.
    case bluetoothOff
    /// The user did not allow Bluetooth.
    case accessDenied
}

/// A heart that beats in virtual time. Reproducible for a given seed.
///
/// Intervals follow the target heart rate, modulated by breathing (respiratory sinus arrhythmia at
/// 0.25 Hz), a slower 0.1 Hz wave and a little noise. All three shrink as heart rate rises, as they do in
/// people. This is a plausible signal for demos and tests, not a physiological model.
struct SimulatedHeart: Sendable {
    let scenario: SimulationScenario
    private var generator: SeededGenerator
    /// Time of the most recent beat, in seconds since the simulation began.
    private(set) var lastBeat: Double
    /// When the wearer began to exercise and when they stopped.
    var exertion: (start: Double, end: Double?)?
    /// Beat times are rounded to whole ticks, and the remainder carried over, so the intervals add up exactly.
    private var recent: [UInt16] = []

    init(scenario: SimulationScenario, seed: UInt64, startingAt time: Double) {
        self.scenario = scenario
        generator = SeededGenerator(seed: seed)
        lastBeat = time
    }

    static func targetBPM(_ scenario: SimulationScenario, at time: Double) -> Double {
        guard scenario == .workout else { return 60 + 3 * sin(time / 97) }
        return switch time {
        case ..<60: 72
        case ..<360: 72 + 78 * (time - 60) / 300
        case ..<900: 150 + 14 * sin((time - 360) / 60)
        default: 95 + 55 * exp(-(time - 900) / 90)
        }
    }

    /// Intervals of the beats completed up to `time`.
    mutating func beats(until time: Double) -> [UInt16] {
        var completed: [UInt16] = []
        while true {
            var ahead = self
            let interval = ahead.nextInterval()
            guard ahead.lastBeat <= time else { return completed }
            self = ahead
            completed.append(interval)
        }
    }

    /// The average over the last few beats, as real sensors report it.
    var displayedBPM: Int {
        guard !recent.isEmpty else { return Int(target.rounded()) }
        let mean = Double(recent.reduce(0) { $0 + Int($1) }) / Double(recent.count) / 1024
        return Int((60 / mean).rounded())
    }

    /// Exercise raises heart rate within a minute or two, and rest brings it down again at a similar pace.
    private var target: Double {
        let base = Self.targetBPM(scenario, at: lastBeat)
        guard scenario != .workout, let exertion else { return base }
        func approach(_ seconds: Double) -> Double { 1 - exp(-max(0, seconds) / 50) }
        let reached = approach((exertion.end ?? lastBeat) - exertion.start)
        let left = exertion.end.map { 1 - approach(lastBeat - $0) } ?? 1
        return base + (146 + 10 * sin(lastBeat / 70) - base) * reached * left
    }

    private mutating func nextInterval() -> UInt16 {
        let bpm = target
        // Full variability at rest, almost none at 160 bpm.
        let calm = min(1, max(0.05, (160 - bpm) / 100))
        let breathing = 0.045 * sin(2 * .pi * 0.25 * lastBeat)
        let slowWave = 0.02 * sin(2 * .pi * 0.1 * lastBeat + 1)
        let noise = 0.012 * generator.gaussian()
        let seconds = 60 / bpm * (1 + calm * (breathing + slowWave + noise))
        let ticks = UInt16((min(max(seconds, 0.27), 2.2) * 1024).rounded())
        lastBeat += Double(ticks) / 1024
        recent = (recent + [ticks]).suffix(8)
        return ticks
    }
}

/// The simulated radio and sensor. Takes the same commands as CoreBluetooth and schedules the same events.
struct SimulatedPeripheral: Sendable {
    enum Occurrence: Hashable, Sendable {
        case event(CentralEvent)
        case notify(link: Int)
        case batteryTick(link: Int)
        case leaveRange
        case enterRange
    }

    private struct Scheduled: Sendable {
        var time: Double
        var order: Int
        var occurrence: Occurrence
    }

    static let contactLossPeriod = 180.0
    static let dropoutPeriod = 240.0

    let id: UUID
    let name: String
    let scenario: SimulationScenario
    private var heart: SimulatedHeart
    private var queue: [Scheduled] = []
    private var order = 0

    private var isInRange = true
    private var hasPendingConnection = false
    /// Counts links, so that notifications scheduled on an earlier link are dropped.
    private var link = 0
    private var isLinked = false
    private var isNotifying = false
    private var rangeScheduled = false
    private var packets = 0
    private var battery: Int
    private var heartSeed: SeededGenerator

    init(scenario: SimulationScenario, seed: UInt64) {
        self.scenario = scenario
        var generator = SeededGenerator(seed: seed)
        id = generator.uuid()
        name = switch scenario {
        case .silent: "Simulated WHOOP band"
        case .unsupportedDevice: "Simulated speaker"
        default: "Simulated heart rate sensor"
        }
        heartSeed = generator
        heart = SimulatedHeart(scenario: scenario, seed: heartSeed.next(), startingAt: 0)
        battery = scenario == .batteryDecline ? 24 : 82
    }

    var nextTime: Double? { queue.map(\.time).min() }

    /// Removes everything due at the earliest time up to `limit`.
    mutating func next(until limit: Double) -> (time: Double, events: [CentralEvent])? {
        guard let index = queue.indices.min(by: { (queue[$0].time, queue[$0].order) < (queue[$1].time, queue[$1].order) }),
              queue[index].time <= limit else { return nil }
        let scheduled = queue.remove(at: index)
        return (scheduled.time, occur(scheduled.occurrence, at: scheduled.time))
    }

    mutating func perform(_ command: ConnectionCommand, at time: Double) {
        switch command {
        case .startScan:
            if isInRange {
                schedule(.event(.discovered(id: id, name: name, signalStrength: -58, isConnectedToPhone: false)), at: time + 0.8)
            }
        case .connect(let target):
            guard target == id else {
                schedule(.event(.link(.deviceNotFound(target))), at: time)
                return
            }
            hasPendingConnection = true
            connectIfPossible(at: time)
        case .cancelConnection(let target):
            guard target == id else { return }
            hasPendingConnection = false
            if isLinked {
                endLink()
                schedule(.event(.link(.disconnected(id))), at: time + 0.05)
            }
        case .discoverServices:
            guard isLinked else { return }
            schedule(.event(.link(.servicesDiscovered(id, hasHeartRate: scenario != .unsupportedDevice))), at: time + 0.3)
        case .subscribe:
            guard isLinked else { return }
            schedule(.event(.link(.subscribed(id))), at: time + 0.1)
            guard scenario != .silent else { return }
            isNotifying = true
            let exertion = heart.exertion
            heart = SimulatedHeart(scenario: scenario, seed: heartSeed.next(), startingAt: time)
            heart.exertion = exertion
            schedule(.notify(link: link), at: time + 1)
        case .resubscribe:
            guard isLinked else { return }
            schedule(.event(.link(.subscribed(id))), at: time + 0.2)
        case .readDetails:
            guard isLinked else { return }
            let details: [(DeviceInformationField, String)] = [
                (.manufacturer, "Pulse Simulator"), (.model, scenario.rawValue), (.firmwareRevision, "1.0\0"),
            ]
            for (field, text) in details {
                schedule(.event(.information(id, field, Data(text.utf8))), at: time + 0.2)
            }
            schedule(.batteryTick(link: link), at: time + 0.3)
        case .stopScan, .wake, .cancelWake:
            break
        }
    }

    mutating func setExercising(_ isExercising: Bool, at time: Double) {
        if isExercising { heart.exertion = (time, nil) } else if heart.exertion?.end == nil { heart.exertion?.end = time }
    }

    /// Switching the radio off drops the link and every request without a callback, as iOS does.
    mutating func setRadio(isOn: Bool, at time: Double) {
        guard !isOn else { return }
        hasPendingConnection = false
        endLink()
        queue.removeAll { if case .event = $0.occurrence { true } else { false } }
    }

    // MARK: - Private

    private mutating func occur(_ occurrence: Occurrence, at time: Double) -> [CentralEvent] {
        switch occurrence {
        case .event(let event):
            if case .link(.connected) = event {
                // Range or intent may have changed since this was scheduled.
                guard hasPendingConnection, isInRange, !isLinked else { return [] }
                hasPendingConnection = false
                isLinked = true
                link += 1
                if scenario == .dropouts, !rangeScheduled {
                    rangeScheduled = true
                    schedule(.leaveRange, at: time + 90)
                }
                return [.name(id, name), event]
            }
            return [event]
        case .notify(let scheduledLink):
            guard isNotifying, scheduledLink == link else { return [] }
            schedule(.notify(link: link), at: time + 1)
            return [.heartRate(id, packet(at: time))]
        case .batteryTick(let scheduledLink):
            guard isLinked, scheduledLink == link else { return [] }
            defer { battery = max(1, battery - 1) }
            schedule(.batteryTick(link: link), at: time + (scenario == .batteryDecline ? 60 : 3600))
            return [.battery(id, Data([UInt8(clamping: battery)]))]
        case .leaveRange:
            isInRange = false
            schedule(.enterRange, at: time + 40)
            schedule(.leaveRange, at: time + Self.dropoutPeriod)
            guard isLinked else { return [] }
            endLink()
            return [.link(.disconnected(id))]
        case .enterRange:
            isInRange = true
            connectIfPossible(at: time)
            return []
        }
    }

    private mutating func packet(at time: Double) -> Data {
        packets += 1
        let ticks = heart.beats(until: time)
        if scenario == .malformedPackets, packets.isMultiple(of: 10) { return damagedPacket(ticks) }

        var measurement = HeartRateMeasurement(bpm: heart.displayedBPM, contact: .detected, rrTicks: ticks)
        switch scenario {
        case .heartRateOnly:
            measurement.rrTicks = []
            measurement.contact = .notSupported
        case .contactLoss:
            let phase = time.truncatingRemainder(dividingBy: Self.contactLossPeriod)
            if (60..<90).contains(phase) {
                measurement.contact = .notDetected
                measurement.rrTicks = []
            }
        default: break
        }
        return HeartRateMeasurementParser.encode(measurement)
    }

    private func damagedPacket(_ ticks: [UInt16]) -> Data {
        let whole = HeartRateMeasurementParser.encode(
            HeartRateMeasurement(bpm: heart.displayedBPM, contact: .detected, rrTicks: ticks.isEmpty ? [1000] : ticks))
        return switch (packets / 10) % 4 {
        case 0: Data()
        case 1: whole.prefix(1)
        case 2: whole.dropLast()
        default: HeartRateMeasurementParser.encode(HeartRateMeasurement(bpm: 0, contact: .detected))
        }
    }

    private mutating func connectIfPossible(at time: Double) {
        guard hasPendingConnection, isInRange, !isLinked else { return }
        schedule(.event(.link(.connected(id))), at: time + 0.4)
    }

    private mutating func endLink() {
        isLinked = false
        isNotifying = false
    }

    private mutating func schedule(_ occurrence: Occurrence, at time: Double) {
        order += 1
        queue.append(Scheduled(time: time, order: order, occurrence: occurrence))
    }
}
