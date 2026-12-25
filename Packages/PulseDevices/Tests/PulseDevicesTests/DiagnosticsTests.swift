import Foundation
import PulseCore
import Testing
@testable import PulseDevices

struct DiagnosticsTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func ringBufferKeepsTheNewest() {
        var log = DiagnosticsLog(capacity: 3)
        for index in 0..<8 { log.record(.state, "\(index)", at: start + Double(index)) }
        #expect(log.entries.map(\.detail) == ["5", "6", "7"])
        #expect(log.entries.map(\.seconds) == [5, 6, 7])
        #expect(log.discardedEntries == 5)
    }

    @Test func packetTiming() {
        var log = DiagnosticsLog()
        for second in [0.0, 1, 2, 6] { log.countPacket(at: start + second) }
        #expect(log.counters.averagePacketSpacing == 2)
        #expect(log.counters.longestPacketSpacing == 4)
        log.linkEnded()
        log.countPacket(at: start + 900)
        #expect(log.counters.longestPacketSpacing == 4)
        #expect(log.counters.packets == 5)
    }

    @Test(arguments: [
        ("50.43.2.0", "50.43.2.0"), ("WG50_r52", "WG50_r52"), ("Forerunner 965", "Forerunner 965"), ("Electro", "Electro"),
        ("H10 A1B2C3D4", "H10 [removed]"), ("SN 4A0934182", "SN [removed]"),
        ("6BA7B810-9DAD-11D1-80B4-00C04FD430C8", "[removed]"), ("a0:9e:1a:01:02:03", "[removed]"),
        ("Alex's Band v2", "[removed] v2"),
    ]) func redaction(_ text: String, _ expected: String) {
        #expect(Redactor(names: ["Alex's Band"]).redact(text) == expected)
    }

    @Test func reportHoldsNoIdentityAndNoReadings() async throws {
        var session = WearableSession(configuration: .init(jitterSeed: 1))
        let id = UUID()
        var now = start
        _ = session.connect(to: id, at: now)
        let serial = "5AG0934182"
        let events: [CentralEvent] = [
            .link(.authorizationChanged(.allowed)), .link(.powerChanged(.on)), .name(id, "Alex's WHOOP \(serial)"),
            .link(.connected(id)), .link(.servicesDiscovered(id, hasHeartRate: true)), .link(.subscribed(id)),
            .information(id, .manufacturer, Data("WHOOP Inc.".utf8)), .information(id, .model, Data("Band \(serial)".utf8)),
            .information(id, .firmwareRevision, Data("50.43.2.0".utf8)), .battery(id, Data([77])),
        ]
        for event in events { _ = session.handle(event, at: now) }
        for index in 0..<100 {
            now += 1
            let ticks = UInt16(541 + index % 2)
            _ = session.handle(.heartRate(id, HeartRateMeasurementParser.encode(.init(bpm: 113, contact: .detected, rrTicks: [ticks, ticks]))), at: now)
        }
        _ = session.handle(.heartRate(id, Data([0x10])), at: now + 1)
        _ = session.handle(.link(.disconnected(id)), at: now + 2)

        let report = session.report(at: now + 3)
        let json = String(decoding: try report.json(), as: UTF8.self)
        for output in [report.text, json] {
            for secret in ["Alex", serial, id.uuidString, "113", "541", "542", "77"] {
                #expect(!output.localizedCaseInsensitiveContains(secret), "\(secret)")
            }
            #expect(output.contains("50.43.2.0"))
            #expect(output.contains("malformedPacket"))
            #expect(!output.contains("\u{2014}"))
        }
        #expect(report.counters.packets == 101)
        #expect(report.counters.malformedPackets == 1)
        #expect(report.counters.linksEstablished == 1)
        #expect(report.counters.linksEnded == 1)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode(DiagnosticsReport.self, from: report.json()) == report)
    }

    @Test func logStaysBoundedThroughANoisyNight() async {
        let provider = SimulatedWearableProvider(scenario: .malformedPackets, startDate: start, pace: .manual)
        await provider.connect(to: provider.deviceID)
        await provider.advance(by: 8 * 3600)
        let report = await provider.diagnostics()
        #expect(report.entries.count == 500)
        #expect(report.discardedEntries > 0)
        #expect(report.counters.malformedPackets > 2000)
    }
}

