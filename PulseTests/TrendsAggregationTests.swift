import Foundation
import PulseCore
import PulseMetrics
import Testing
@testable import Pulse

@Suite("Trend aggregation")
struct TrendsAggregationTests {
    /// A Monday.
    private let monday = LocalDay(year: 2026, month: 12, day: 7)!

    private func values(_ pairs: [(Int, Double)]) -> [LocalDay: Double] {
        Dictionary(uniqueKeysWithValues: pairs.map { (monday + $0.0, $0.1) })
    }

    @Test func weeklyMeansNeedThreeDaysAndSkipEmptyWeeks() {
        let data = values([(0, 10), (1, 20), (2, 30), (7, 100), (8, 100), (14, 1), (15, 2), (16, 3), (17, 6)])
        let points = TrendsMath.weekly(data, in: DayRange(monday, monday + 20))
        #expect(points.map(\.day) == [monday, monday + 14])
        #expect(points.map(\.value) == [20, 3])
        #expect(points.map(\.days) == [3, 4])
        #expect(TrendsMath.segments(points, step: 7) == [0, 1])
    }

    @Test func aWeekThatHasOnlyJustStartedCounts() {
        let points = TrendsMath.weekly(values([(7, 4)]), in: DayRange(monday, monday + 7))
        #expect(points.map(\.value) == [4])
    }

    @Test func weeklyIgnoresDaysOutsideTheRange() {
        let data = values([(0, 1000), (1, 1000), (3, 2), (4, 2), (5, 2)])
        #expect(TrendsMath.weekly(data, in: DayRange(monday + 3, monday + 6)).map(\.value) == [2])
    }

    @Test func countsPerWeekIncludeEmptyWeeks() {
        let points = TrendsMath.countsPerWeek([monday, monday, monday + 15], in: DayRange(monday, monday + 20))
        #expect(points.map(\.value) == [2, 0, 1])
    }

    @Test func comparisonNeedsHalfOfBothPeriods() {
        let current = DayRange(monday + 7, monday + 13)
        let enough = values((0..<4).map { ($0, 10) } + (7..<11).map { ($0, 14) })
        let result = TrendsMath.compare(enough, current: current, previous: current.preceding)
        #expect(result.change == 4)
        #expect(result.count == 4)
        #expect(result.previousCount == 4)

        let thinBefore = values((0..<3).map { ($0, 10) } + (7..<14).map { ($0, 14) })
        #expect(TrendsMath.compare(thinBefore, current: current, previous: current.preceding).change == nil)
        let thinNow = values((0..<7).map { ($0, 10) } + (7..<10).map { ($0, 14) })
        let thin = TrendsMath.compare(thinNow, current: current, previous: current.preceding)
        #expect(thin.change == nil)
        #expect(thin.mean == 14)
    }

    @Test func comparisonWithoutDataStaysEmpty() {
        let current = DayRange(monday, monday + 6)
        let result = TrendsMath.compare([:], current: current, previous: current.preceding)
        #expect(result.mean == nil)
        #expect(result.change == nil)
    }

    @Test func onlyOneHRVMeasureIsChosen() {
        #expect(TrendsMath.primaryHRV([.hrvSDNN: values([(0, 1), (1, 1)]), .hrvRMSSD: values([(0, 1)])]) == .hrvSDNN)
        #expect(TrendsMath.primaryHRV([.hrvSDNN: values([(0, 1)]), .hrvRMSSD: values([(1, 1)])]) == .hrvRMSSD)
        #expect(TrendsMath.primaryHRV([.hrvMorning: values([(0, 1)])]) == .hrvMorning)
    }

    @Test func loadsAppearAfterFourteenDaysAndMatchTheEngine() {
        let impulse = values((0..<20).map { ($0, 100) })
        let loads = TrendsMath.loads(impulse, in: DayRange(monday, monday + 19))
        #expect(loads.first?.day == monday + 13)
        #expect(loads.count == 7)
        #expect(loads.allSatisfy { abs($0.acute - 100) < 0.001 && abs($0.chronic - 100) < 0.001 })
    }

    @Test func clockMeanWrapsAroundMidnight() throws {
        let mean = try #require(ReportData.clockMean([23 * 60 + 50, 10]))
        #expect(mean < 0.5 || mean > 1439.5)
        #expect(ReportData.clockMean([]) == nil)
        #expect(ReportData.clockMean([0, 720]) == nil)
    }

    @Test func reportPeriodsStepBackThroughTheCalendar() {
        let today = LocalDay(year: 2026, month: 3, day: 31)!
        #expect(ReportData.anchor(.month, offset: 1, today: today) == LocalDay(year: 2026, month: 2, day: 1)!)
        #expect(ReportData.range(.month, containing: LocalDay(year: 2028, month: 2, day: 10)!).count == 29)
        #expect(ReportData.anchor(.week, offset: 2, today: today) == today - 14)
    }

    @Test func headlinesReadNaturallyForEveryAnswerType() {
        func question(_ name: String, _ type: JournalAnswerType) -> JournalQuestion {
            JournalQuestion(id: name, prompt: "?", shortName: name, answerType: type, moment: .evening,
                            symbolName: "circle", sortOrder: 0)
        }
        #expect(InsightsLogic.headline(question("Alcohol", .yesNo), outcome: .recovery, isHigher: false)
            == "Days with alcohol were associated with lower recovery the next day.")
        #expect(InsightsLogic.headline(question("Last caffeine", .time), outcome: .sleep, isHigher: false)
            == "Days with a later last caffeine than usual were associated with lower sleep score the next day.")
    }

    @Test func progressNamesWhatIsMissing() {
        let question = JournalQuestion(id: "alcohol", prompt: "?", shortName: "Alcohol", answerType: .yesNo,
                                       moment: .evening, symbolName: "circle", sortOrder: 0)
        let days = (0..<14).map { monday + $0 }
        let answers = days.enumerated().map { index, day in
            JournalAnswer(day: day, questionID: "alcohol", value: .yesNo(index >= 2))
        }
        let summaries = (0..<16).map { DailySummary(day: monday + $0, values: [.recovery: 50]) }
        let all = InsightEngine.associations(questions: [question], answers: answers, summaries: summaries, outcomes: [.recovery])
        let sections = InsightsLogic.sections(all)
        #expect(sections.findings.isEmpty)
        #expect(sections.collecting.map(InsightsLogic.progress) == ["3 more days without alcohol"])
        let none = InsightEngine.associations(questions: [question], answers: [], summaries: summaries, outcomes: [.recovery])
        #expect(InsightsLogic.sections(none).collecting.map(InsightsLogic.progress)
            == ["No answered days with a reading yet. It needs 14, with at least 5 of each kind."])
    }
}
