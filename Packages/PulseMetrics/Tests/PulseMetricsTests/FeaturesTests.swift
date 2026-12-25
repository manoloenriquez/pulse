import Foundation
import PulseCore
import Testing
@testable import PulseMetrics

private func question(_ id: String, _ type: JournalAnswerType = .yesNo, _ moment: JournalMoment = .morning) -> JournalQuestion {
    .init(id: id, prompt: id, shortName: id, answerType: type, moment: moment, symbolName: "leaf", sortOrder: 0)
}

private func answer(_ i: Int, _ id: String, _ value: JournalValue) -> JournalAnswer {
    .init(day: day + i, questionID: id, value: value, updatedAt: date)
}

@Test func associationsRequireBothGroupsAndTotal() throws {
    let rows = (0..<15).map { DailySummary(day: day + $0, values: [.sleep: 40 + Double($0)], computedAt: date) }
    func association(_ n: Int, yes: Int) throws -> HabitAssociation {
        let answers = (0..<n).map { answer($0, "walk", .yesNo($0 < yes)) }
        return try #require(InsightEngine.associations(questions: [question("walk")], answers: answers,
                                                       summaries: rows, outcomes: [.sleep]).first)
    }
    let total = try association(13, yes: 6)
    #expect(total.status == .notEnoughYet && total.progress.totalNeeded == 1)
    let group = try association(15, yes: 4)
    #expect(group.status == .notEnoughYet && group.progress.yesNeeded == 1)
    let ready = try association(14, yes: 5)
    #expect(ready.progress.ready && ready.missingDays == 1)
    #expect(ready.yesCount == 5 && ready.noCount == 9)
}

@Test func lagNumericMedianAndConfounders() throws {
    var answers = [JournalAnswer](), rows = [DailySummary]()
    for i in 0..<14 {
        let yes = i.isMultiple(of: 2)
        answers += [answer(i, "tea", .yesNo(yes)), answer(i, "coffee", .number(yes ? 1 : 3))]
        rows.append(.init(day: day + i + 1, values: [.recovery: (yes ? 75 : 45) + Double(i / 2)], computedAt: date))
    }
    let result = InsightEngine.associations(questions: [question("tea", .yesNo, .evening), question("coffee", .number, .evening)],
                                            answers: answers, summaries: rows, outcomes: [.recovery])
    let tea = try #require(result.first)
    #expect(tea.status == .finding && tea.direction == .higher)
    #expect(tea.yesMean == 78 && tea.noMean == 48 && tea.effect == 30)
    #expect(tea.interval?.contains(30) == true && tea.hedgesG != nil)
    #expect(tea.confounders.map(\.id) == ["coffee"])
    #expect(result.last?.median == 2 && result.last?.direction == .lower)
}

@Test func constantGroupsAndMultipleTests() throws {
    let answers = (0..<14).map { answer($0, "walk", .yesNo($0 < 7)) }
    // 0...6 in each group shifted by 2.2. SE = sqrt(4/3), t = 1.905, df = 12, p ~ .081.
    // Adding an identical-distribution pair with p = 1 doubles the minimum adjusted p.
    var rows = [DailySummary]()
    for i in 0..<14 {
        let base = Double(i % 7)
        rows.append(.init(day: day + i, values: [.sleep: 50 + base + (i < 7 ? 2.2 : 0),
                                                  .strain: base, .energy: i < 7 ? 50 : 60], computedAt: date))
    }
    func run(_ metrics: [MetricID]) -> [HabitAssociation] {
        InsightEngine.associations(questions: [question("walk")], answers: answers, summaries: rows, outcomes: metrics)
    }
    #expect(run([.sleep]).first?.status == .finding)
    let pair = try #require(run([.sleep, .strain]).first)
    #expect(pair.status == .inconclusive && pair.adjustedPValue ?? 0 > 0.1)
    let constant = try #require(run([.energy]).first)
    #expect(constant.status == .inconclusive && constant.interval == nil && constant.hedgesG == nil)
    #expect(constant.pValue == nil && constant.adjustedPValue == nil)
}

private func exerciseSet(_ workout: UUID, _ offset: Int, _ kg: Double, _ reps: Int) -> ExerciseSet {
    .init(workoutID: workout, exerciseID: "row", exerciseOrder: 0, setOrder: offset, reps: reps,
          weightKilograms: kg, completedAt: date.addingTimeInterval(Double(offset) * 60))
}

