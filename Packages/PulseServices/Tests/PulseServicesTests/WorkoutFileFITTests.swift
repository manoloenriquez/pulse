import Foundation
import PulseCore
import PulseStore
import Testing
@testable import PulseServices

private let epoch = 1_100_000_030
private let start = Date(timeIntervalSince1970: Double(epoch + 631_065_600))

func bytes(_ value: Int, _ width: Int, big: Bool = false) -> [UInt8] {
    (0..<width).map { UInt8(truncatingIfNeeded: value >> ((big ? width - 1 - $0 : $0) * 8)) }
}

private struct Writer {
    var body: [UInt8] = []
    typealias Field = (id: UInt8, size: Int, type: UInt8)

    init(manufacturer: Int = 1, type: Int = 4) {
        define(0, [(0, 1, 0), (1, 2, 0x84)])
        body += [0, UInt8(type)] + bytes(manufacturer, 2)
    }

    mutating func define(_ id: Int, _ fields: [Field], local: UInt8 = 0, big: Bool = false, developer: UInt8 = 0) {
        body += [(developer == 0 ? 64 : 96) | local, 0, big ? 1 : 0] + bytes(id, 2, big: big) + [UInt8(fields.count)]
        for field in fields { body += [field.id, UInt8(field.size), field.type] }
        if developer > 0 { body += [1, 4, developer, 0] }
    }

    mutating func record(_ offset: Int, _ hr: UInt8) {
        define(20, [(253, 4, 0x86), (0, 4, 0x85), (1, 4, 0x85), (3, 1, 2)])
        body += [0] + bytes(epoch + offset, 4) + bytes(1 << 29, 4) + bytes(-(1 << 30), 4) + [hr]
    }

    mutating func timer(_ offset: Int, _ action: UInt8) {
        define(21, [(253, 4, 0x86), (0, 1, 0), (1, 1, 0)])
        body += [0] + bytes(epoch + offset, 4) + [0, action]
    }

    mutating func session(_ sport: UInt8, sub: UInt8 = 0, offset: Int = 0, duration: Int = 120,
                          extra: [(UInt8, Int, Int)] = []) {
        let fields: [Field] = extra.map { ($0.0, $0.1, $0.1 == 1 ? 2 : ($0.1 == 2 ? 0x84 : 0x86)) }
        define(18, [(2, 4, 0x86), (5, 1, 0), (6, 1, 0), (7, 4, 0x86)] + fields)
        body += [0] + bytes(epoch + offset, 4) + [sport, sub] + bytes(duration * 1000, 4)
        for (_, width, value) in extra { body += bytes(value, width) }
    }

    func file(header: Int = 14) -> Data {
        var data = [UInt8(header), 0x20, 0, 0] + bytes(body.count, 4) + Array(".FIT".utf8)
        if header == 14 { data += [0, 0] }
        data += body
        var crc = 0
        for byte in data {
            crc ^= Int(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xA001 : crc >> 1 }
        }
        return Data(data + bytes(crc, 2))
    }
}

func runFile() -> Data {
    var w = Writer()
    w.record(0, 130)
    w.timer(10, 4)
    w.timer(15, 0)
    w.record(15, 160)
    w.record(60, 170)
    w.session(1, sub: 3, extra: [
        (9, 4, 100_050), (11, 2, 50), (16, 1, 155), (17, 1, 185), (18, 1, 85), (92, 1, 64),
        (22, 2, 20), (23, 2, 10), (20, 2, 200), (8, 4, 115_000)
    ])
    w.define(34, [(253, 4, 0x86), (5, 4, 0x86)])
    w.body += [0] + bytes(epoch + 120, 4) + bytes(epoch + 120 + 28_800, 4)
    return w.file()
}

func decode(_ data: Data) throws -> [WorkoutImport] {
    try WorkoutFile.read(data, timeZone: .gmt).workouts
}

