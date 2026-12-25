import Foundation
import PulseCore
import Testing
@testable import PulseDevices

struct RRAssemblerTests {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private var assembler = RRAssembler(sourceID: SourceID("test"), origin: .liveBluetooth, identifiers: .seeded(1))

    private func packet(_ ticks: [UInt16], bpm: Int = 60, contact: SensorContact = .detected, trailing: Int = 0) -> HeartRateMeasurement {
        HeartRateMeasurement(bpm: bpm, contact: contact, rrTicks: ticks, trailingByteCount: trailing)
    }

    private func at(_ seconds: Double) -> Date { origin.addingTimeInterval(seconds) }

    /// A sensor that notifies once a second with the beats completed since. Returns the packets and true beat times.
    private func stream(seconds: Int, seed: UInt64, clockError: Double = 0) -> [(ticks: [UInt16], arrival: Double)] {
        var heart = SimulatedHeart(scenario: .steady, seed: seed, startingAt: 0)
        var jitter = SeededGenerator(seed: seed &+ 99)
        return (1...seconds).map { second in
            (heart.beats(until: Double(second) * (1 + clockError)), Double(second) + 0.02 + 0.2 * jitter.unit())
        }
    }

    @Test mutating func backDatesFromArrival() throws {
        var output = assembler.ingest(packet([1024, 512]), at: at(10))
        #expect(output.runs.isEmpty)
        output = assembler.interrupt(.disconnected)
        let run = try #require(output.runs.first)
        #expect(run.start == at(8.5))
        #expect(run.end == at(10))
        #expect(run.milliseconds == [1000, 500])
        #expect(output.breaks == [.disconnected])
    }