@Test func e1rmAndMuscleVolumes() throws {
    // At ten reps both Epley and Brzycki give 4/3 of the load.
    #expect(StrengthMath.e1RM(weightKilograms: 90, reps: 10) == 120)
    #expect(StrengthMath.e1RM(weightKilograms: 90, reps: 1) == 90)
    #expect(StrengthMath.e1RM(weightKilograms: 90, reps: 11) == nil)
    let set = exerciseSet(UUID(), 1, 25, 10)
    var warmup = set, planned = set
    warmup.kind = .warmup
    planned.completedAt = nil
    let sets = [warmup, set, planned]
    #expect(StrengthMath.volume(sets: sets) == 250)
    let row = Exercise(id: "row", name: "Row", primaryMuscles: [.back], secondaryMuscles: [.biceps], equipment: .cable)
    let weekly = StrengthMath.weeklyVolume(sets: sets, exercises: [row], weekOf: day, timeline: TimeZoneTimeline(timeZone: .gmt))
    #expect(weekly[.back]?.sets == 1 && weekly[.biceps]?.sets == 0.5)
    #expect(weekly[.back]?.volume == 250 && weekly[.biceps]?.volume == 125)
}

@Test func chronologicalRecordsAndOverload() throws {
    let first = UUID(), second = UUID()
    let a = exerciseSet(first, 1, 30, 8), b = exerciseSet(first, 2, 30, 10)
    var c = exerciseSet(second, 3, 50, 12)
    let records = StrengthMath.personalRecords(sets: [c, b, a])
    #expect(records.map(\.date) == records.map(\.date).sorted())
    #expect(records.filter { $0.kind == .sessionVolume }.map(\.value) == [540, 600])
    #expect(records.filter { $0.kind == .heaviestLoad }.map(\.value) == [30, 50])
    #expect(records.filter { $0.kind == .bestE1RM }.count == 2)
    #expect(records.filter { $0.kind == .mostReps(weightKilograms: 30) }.last?.previous == 8)
    let before = StrengthMath.previousPerformance(exerciseID: "row", sets: [c, b, a], before: date.addingTimeInterval(180))
    #expect(before == [a, b])
    #expect(StrengthMath.overloadSuggestion(previous: before)?.reps == 9)
    let progress = try #require(StrengthMath.overloadSuggestion(previous: [c]))
    #expect(progress.weightKilograms == 52.5 && progress.reps == 8 && !progress.reason.isEmpty)
    c.rpe = 9
    #expect(StrengthMath.overloadSuggestion(previous: [c])?.action == .repeatLoad)
    c.rpe = nil
    c.repsInReserve = 0
    #expect(StrengthMath.overloadSuggestion(previous: [c])?.action == .repeatLoad)
}

@Test func coachingEvidencePrioritiesAndLanguage() throws {
    let rows = baselineRows()
    var sample = sampled(day, rmssd: 10, rhr: 70)
    sample.sleepSessions = [night(300)]
    sample.asOf = date.addingTimeInterval(43200)
    let today = engine.summarize(sample, history: rows)
    let items = CoachingEngine.recommendations(today: today, history: rows, profile: profile, asOf: sample.asOf)
    #expect(items.first?.kind == .unusualChange)
    #expect(items.first?.evidence.count == 2 && items.first?.evidence.first?.baseline != nil)
    #expect(items.contains { $0.kind == .lighterDay })
    #expect(items.contains { $0.kind == .recoveryExplanation })
    #expect(!items.contains { $0.kind == .trainAsPlanned })
    #expect(items.count <= 5 && Set(items.map(\.id)).count == items.count)
    #expect(items.map(\.priority) == items.map(\.priority).sorted(by: >))
    let empty = engine.summarize(input(), history: [])
    let unavailable = CoachingEngine.recommendations(today: empty, history: [], profile: profile, asOf: date)
    #expect(unavailable.contains { $0.kind == .scoreUnavailable })
    for item in items + unavailable {
        #expect(!item.evidence.isEmpty && !item.rule.isEmpty)
        let text = ([item.body, item.title, item.rule] + item.evidence.map(\.text)).joined().lowercased()
        for word in ["!", "—", "illness", "disease", "infection", "injur", "diagnos", "treat", "cure", "sick", "flu "] {
            #expect(!text.contains(word))
        }
    }
}

