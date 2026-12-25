import Foundation
import GRDB
import PulseCore
import Testing

@testable import PulseStore

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var file: URL { root.appendingPathComponent("database.sqlite") }
    var backup: URL { root.appendingPathComponent("backup.sqlite") }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func create(_ sql: String) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let queue = try DatabaseQueue(path: file.path)
        try queue.write { try $0.execute(sql: sql) }
        try queue.close()
    }
}

@Test func migrateLegacy() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    try fixture.create(
        "CREATE TABLE settings(key TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL); INSERT INTO settings VALUES('old','7')"
    )
    let db = try PulseDatabase(url: fixture.file)
    #expect(try await db.setting(SettingKey("old", defaultValue: 0)) == 7)
    #expect(try await db.writer.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "wal")
}

@Test func futureRefused() throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    try fixture.create("PRAGMA user_version=7")
    let previous = try Data(contentsOf: fixture.file)
    #expect(throws: StoreError.newerSchema) { try PulseDatabase(url: fixture.file) }
    #expect(try Data(contentsOf: fixture.file) == previous)
}

@Test func migrationFailure() throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    try fixture.create("CREATE TABLE workout(value TEXT); INSERT INTO workout VALUES('existing')")
    let previous = try Data(contentsOf: fixture.file)
    #expect(throws: (any Error).self) { try PulseDatabase(url: fixture.file) }
    #expect(try Data(contentsOf: fixture.file) == previous)
    let queue = try DatabaseQueue(path: fixture.file.path)
    #expect(try queue.read { try String.fetchOne($0, sql: "SELECT value FROM workout") } == "existing")
}

@Test func backupAndRestore() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let db = try PulseDatabase(url: fixture.file)
    try await db.insert(heartRate: [sample()])
    try await db.backup(to: fixture.backup)
    #expect(!FileManager.default.fileExists(atPath: fixture.backup.path + "-wal"))
    try await db.insert(heartRate: [sample(1)])
    try await db.setCheckpoint("health.steps", data: Data([1]))
    try await db.checkBackup(fixture.backup)
    #expect(try await db.heartRateMinutes(in: window).first?.count == 2, "Checking must not change anything")
    try await db.restore(from: fixture.backup)
    #expect(try await db.checkpoint("health.steps") == nil)
    #expect(try await db.heartRateMinutes(in: window).first?.count == 1)
    try await db.insert(heartRate: [sample(2)])
    #expect(try await db.heartRateMinutes(in: window).first?.count == 2)
    #expect(try await db.storageUsage() > 0)
}

@Test func demoBackupsAreRefusedAndStagedCopiesRemoved() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    try FileManager.default.createDirectory(at: fixture.root, withIntermediateDirectories: true)
    let id = UUID().uuidString
    let ours = ["\(id).staging", "\(id).staging-wal", "\(id).staging-journal"]
    let others = ["old.staging", "\(id).staging.txt", "notes.staging-wal"]
    for name in ours + others { try Data([1]).write(to: fixture.root.appendingPathComponent(name)) }
    let folder = fixture.root.appendingPathComponent(UUID().uuidString + ".staging")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let db = try PulseDatabase(url: fixture.file)
    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(name).path) }
    #expect(!ours.contains(where: exists))
    #expect(others.allSatisfy(exists), "Only copies made here may be removed")
    #expect(exists(folder.lastPathComponent))
    for name in others + [folder.lastPathComponent] { try FileManager.default.removeItem(at: fixture.root.appendingPathComponent(name)) }
    try await db.insert(heartRate: [sample()])

    let demo = try PulseDatabase.inMemory()
    try await demo.setSetting(SettingKey(PulseDatabase.demoMarker, defaultValue: 0), 1)
    try await demo.backup(to: fixture.backup)
    await #expect(throws: StoreError.demoBackup) { try await db.checkBackup(fixture.backup) }
    await #expect(throws: StoreError.demoBackup) { try await db.restore(from: fixture.backup) }
    #expect(try await db.latestHeartRate() == sample())
    let files = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
    #expect(!files.contains { $0.contains(".staging") })
}