struct WorkoutFileFITTests {
    @Test func `run carries its source and only the details listed for trail running`() throws {
        let item = try #require(decode(runFile()).first)
        let w = item.workout
        #expect(item.isActivityKnown && w.activity == .trailRun)
        #expect(item.source == .file(.garmin) && w.sourceID == .file(.garmin))
        #expect(w.origin == .imported && w.externalID == nil && w.activeEnergyKilocalories == nil)
        #expect(w.start == start && w.end == start + 120)
        #expect(w.distanceMeters == 1000.5 && w.elevationGainMeters == 20 && w[.elevationLoss] == 10)
        #expect(w[.averageCadence] == 171 && w[.averagePower] == nil)
        #expect(w.averageHeartRate == 155 && w.maximumHeartRate == 185)
        #expect(w.pauses == [DateInterval(start: start + 10, duration: 5)])
        #expect(item.route.map(\.startsSegment) == [nil, true, nil])
        #expect(item.route.first?.latitude == 45 && item.route.first?.longitude == -90)
        #expect(item.heartRate.map(\.bpm) == [130, 160, 170])
        #expect(item.heartRate.allSatisfy { $0.sourceID == item.source.id && $0.origin == .fileImport })
        #expect(TimeZone(identifier: w.timeZoneIdentifier)?.secondsFromGMT(for: start) == 28_800)
        let manila = try #require(TimeZone(identifier: "Asia/Manila"))
        #expect(try WorkoutFile.read(runFile(), timeZone: manila).workouts.first?.workout.timeZoneIdentifier == manila.identifier)
    }

    @Test func `big endian arrays developer fields and rolling timestamps survive local redefinition`() throws {
        var w = Writer(manufacturer: 294)
        w.record(0, 110)
        w.define(20, [(0, 4, 0x85), (1, 4, 0x85), (2, 2, 0x84), (78, 4, 0x86),
                      (6, 2, 0x84), (73, 4, 0x86), (3, 2, 2)], local: 2, big: true, developer: 3)
        for offset in [1, 3, 8] {
            w.body += [0xC0 | UInt8((epoch + offset) & 31)]
            w.body += bytes(-(1 << 29), 4, big: true) + bytes(1 << 30, 4, big: true)
            w.body += bytes(2600, 2, big: true) + bytes(3000, 4, big: true)
            w.body += bytes(1200, 2, big: true) + bytes(2500, 4, big: true) + [150, 25, 1, 2, 3]
        }
        let item = try #require(decode(w.file(header: 12)).first)
        #expect(item.source.kind == .coros && !item.isActivityKnown)
        #expect(item.route.map(\.timestamp) == [start, start + 1, start + 3, start + 8])
        #expect(item.route.last?.altitude == 100 && item.route.last?.speed == 2.5)
        #expect(item.route.last?.latitude == -45 && item.route.last?.longitude == 90)
        #expect(item.heartRate.map(\.bpm) == [110, 150, 150, 150])
    }

    @Test func `invalid values stay missing without dropping good fields`() throws {
        var w = Writer(manufacturer: 15)
        w.record(0, 255)
        w.record(1, 24)
        w.record(2, 251)
        w.define(20, [(253, 4, 0x86), (0, 4, 0x85), (1, 4, 0x85), (3, 1, 2), (6, 4, 0x88), (78, 1, 0x86)])
        for lat in [0, Int(Int32.max), 1 << 30 | 1] {
            w.body += [0] + bytes(epoch + 10, 4) + bytes(lat, 4) + bytes(0, 4) + [130, 255, 255, 255, 255, 1]
        }
        w.session(222, extra: [(9, 4, -1), (16, 1, 255), (17, 1, 20), (22, 2, -1)])
        let item = try #require(decode(w.file()).first)
        #expect(item.route.count == 3 && item.heartRate.count == 1)
        #expect(item.workout.distanceMeters == nil && item.workout.elevationGainMeters == nil)
        #expect(item.workout.averageHeartRate == 130 && item.workout.maximumHeartRate == 130)
        #expect(item.source.kind == .file && !item.isActivityKnown && item.workout.activity == .custom)
    }

    @Test func `transitions are skipped and samples follow their session`() throws {
        var w = Writer()
        for i in [0, 10, 20, 30, 40] { w.record(i, UInt8(i + 100)) }
        w.session(5, sub: 18, duration: 12)
        w.session(3, offset: 12, duration: 15)
        w.session(2, sub: 8, offset: 27, duration: 13, extra: [
            (18, 1, 77), (20, 2, 250), (15, 2, 3000), (125, 4, 4500), (8, 4, 12_000)
        ])
        let items = try decode(w.file())
        #expect(items.map(\.workout.activity) == [.openWaterSwimming, .mountainBiking])
        #expect(items.map { $0.heartRate.map(\.bpm) } == [[100, 110], [130, 140]])
        let bike = try #require(items.last?.workout)
        #expect(bike[.cyclingCadence] == 77 && bike[.averagePower] == 250 && bike[.maximumSpeed] == 4.5)
        #expect(bike.pauses.isEmpty)
    }

