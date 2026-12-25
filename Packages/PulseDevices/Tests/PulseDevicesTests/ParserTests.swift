import Foundation
import PulseCore
import Testing
@testable import PulseDevices

private func bytes(_ hex: String) -> Data {
    Data(hex.split(separator: " ").map { UInt8($0, radix: 16)! })
}

struct HeartRateParserTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var hex: String
        var expected: HeartRateMeasurement
        var testDescription: String { name }
    }

    static let cases = [
        Case(name: "real WHOOP 5.0 packet", hex: "10 51 E5 02 EC 02", expected: .init(bpm: 81, rrTicks: [741, 748])),
        Case(name: "8-bit", hex: "00 3C", expected: .init(bpm: 60)),
        Case(name: "16-bit", hex: "01 3C 00", expected: .init(bpm: 60)),
        Case(name: "16-bit above 255", hex: "01 2C 01", expected: .init(bpm: 300)),
        Case(name: "contact detected", hex: "06 3C", expected: .init(bpm: 60, contact: .detected)),
        Case(name: "contact lost", hex: "04 3C", expected: .init(bpm: 60, contact: .notDetected)),
        Case(name: "detected bit without support", hex: "02 3C", expected: .init(bpm: 60, contact: .notSupported)),
        Case(name: "energy", hex: "08 3C 34 12", expected: .init(bpm: 60, energyExpendedKilojoules: 0x1234)),
        Case(name: "energy at its limit", hex: "08 3C FF FF", expected: .init(bpm: 60, energyExpendedKilojoules: 65535)),
        Case(name: "everything", hex: "1F 50 00 0A 00 00 04 00 03", expected:
            .init(bpm: 80, contact: .detected, energyExpendedKilojoules: 10, rrTicks: [1024, 768])),
        Case(name: "nine intervals", hex: "10 C8 2C 01 2D 01 2E 01 2F 01 30 01 31 01 32 01 33 01 34 01", expected:
            .init(bpm: 200, rrTicks: Array(300...308))),
        Case(name: "interval flag, no intervals", hex: "10 3C", expected: .init(bpm: 60)),
        Case(name: "odd trailing byte", hex: "10 51 E5 02 EC", expected: .init(bpm: 81, rrTicks: [741], trailingByteCount: 1)),
        Case(name: "bytes no flag explains", hex: "00 3C 01 02", expected: .init(bpm: 60, trailingByteCount: 2)),
        Case(name: "reserved bits ignored", hex: "E0 3C", expected: .init(bpm: 60)),
        Case(name: "zero", hex: "00 00", expected: .init(bpm: 0)),
    ]

    @Test(arguments: cases) func parses(_ testCase: Case) throws {
        #expect(try HeartRateMeasurementParser.parse(bytes(testCase.hex)) == testCase.expected)
    }

    @Test func intervalsAreExact() throws {
        let measurement = try HeartRateMeasurementParser.parse(bytes("10 51 E5 02 EC 02"))
        #expect(measurement.rrMilliseconds == [723.6328125, 730.46875])
        for ticks in UInt16.min...UInt16.max {
            #expect(Double(HeartRateMeasurement.milliseconds(ticks)) == Double(ticks) * 1000 / 1024)
        }
    }

    @Test(arguments: [
        ("", HeartRateParseError.empty), ("10", .truncatedHeartRate), ("01", .truncatedHeartRate),
        ("01 3C", .truncatedHeartRate), ("08 3C", .truncatedEnergyExpended), ("08 3C 01", .truncatedEnergyExpended),
        ("09 3C 00", .truncatedEnergyExpended), ("09 3C 00 01", .truncatedEnergyExpended),
    ])
    func rejectsTruncated(_ hex: String, _ error: HeartRateParseError) {
        #expect(throws: error) { try HeartRateMeasurementParser.parse(bytes(hex)) }
    }

    @Test func everyPrefixOfAFullPacketIsHandled() {
        let full = bytes("1F 50 00 0A 00 00 04 00 03")
        for count in 0..<full.count {
            let result = Result { try HeartRateMeasurementParser.parse(full.prefix(count)) }
            switch count {
            case 0: #expect(result.failure == .empty)
            case 1, 2: #expect(result.failure == .truncatedHeartRate)
            case 3, 4: #expect(result.failure == .truncatedEnergyExpended)
            default:
                let value = try? result.get()
                #expect(value?.rrTicks.count == (count - 5) / 2)
                #expect(value?.trailingByteCount == (count - 5) % 2)
            }
        }
    }

    @Test func acceptsSlices() throws {
        let slice = bytes("FF FF 10 51 E5 02").dropFirst(2)
        #expect(slice.startIndex == 2)
        #expect(try HeartRateMeasurementParser.parse(slice) == .init(bpm: 81, rrTicks: [741]))
    }

    @Test(arguments: [(0, HeartRateMeasurement.Validity.zero), (24, .implausible), (25, .valid), (250, .valid), (251, .implausible), (65535, .implausible)])
    func reportsValidity(_ bpm: Int, _ validity: HeartRateMeasurement.Validity) {
        #expect(HeartRateMeasurement(bpm: bpm).validity == validity)
    }

    @Test(arguments: 0..<8) func randomBytesNeverCrash(seed: UInt64) {
        var generator = SeededGenerator(seed: seed)
        for _ in 0..<5000 {
            let data = Data((0..<Int.random(in: 0...24, using: &generator)).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
            guard let value = try? HeartRateMeasurementParser.parse(data) else { continue }
            // Everything read is accounted for.
            let used = 1 + (data[0] & 1 == 1 ? 2 : 1) + (value.energyExpendedKilojoules == nil ? 0 : 2) + value.rrTicks.count * 2
            #expect(used + value.trailingByteCount == data.count)
            _ = try? BatteryLevelParser.parse(data)
            _ = try? DeviceInformationParser.parse(data)
        }
    }

    @Test func encodingRoundTrips() throws {
        for wide in [false, true] {
            for contact in [SensorContact.notSupported, .notDetected, .detected] {
                let value = HeartRateMeasurement(bpm: 142, contact: contact, energyExpendedKilojoules: wide ? 7 : nil, rrTicks: [400, 65535])
                #expect(try HeartRateMeasurementParser.parse(HeartRateMeasurementParser.encode(value, forceWide: wide)) == value)
            }
        }
    }
}