struct SessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let id = UUID()

    private func linkedSession() -> WearableSession {
        var session = WearableSession(configuration: .init(jitterSeed: 1))
        _ = session.connect(to: id, at: start)
        for event in [ConnectionEvent.authorizationChanged(.allowed), .powerChanged(.on), .connected(id),
                      .servicesDiscovered(id, hasHeartRate: true), .subscribed(id)] {
            _ = session.handle(.link(event), at: start)
        }
        return session
    }

    private func packet(_ measurement: HeartRateMeasurement) -> CentralEvent {
        .heartRate(id, HeartRateMeasurementParser.encode(measurement))
    }

    @Test func intervalsAreNeverMadeUpFromHeartRate() {
        var session = linkedSession()
        var updates: [WearableUpdate] = []
        for second in 1...300 { updates += session.handle(packet(.init(bpm: 60)), at: start + Double(second)).updates }
        updates += session.flush()
        #expect(!updates.contains { if case .heartbeatIntervals = $0 { true } else { false } })
    }

    @Test func repeatedPacketsAreCountedOnce() {
        var session = linkedSession()
        _ = session.handle(packet(.init(bpm: 60, rrTicks: [1024])), at: start + 1)
        let first = session.handle(packet(.init(bpm: 60, rrTicks: [1020])), at: start + 2)
        let second = session.handle(packet(.init(bpm: 60, rrTicks: [1020])), at: start + 2.01)
        #expect(first.updates.contains { if case .heartRate = $0 { true } else { false } })
        #expect(second.updates.isEmpty)
        #expect(session.log.counters.repeatedPackets == 1)
    }

    @Test func silenceWhileSuspendedStillLeavesAGap() {
        var session = linkedSession()
        _ = session.handle(packet(.init(bpm: 60)), at: start + 1)
        let output = session.handle(packet(.init(bpm: 61)), at: start + 100)
        let gaps = output.updates.compactMap { if case .gapClosed(let gap) = $0 { gap } else { nil } }
        #expect(gaps.map(\.reason) == [.noMeasurements])
        #expect(gaps.first?.start == start + 1)
        #expect(gaps.first?.end == start + 100)
    }

    @Test func zeroHeartRateIsReportedAndCountsAsSilence() {
        var session = linkedSession()
        var updates: [WearableUpdate] = []
        for second in 1...20 {
            updates += session.handle(packet(.init(bpm: 0)), at: start + Double(second)).updates
            if second == 16 { _ = session.handle(.link(.timerFired), at: start + 16) }
        }
        #expect(updates.count == 20)
        #expect(updates.allSatisfy { if case .invalidMeasurement = $0 { true } else { false } })
        guard case .connectedWithoutMeasurements = session.snapshot.connection else { Issue.record("not silent"); return }
    }

    @Test func switchingSensorsKeepsTheirRecordsApart() {
        var session = linkedSession()
        _ = session.handle(packet(.init(bpm: 60, rrTicks: [1024])), at: start + 1)
        let other = UUID()
        let output = session.connect(to: other, at: start + 2)
        let runs = output.updates.compactMap { if case .heartbeatIntervals(let run) = $0 { run } else { nil } }
        #expect(runs.map(\.sourceID) == [.bluetooth(id)])
        #expect(session.snapshot.device?.id == other)
        #expect(session.snapshot.freshness == .none)
        // Going back finds the saved device, not a new one.
        _ = session.connect(to: id, at: start + 3)
        #expect(session.snapshot.device?.capabilities == [.liveHeartRate, .heartbeatIntervals])
    }

    @Test func invalidBatteryAndTextAreIgnored() {
        var session = linkedSession()
        _ = session.handle(.battery(id, Data([200])), at: start)
        _ = session.handle(.information(id, .model, Data([0xFF, 0xFE])), at: start)
        #expect(session.snapshot.device?.batteryPercent == nil)
        #expect(session.snapshot.device?.model == nil)
        #expect(session.snapshot.device?.capabilities.isEmpty == true)
    }
}