@Test func corruptAndFutureRestore() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let db = try PulseDatabase.inMemory()
    try await db.insert(heartRate: [sample()])
    try fixture.create("PRAGMA user_version=99")
    await #expect(throws: StoreError.newerSchema) { try await db.restore(from: fixture.file) }
    try Data("not SQLite".utf8).write(to: fixture.backup)
    await #expect(throws: (any Error).self) { try await db.checkBackup(fixture.backup) }
    await #expect(throws: (any Error).self) { try await db.restore(from: fixture.backup) }
    #expect(try await db.latestHeartRate() == sample())
}

@Test func resetReseedsAndCompacts() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let db = try PulseDatabase(url: fixture.file)
    var question = try #require(try await db.questions().first)
    question.prompt = "changed"
    try await db.save(question: question)
    try await db.writer.write { try seed($0) }
    #expect(try await db.questions().first == question)
    try await db.setSetting(.profile, UserProfile(name: "test"))
    try await db.saveActiveSession(Data([1]))
    try await db.insert(heartRate: [sample()])
    try await db.deleteEverything()
    #expect(try await db.questions().count == 15)
    #expect(try await db.questions().first != question)
    #expect(try await db.exercises().count == 96)
    #expect(try await db.setting(.profile) == UserProfile())
    #expect(try await db.latestHeartRate() == nil)
    #expect(try await db.activeSession() == nil)
    #expect(try await db.dirtyDays().isEmpty)
    #expect(try await db.writer.read { try Int.fetchOne($0, sql: "PRAGMA freelist_count") } == 0)
    let size = try FileManager.default.attributesOfItem(atPath: fixture.file.path + "-wal")[.size] as? NSNumber
    #expect(size?.intValue == 0)
}

@Test func exports() async throws {
    let fixture = Fixture()
    defer { fixture.clean() }
    let db = try PulseDatabase.inMemory()
    try await db.insert(heartRate: [sample()])
    let text = "=unsafe,\"quote\"\r\nnext"
    try await db.save(
        answer: .init(day: LocalDay(epoch, in: .gmt), questionID: "note", value: .text(text), updatedAt: epoch))
    try await db.exportCSV(to: fixture.root)
    let csv = try String(contentsOf: fixture.root.appendingPathComponent("journal_answer.csv"), encoding: .utf8)
    #expect(csv.contains("\"'=unsafe,\"\"quote\"\"\r\nnext\"\r\n"))
    let hr = try String(contentsOf: fixture.root.appendingPathComponent("heart_rate.csv"), encoding: .utf8)
    #expect(hr.contains("2023-11-15T00:00:00.000Z") && hr.contains("bpm") && hr.contains("manual"))
    let json = fixture.root.appendingPathComponent("data.json")
    try await db.exportJSON(to: json)
    let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: [[String: Any]]])
    #expect(object["journal_answer"]?.first?["answer"] as? String == text)
    #expect(object["heart_rate"]?.first?["bpm"] as? Double == 70)
}

@Test func deviceRemoval() async throws {
    let db = try PulseDatabase.inMemory()
    let device = WearableDevice(
        id: UUID(), name: "sensor", kind: .bluetoothHeartRate, capabilities: [.liveHeartRate], addedAt: epoch)
    try await db.upsert(device: device)
    try await db.insert(heartRate: [sample(0, 70, device.sourceID)])
    #expect(try await db.devices() == [device])
    try await db.deleteDevice(id: device.id, deleteData: false)
    #expect(try await db.heartRateMinutes(in: window).count == 1)
    try await db.deleteDevice(id: device.id, deleteData: true)
    #expect(try await db.heartRateMinutes(in: window).isEmpty)
}
