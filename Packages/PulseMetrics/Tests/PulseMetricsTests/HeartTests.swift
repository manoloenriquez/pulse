import Foundation
import PulseCore
import Testing
@testable import PulseMetrics

let date = Date(timeIntervalSince1970: 1_728_000_000)
let day = LocalDay(date, in: .gmt)
let source = SourceID("chest")
let profile = UserProfile(manualMaximumHeartRate: 200, manualRestingHeartRate: 60)

func input(_ d: LocalDay = day, hours: Double = 24) -> DayInputs {
    let span = DateInterval(start: d.start(in: .gmt), duration: 86400)
    return DayInputs(day: d, interval: span, asOf: span.start.addingTimeInterval(hours * 3600),
                     timeZone: .gmt, profile: profile)
}

func bucket(_ i: Int, _ bpm: Double = 80, start: Date = date) -> HeartRateBucket {
    .init(start: start.addingTimeInterval(Double(i) * 60), duration: 60, average: bpm,
          minimum: bpm, maximum: bpm, count: 1, sourceID: source)
}

func night(_ minutes: Double = 480, wake: Date = date.addingTimeInterval(7 * 3600),
           nap: Bool = false, zone: String = "GMT") -> SleepSession {
    .init(start: wake.addingTimeInterval(-minutes * 60), end: wake, isNap: nap, origin: .manual,
          sourceID: .manual, timeZoneIdentifier: zone)
}

private func run(_ beats: [Float], start: Date = date) -> RRRun {
    .init(start: start, milliseconds: beats, sourceID: source, origin: .liveBluetooth)
}

@Test func knownDifferencesAndSampleDeviation() throws {
    // Differences +50 and -100. Mean NN 1000, sample variance (0+2500+2500)/2.
    let r = try #require(HRVAnalyzer.reading(runs: [run([1000, 1050, 950])], options: .init(minimumPairs: 2)))
    #expect(abs(r.rmssd - sqrt(6250.0)) < 1e-10)
    #expect(r.sdnn == 50)
    #expect(r.validPairs == 2)
}