@Test func reportsRespectCalendarAndCounts() throws {
    let february = try #require(LocalDay("2024-02-01"))
    let rows = (-16..<14).map {
        DailySummary(day: february + $0, values: [.sleep: $0 < 0 ? 70 : 80], computedAt: date)
    }
    let feb = ReportBuilder.monthly(containing: february, summaries: rows)
    #expect(feb.range.count == 29 && feb.previousRange.count == 31 && feb.coverage.count == 29)
    #expect(feb.comparisons.first?.change == nil && feb.comparisons.first?.daysCounted == 14)
    #expect(feb.comparisons.first?.previousDaysCounted == 16)
    let week = ReportBuilder.weekly(containing: february + 4, summaries: rows)
    #expect(week.range.first.isoWeekday == 1 && week.comparisons.first?.change != nil)
}

@Test func seededDaysAreBoundedAndSerializable() throws {
    // Fixed linear congruential sequence for reproducibility across devices and test runs.
    var seed: UInt64 = 1729
    func next() -> Double {
        seed = seed &* 6364136223846793005 &+ 1
        return Double(seed >> 11) / 9007199254740992
    }
    var history = baselineRows()
    for i in 0..<50 {
        var d = sampled(day + i, rmssd: 0.01 + next() * 150, rhr: 35 + next() * 100)
        let start = d.interval.start
        d.sleepSessions = [night(30 + next() * 680, wake: start.addingTimeInterval(7 * 3600))]
        d.heartRate = (0..<720).map { bucket($0, 20 + next() * 260, start: start) }
        d.quantities[.wristTemperature] = .init(value: i == 0 ? .nan : .infinity, sourceID: source, sampleCount: 1)
        let row = engine.summarize(d, history: history)
        #expect(row == engine.summarize(d, history: history))
        for metric: MetricID in [.strain, .sleep, .recovery, .energy, .stress, .sleepConsistency] {
            if let score = row.values[metric] { #expect(score.isFinite && (0...100).contains(score)) }
        }
        #expect(row.values[.wristTemperature] == nil)
        #expect(row.energy.value?.curve.allSatisfy { (0...100).contains($0.level) } == true)
        _ = try JSONEncoder().encode(row)
        history.append(row)
    }
}

@Test func setsStayInTheWeekTheyWereDoneIn() throws {
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo")), monday = try #require(LocalDay("2026-06-08"))
    let done = monday.start(in: tokyo).addingTimeInterval(8 * 3600)
    let timeline = TimeZoneTimeline(changes: [
        .init(from: .distantPast, timeZoneIdentifier: "Asia/Tokyo"),
        .init(from: done.addingTimeInterval(86_400), timeZoneIdentifier: "America/Los_Angeles"),
    ])
    let exercise = Exercise(id: "bench", name: "Bench", primaryMuscles: [.chest], equipment: .barbell)
    let set = ExerciseSet(workoutID: UUID(), exerciseID: "bench", exerciseOrder: 0, setOrder: 0, reps: 5, weightKilograms: 80, completedAt: done)
    #expect(StrengthMath.weeklyVolume(sets: [set], exercises: [exercise], weekOf: monday, timeline: timeline)[.chest]?.sets == 1)
    #expect(StrengthMath.weeklyVolume(sets: [set], exercises: [exercise], weekOf: monday - 7, timeline: timeline).isEmpty)
}

@Test func theNightWithMeasuredSleepIsTheMainOne() {
    let start = Date(timeIntervalSince1970: 1_780_000_000)
    let bed = SleepSession(start: start, end: start.addingTimeInterval(5 * 3600), origin: .imported, sourceID: SourceID("a"), timeZoneIdentifier: "GMT")
    let end = start.addingTimeInterval(10 * 3600)
    let slept = SleepSession(start: end.addingTimeInterval(-4 * 3600), end: end, origin: .imported, sourceID: SourceID("b"), timeZoneIdentifier: "GMT",
                             stages: [.init(stage: .core, start: end.addingTimeInterval(-4 * 3600), end: end)])
    #expect([bed, slept].mainNight?.id == slept.id)
    #expect([bed].mainNight?.id == bed.id)
}