    @Test func `a pool swim needs no route and chains sort by time`() throws {
        var pool = Writer(manufacturer: 123), ski = Writer(), rugby = Writer()
        pool.session(5, sub: 17, extra: [(26, 2, 2), (33, 2, 20), (44, 2, 2500), (10, 4, 300)])
        ski.session(13, sub: 37, offset: 300, extra: [(23, 2, 800), (26, 2, 8)])
        rugby.session(72, offset: 600)
        let items = try decode(rugby.file() + ski.file() + pool.file())
        try #require(items.map(\.workout.activity) == [.swimming, .downhillSkiing, .custom])
        let swim = try #require(items.first)
        #expect(swim.route.isEmpty && swim.heartRate.isEmpty && swim.source.kind == .polar)
        #expect(swim.workout[.lengths] == 20 && swim.workout[.poolLength] == 25 && swim.workout[.strokes] == 300)
        #expect(items[1].workout[.elevationLoss] == 800 && items[1].workout[.runs] == nil)
        #expect(items.last?.isActivityKnown == true && items.last?.workout.title == "Rugby")
    }

    @Test func `truncation and bad checksums need usable timed records`() throws {
        var w = Writer()
        w.record(0, 105)
        w.record(10, 155)
        w.record(20, 140)
        var file = w.file()
        file[file.count - 1] ^= 1
        #expect(try decode(file).first?.route.count == 3)
        #expect(try decode(file.dropLast(8)).first?.route.count == 2)
        #expect(throws: WorkoutFileError.damaged) { try decode(file.prefix(20)) }
        var swim = Writer()
        swim.session(5)
        #expect(throws: WorkoutFileError.damaged) { try decode(swim.file().dropLast()) }
        #expect(throws: WorkoutFileError.noWorkout) { try decode(Writer(type: 6).file()) }
        #expect(throws: WorkoutFileError.unsupported) { try decode(Data([1, 2, 3])) }
    }

    @Test func `reimporting the recording is idempotent`() async throws {
        let database = try PulseDatabase.inMemory()
        let item = try #require(decode(runFile()).first)
        #expect(try await database.importFile(item) == .added(item.workout.id))
        let again = try #require(decode(runFile()).first)
        #expect(try await database.importFile(again) == .unchanged(item.workout.id))
    }

    @Test func `sport specialisations and manufacturer numbers come from the profile`() throws {
        let cases: [(UInt8, UInt8, ActivityType, Int, SourceKind)] = [
            (1, 4, .outdoorRun, 2, .garmin), (1, 58, .indoorRun, 23, .suunto), (2, 58, .indoorCycling, 32, .wahoo),
            (4, 14, .rowing, 305, .whoop), (14, 38, .snowboarding, 339, .amazfit), (64, 85, .padel, 348, .huawei),
            (10, 43, .yoga, 999, .file), (19, 0, .paddling, 129, .coros)
        ]
        for (sport, sub, expected, manufacturer, brand) in cases {
            var w = Writer(manufacturer: manufacturer)
            w.session(sport, sub: sub, extra: [(18, 1, 45), (10, 4, 90)])
            let item = try #require(decode(w.file()).first)
            #expect(item.workout.activity == expected && item.source.kind == brand)
            if expected == .rowing { #expect(item.workout[.strokeRate] == 45) }
            if expected == .paddling { #expect(item.workout[.strokeRate] == nil && item.workout[.strokes] == 90) }
        }
    }

    @Test func `record and input budgets also apply to small messages and unrecognised data`() {
        var w = Writer()
        w.define(99, [])
        w.body += [UInt8](repeating: 0, count: 1_000_000)
        #expect(throws: WorkoutFileError.tooLarge) { try decode(w.file()) }
        #expect(throws: WorkoutFileError.tooLarge) { try decode(Data(count: 64 * 1024 * 1024 + 1)) }
    }
}