private extension Result where Failure == any Error {
    var failure: HeartRateParseError? {
        if case .failure(let error) = self { error as? HeartRateParseError } else { nil }
    }
}

struct DeviceDetailParserTests {
    @Test func battery() throws {
        #expect(try BatteryLevelParser.parse(Data([0])) == 0)
        #expect(try BatteryLevelParser.parse(Data([100])) == 100)
        #expect(throws: DeviceDetailParseError.batteryOutOfRange(101)) { try BatteryLevelParser.parse(Data([101])) }
        #expect(throws: DeviceDetailParseError.batteryOutOfRange(255)) { try BatteryLevelParser.parse(Data([255])) }
        #expect(throws: DeviceDetailParseError.empty) { try BatteryLevelParser.parse(Data()) }
    }

    @Test func text() throws {
        #expect(try DeviceInformationParser.parse(Data("50.43.2.0\0\0\0".utf8)) == "50.43.2.0")
        #expect(try DeviceInformationParser.parse(Data(" Polar Électro \n".utf8)) == "Polar Électro")
        #expect(throws: DeviceDetailParseError.invalidText) { try DeviceInformationParser.parse(Data([0x50, 0xFF, 0xFE])) }
        #expect(throws: DeviceDetailParseError.empty) { try DeviceInformationParser.parse(Data([0, 0])) }
        #expect(throws: DeviceDetailParseError.empty) { try DeviceInformationParser.parse(Data()) }
    }
}