@Test func recordingBoundariesAndRejectedBeats() throws {
    let first = run([1000, 1000])
    var second = run([1100, 1100], start: first.end)
    let options = HRVAnalyzer.Options(minimumPairs: 1)
    func read() throws -> HRVReading { try #require(HRVAnalyzer.reading(runs: [first, second], options: options)) }
    #expect(try read().rmssd == 0)
    second.recordingID = first.recordingID
    second.sequence = 2
    #expect(try read().validPairs == 2)
    second.sequence = 1
    // Two within-chunk zero differences and one cross-chunk difference of 100.
    #expect(abs(try read().rmssd - 100 / sqrt(3.0)) < 1e-9)
    second.start = first.end.addingTimeInterval(1)
    #expect(try read().validPairs == 2)
    for bad: Float in [400, 2200, 100, .nan, .infinity] {
        let r = try #require(HRVAnalyzer.reading(runs: [run([1000, 1000, bad, 1100, 1100])], options: options))
        #expect(r.validPairs == 2 && r.rmssd == 0)
        #expect(r.artifactFraction == 0.2)
    }
    #expect(HRVAnalyzer.reading(runs: [run([1000, 1000, 400, 1000])], options: options) == nil)
}

@Test func overnightAndMorningWindows() throws {
    // Every 1 s pair averages 1000 ms. Adjacent differences all have magnitude 40.
    let beats = (0..<900).map { Float($0.isMultiple(of: 2) ? 980 : 1020) }
    let r = run(beats)
    let session = night(15, wake: r.end)
    let overnight = try #require(HRVAnalyzer.overnight(runs: [r], sleep: session))
    #expect(overnight.rmssd == 40)
    #expect(overnight.validPairs == 897)
    #expect(HRVAnalyzer.overnight(runs: [run(Array(beats.prefix(600)))], sleep: session) == nil)
    #expect(HRVAnalyzer.morning(runs: [run(Array(beats.prefix(60)))])?.validPairs == 59)
    #expect(HRVAnalyzer.morning(runs: [run(Array(beats.prefix(58)))]) == nil)
    #expect(HRVAnalyzer.morning(runs: [r]) == nil)
}

@Test func rollingSleepHeartRate() {
    // Twenty low minutes, ten missing, then only higher rates. Gaps must not consume a sample.
    let readings = (0..<190).filter { !(20..<30).contains($0) }.map { bucket($0, $0 < 20 ? 48 : 70) }
    let sleep = night(190, wake: date.addingTimeInterval(190 * 60))
    #expect(RestingHeartRate.estimate(buckets: readings, sleep: sleep) == 48)
    #expect(RestingHeartRate.estimate(buckets: Array(readings.dropLast()), sleep: sleep) == nil)
}

@Test func zoneBoundariesAndAge() throws {
    let zones = try #require(HeartRateZoneModel.zones(profile: profile, restingHeartRate: nil, on: date))
    #expect(zones.lowerBounds == [130, 144, 158, 172, 186])
    #expect(zones.zone(for: 129.99) == nil)
    for (i, bound) in zones.lowerBounds.enumerated() {
        #expect(zones.zone(for: bound) == i + 1)
    }
    let birth = date.addingTimeInterval(-40 * 365.2425 * 86400)
    let age = HeartRateZoneModel.zones(profile: UserProfile(birthDate: birth), restingHeartRate: 50, on: date)
    #expect(age?.maximum == 180 && age?.isMaximumEstimated == true)
    #expect(HeartRateZoneModel.zones(profile: UserProfile(), restingHeartRate: 60, on: date) == nil)
    #expect(HeartRateZoneModel.zones(profile: UserProfile(birthDate: birth), restingHeartRate: nil, on: date) == nil)
}

@Test func banisterAndThreshold() {
    // Independent Python math.exp evaluation at x=0.5: 0.32 exp(.96), .43 exp(.835), arithmetic mean.
    for (sex, expected): (PhysiologicalSex, Double) in [(.male, 0.8357428714953977), (.female, 0.9910700407634154),
                                                        (.unspecified, 0.9134064561294066)] {
        #expect(abs(StrainModel.trimp(reserveFraction: 0.5, minutes: 1, sex: sex) - expected) < 1e-12)
    }
    #expect(StrainModel.trimp(reserveFraction: 0.299999, minutes: 60, sex: .male) == 0)
    #expect(abs(StrainModel.trimp(reserveFraction: 0.3, minutes: 1, sex: .male) - 0.34155044089007586) < 1e-12)
    #expect(abs(StrainModel.score(trimp: 150) - 63.212055882855765) < 1e-10)
}

@Test func liveMatchesCompletedAndPausesAreUnited() throws {
    let zones = try #require(HeartRateZoneModel.zones(profile: profile, restingHeartRate: nil, on: date))
    let pauses = [DateInterval(start: date, duration: 15), DateInterval(start: date, duration: 30)]
    let buckets = [bucket(0, 130), bucket(20, 130)]
    var live = StrainModel.Accumulator(zones: zones, sex: .male)
    #expect(live.score == nil)
    for b in buckets { live.add(b, pauses: pauses) }
    let complete = try #require(StrainModel.workoutStrain(buckets: buckets, pauses: pauses, zones: zones, sex: .male))
    #expect(live.score == complete)
    #expect(complete.zoneSeconds == [90, 0, 0, 0, 0])
    #expect(abs(complete.trimp - 1.5 * 0.8357428714953977) < 1e-12)
}

@Test func elapsedDayAndWorkoutCoverage() throws {
    var d = input(hours: 1)
    d.heartRate = (0..<15).map { bucket($0, 130) }
    let engine = DailyMetricsEngine()
    let scored = engine.summarize(d, history: [])
    #expect(scored.strain.provenance?.coverage == 0.25)
    d.heartRate.removeLast()
    #expect(engine.summarize(d, history: []).strain.value == nil)
    d.workouts = [.init(activity: .walk, start: date, end: date.addingTimeInterval(300),
                        timeZoneIdentifier: "GMT", origin: .tracked, sourceID: source)]
    #expect(engine.summarize(d, history: []).strain.value != nil)
    d.workouts[0].start = date.addingTimeInterval(900)
    d.workouts[0].end = date.addingTimeInterval(1200)
    #expect(engine.summarize(d, history: []).strain.value == nil)
}

@Test func statisticsReferenceValues() throws {
    #expect(Statistics.median([5, 1, 9, 3]) == 4)
    #expect(Statistics.mad([5, 1, 9, 3]) == 2)
    // Student t table (two-sided 95%, df 1, 8). For equal-sized samples below, s²=2.5, SE=1, df=8.
    let t = try #require(Statistics.studentTQuantile(0.975, degreesOfFreedom: 1))
    #expect(abs(t - 12.706204736) < 1e-8)
    let a: [Double] = [3, 4, 5, 6, 7], b: [Double] = [1, 2, 3, 4, 5]
    let w = try #require(Statistics.welch(a, b))
    #expect(w.effect == 2 && w.degreesOfFreedom == 8)
    #expect(abs(w.interval.lowerBound + 0.3060041352) < 1e-8)
    #expect(abs(w.pValue - 0.08051623796) < 1e-8)
    let g = try #require(Statistics.hedgesG(a, b))
    #expect(abs(g - 2 / sqrt(2.5) * (1 - 3.0 / 31)) < 1e-10)
    let average = try #require(Statistics.ewma([0, 100], timeConstant: 1))
    #expect(abs(average - 63.212055882855765) < 1e-10)
    // Ordered p × 4/rank = .04, .06, .05333, .8. Reverse minimum brings rank 2 down.
    let q = Statistics.benjaminiHochberg([0.04, 0.01, 0.8, 0.03])
    #expect(q[0] == q[3] && q[1] == 0.04 && q[2] == 0.8)
    #expect(abs(q[0] - 0.16 / 3) < 1e-12)
}
