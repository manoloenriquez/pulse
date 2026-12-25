import Foundation
import PulseCore
import PulseStore
import Testing

private func workout(_ activity: ActivityType, _ start: Double, _ end: Double, _ origin: WorkoutOrigin = .imported,
                     _ source: SourceID, id: UUID = UUID()) -> Workout {
    .init(id: id, activity: activity, start: epoch + start, end: epoch + end, timeZoneIdentifier: "UTC", origin: origin,
          sourceID: source, externalID: origin == .imported ? "\(source).\(id)" : nil)
}

private let file = DataSource.file(.garmin)
private func item(_ workout: Workout, known: Bool = true, route: Bool = true) -> WorkoutImport {
    var workout = workout
    workout.distanceMeters = 5000
    workout[.averageCadence] = 171
    return .init(workout: workout, isActivityKnown: known,
                 route: route ? [0, 5].map { RoutePoint(timestamp: workout.start + $0, latitude: 14, longitude: 121 + $0 / 1000, horizontalAccuracy: 5) } : [],
                 heartRate: [60, 61].map { HeartRateSample(timestamp: workout.start + $0, bpm: 140, sourceID: file.id, origin: .fileImport) }, source: file)
}

@Test func aFileCompletesTheWorkoutThatIsThere() async throws {
    let db = try PulseDatabase.inMemory()
    let health = SourceID.healthKit(bundle: "com.garmin.connect.mobile", product: nil)
    var stored = workout(.indoorRun, 0, 3000, .imported, health)
    stored.averageHeartRate = 139
    try await db.commitImport(.init(key: "w", anchor: Data([1]), workouts: [stored]))

    // The same family, and another family that merely overlaps.
    let other = workout(.yoga, 0, 3000, .manual, .manual)
    try await db.save(workout: other)
    let run = item(workout(.outdoorRun, 30, 3010, .imported, file.id))
    #expect(try await db.importFile(run) == .completed(stored.id))
    var result = try #require(try await db.workout(id: stored.id))
    #expect(result.activity == .indoorRun && result.distanceMeters == 5000 && result[.averageCadence] == 171)
    #expect(result.averageHeartRate == 139 && result.fileSourceID == file.id)
    #expect(try await db.route(for: stored.id).count == 2)
    #expect(try await db.heartRateMinutes(in: window).first?.count == 2)

    #expect(try await db.importFile(run) == .unchanged(stored.id))
    #expect(try await db.heartRateMinutes(in: window).first?.count == 2)
    #expect(try await db.workouts(in: window).count == 2)

    // Apple Health read again knows less than the file did.
    stored.averageHeartRate = 141
    try await db.commitImport(.init(key: "w", anchor: Data([2]), workouts: [stored]))
    result = try #require(try await db.workout(id: stored.id))
    #expect(result.distanceMeters == 5000 && result.averageHeartRate == 141 && result.fileSourceID == file.id)
}

@Test func aFileOfItsOwnHidesTheLaterCopy() async throws {
    let db = try PulseDatabase.inMemory()
    let skiing = item(workout(.downhillSkiing, 0, 3000, .imported, file.id))
    guard case .added(let id) = try await db.importFile(skiing) else { Issue.record("not added"); return }
    // Longer, so it would win against any other import.
    let copy = workout(.snowboarding, 0, 3600, .imported, SourceID("health"))
    let next = workout(.downhillSkiing, 3100, 3900, .imported, SourceID("other"))
    try await db.commitImport(.init(key: "w", anchor: Data([1]), workouts: [copy, next]))
    #expect(try await db.workouts(in: window).map(\.id) == [id, next.id])
    // Without the file, Apple Health's copy counts again, and hides the one it covers most of.
    try await db.setSetting(.sourcePriority, SourcePriority(disabled: [file.id]))
    #expect(try await db.countedWorkouts(in: window).map(\.id).contains(copy.id))
    try await db.setSetting(.sourcePriority, SourcePriority())
    try await db.deleteWorkout(id: id)
    #expect(try await db.workouts(in: window).map(\.id).contains(copy.id))
}

@Test func aFileWithoutASportMatchesAnyKind() async throws {
    let db = try PulseDatabase.inMemory()
    let tracked = workout(.padel, 0, 3000, .tracked, .manual)
    try await db.save(workout: tracked)
    #expect(try await db.importFile(item(workout(.custom, 0, 3000, .imported, file.id), known: false)) == .completed(tracked.id))
    guard case .added = try await db.importFile(item(workout(.rowing, 0, 3000, .imported, file.id))) else { Issue.record("not added"); return }
}

@Test func aSecondReadingChangesOnlyWhatIsStored() async throws {
    let db = try PulseDatabase.inMemory()
    var kept = workout(.custom, 0, 3000, .imported, SourceID("health"))
    kept.title = "Other workout"
    let deleted = workout(.downhillSkiing, 5000, 8000, .imported, SourceID("health"))
    try await db.save(workout: kept)
    kept.activity = .downhillSkiing
    kept.title = nil
    var batch = ImportBatch(key: "second", anchor: Data([1]), workouts: [kept, deleted])
    batch.updatesWorkoutsOnly = true
    try await db.commitImport(batch)
    #expect(try await db.workouts(in: window).map(\.activity) == [.downhillSkiing])
}

@Test func sourcesGainTheirBrand() async throws {
    let db = try PulseDatabase.inMemory()
    let old = DataSource(id: .healthKit(bundle: "com.ouraring.oura", product: nil), kind: .healthKit, name: "Oura", bundleIdentifier: "com.ouraring.oura")
    try await db.upsert(source: old)
    try await db.recogniseSources()
    #expect(try await db.sources().map(\.kind) == [.oura])
}

@Test func anImpossibleDurationIsNotStored() async throws {
    let db = try PulseDatabase.inMemory()
    await #expect(throws: StoreError.invalidData) { try await db.importFile(item(workout(.outdoorRun, 0, 49 * 3600, .imported, file.id))) }
    #expect(try await db.workouts(in: window).isEmpty)
}