    @Test mutating func chunksOfOneRecordingAreContinuous() throws {
        var runs: [RRRun] = []
        let packets = stream(seconds: 600, seed: 3)
        for item in packets { runs += assembler.ingest(packet(item.ticks), at: at(item.arrival)).runs }
        runs += assembler.interrupt(.disconnected).runs
        #expect(Set(runs.map(\.recordingID)).count == 1)
        #expect(runs.map(\.sequence) == Array(0..<runs.count))
        #expect(runs.count >= 10)
        #expect(runs.flatMap(\.milliseconds) == packets.flatMap(\.ticks).map(HeartRateMeasurement.milliseconds))
        for run in runs.dropLast() { #expect((60..<63).contains(run.duration)) }
        for (a, b) in zip(runs, runs.dropFirst()) { #expect(abs(b.start.timeIntervalSince(a.end)) < 1.3) }
        #expect(Set(runs.map(\.id)).count == runs.count)
    }

    @Test(arguments: [0.0, 100e-6, -100e-6]) mutating func timestampsDoNotDriftOvernight(clockError: Double) throws {
        var worst = 0.0
        var recordings: Set<UUID> = []
        for item in stream(seconds: 8 * 3600, seed: 5, clockError: clockError) {
            for run in assembler.ingest(packet(item.ticks), at: at(item.arrival)).runs {
                recordings.insert(run.recordingID)
                worst = max(worst, abs(run.end.timeIntervalSince(at(item.arrival))))
            }
        }
        // 100 ppm over eight hours is 2.9 s. The end of each chunk still lands within one notification of its arrival.
        #expect(recordings.count == 1)
        #expect(worst < 1.5)
    }

    @Test mutating func slowHeartWithEmptyNotificationsIsContinuous() {
        // 30 bpm: every other notification has no beat.
        var breaks: [RRAssembler.BreakReason] = []
        for second in 1...120 {
            breaks += assembler.ingest(packet(second.isMultiple(of: 2) ? [2048] : [], bpm: 30), at: at(Double(second))).breaks
        }
        #expect(breaks.isEmpty)
    }

    @Test mutating func missingNotificationsBreakTheRecording() {
        for second in 1...10 { _ = assembler.ingest(packet([1024]), at: at(Double(second))) }
        let output = assembler.ingest(packet([1024]), at: at(14))
        #expect(output.breaks == [.missingBeats])
        #expect(output.runs.first?.milliseconds.count == 10)
        let next = assembler.interrupt(.disconnected).runs
        #expect(next.first?.start == at(13))
        #expect(next.first?.sequence == 0)
        #expect(next.first?.recordingID != output.runs.first?.recordingID)
    }

    @Test mutating func aSingleDelayedPacketDoesNotBreak() {
        for second in 1...10 { _ = assembler.ingest(packet([1024]), at: at(Double(second))) }
        // 11 arrives late, together with 12 and 13. All three are byte for byte the same.
        var outputs = [13.0, 13.001, 13.002].map { assembler.ingest(packet([1024]), at: at($0)) }
        outputs.append(assembler.ingest(packet([1024]), at: at(14)))
        #expect(outputs.allSatisfy { !$0.isDuplicate && $0.breaks.isEmpty })
        #expect(assembler.interrupt(.disconnected).runs.first?.milliseconds.count == 14)
    }

    @Test mutating func intervalsStoppingEndsTheRecordingBeforeTheyReturn() {
        for second in 1...5 { _ = assembler.ingest(packet([1024]), at: at(Double(second))) }
        var breaks: [RRAssembler.BreakReason] = []
        for second in 6...15 { breaks += assembler.ingest(packet([]), at: at(Double(second))).breaks }
        #expect(breaks == [.missingBeats])
    }

    @Test mutating func repeatedPacketIsDropped() {
        _ = assembler.ingest(packet([900]), at: at(1))
        _ = assembler.ingest(packet([1000]), at: at(2))
        #expect(assembler.ingest(packet([1000]), at: at(2.01)).isDuplicate)
        #expect(assembler.ingest(packet([1000]), at: at(2.02)).isDuplicate)
        #expect(!assembler.ingest(packet([1000]), at: at(3)).isDuplicate)
        #expect(assembler.interrupt(.disconnected).runs.first?.milliseconds.count == 3)
    }

    @Test mutating func equalConsecutiveReadingsAreKept() {
        for second in 1...30 { #expect(!assembler.ingest(packet([1000]), at: at(Double(second) * 0.9765625)).isDuplicate) }
        #expect(assembler.interrupt(.disconnected).runs.first?.milliseconds.count == 30)
    }

    @Test mutating func repeatWithoutIntervals() {
        _ = assembler.ingest(packet([]), at: at(1))
        #expect(assembler.ingest(packet([]), at: at(1.01)).isDuplicate)
        #expect(!assembler.ingest(packet([]), at: at(2)).isDuplicate)
    }

    @Test mutating func invalidIntervalSplitsThePacket() throws {
        _ = assembler.ingest(packet([1024]), at: at(1))
        let output = assembler.ingest(packet([1024, 0, 512]), at: at(2.5))
        #expect(output.breaks == [.invalidInterval])
        #expect(output.runs.first?.milliseconds == [1000, 1000])
        let rest = try #require(assembler.interrupt(.disconnected).runs.first)
        #expect(rest.milliseconds == [500])
        #expect(rest.end == at(2.5))
    }

    @Test(arguments: [UInt16(0), 245, 2458, 65535]) mutating func implausibleIntervalsAreNeverStored(_ ticks: UInt16) {
        #expect(assembler.ingest(packet([ticks]), at: at(1)).runs.isEmpty)
        #expect(assembler.interrupt(.disconnected).runs.isEmpty)
    }

    @Test mutating func contactLossInvalidRateAndDamageBreak() {
        let cases: [(HeartRateMeasurement, RRAssembler.BreakReason, Int)] = [
            (packet([1024], contact: .notDetected), .contactLost, 1),
            (packet([1024], bpm: 0), .invalidHeartRate, 1),
            (packet([1024], trailing: 1), .malformedPacket, 2),
        ]
        for (index, item) in cases.enumerated() {
            let base = Double(index) * 100
            _ = assembler.ingest(packet([1024]), at: at(base + 1))
            let output = assembler.ingest(item.0, at: at(base + 2))
            #expect(output.breaks == [item.1])
            #expect(output.runs.first?.milliseconds.count == item.2)
            #expect(assembler.pendingDuration == 0)
        }
    }

    @Test mutating func clockChangesBreak() {
        for second in 1...5 { _ = assembler.ingest(packet([1024]), at: at(Double(second))) }
        #expect(assembler.ingest(packet([1024]), at: at(-3600)).breaks == [.clockMismatch])
        #expect(assembler.ingest(packet([1024]), at: at(3600)).breaks == [.missingBeats])
    }

    @Test mutating func beatsFasterThanTimeBreak() {
        var breaks: [RRAssembler.BreakReason] = []
        for index in 1...12 { breaks += assembler.ingest(packet([1024, 1000 + UInt16(index)]), at: at(Double(index))).breaks }
        #expect(breaks.contains(.clockMismatch))
    }

    @Test mutating func flushKeepsTheRecordingGoing() throws {
        for second in 1...5 { _ = assembler.ingest(packet([1024]), at: at(Double(second))) }
        let first = try #require(assembler.flush().first)
        #expect(assembler.flush().isEmpty)
        _ = assembler.ingest(packet([1024]), at: at(6))
        let second = try #require(assembler.interrupt(.disconnected).runs.first)
        #expect(second.recordingID == first.recordingID)
        #expect(second.sequence == 1)
        #expect(second.start == first.end)
    }
}
