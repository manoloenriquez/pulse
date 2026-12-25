import Foundation
import PulseCore
import PulseMetrics
import Testing
@testable import Pulse

@Suite("Report sharing")
struct TrendsReportTests {
    private let monday = LocalDay(year: 2026, month: 12, day: 7)!

    private func data() -> ReportData {
        let summaries = (0..<7).map {
            DailySummary(day: monday + $0, values: [.recovery: 60, .sleepDuration: 420, .steps: 8_000,
                                                    .restingHeartRate: 52, .hrvRMSSD: 48])
        }
        var data = ReportData(period: .week, report: ReportBuilder.weekly(containing: monday, summaries: summaries),
                              today: monday + 6)
        for summary in summaries {
            for (metric, value) in summary.values { data.values[metric, default: [:]][summary.day] = value }
        }
        data.workoutCount = 3
        data.workoutMinutes = 150
        return data
    }

    @Test func theDefaultLeavesHeartReadingsAndScoresOut() {
        #expect(ShareItem.defaultSelection == [.sleepDuration, .workouts, .steps])
        #expect(ShareItem.defaultSelection.isDisjoint(with: [.recovery, .hrv, .restingHeartRate, .strain]))
    }

    @Test func onlyItemsWithDataAreOffered() {
        let available = ShareContent.available(data())
        #expect(available.contains(.recovery))
        #expect(available.contains(.workouts))
        #expect(!available.contains(.strength))
        #expect(!available.contains(.strain))
    }

    @Test func theImageHoldsOnlyWhatWasChosen() {
        let content = ShareContent(data: data(), selection: [.steps, .strength], formatter: MetricFormatter(), isDemo: false)
        #expect(content.lines.map(\.item) == [.steps])
        #expect(!content.isDemo)
        #expect(content.basis == "Based on 7 of 7 days")
    }

    @Test func demoDataIsMarked() {
        let content = ShareContent(data: data(), selection: [.steps], formatter: MetricFormatter(), isDemo: true)
        #expect(content.isDemo)
        let csv = ReportCSV.make(days: [monday], values: data().values, selection: [.steps], hrv: .hrvRMSSD, isDemo: true)
        #expect(csv.hasPrefix("# Demo data\r\n"))
    }

    @Test func csvHoldsOnlyChosenColumnsAndLeavesGapsEmpty() {
        let csv = ReportCSV.make(days: [monday, monday + 30], values: data().values,
                                 selection: [.sleepDuration, .steps], hrv: .hrvRMSSD, isDemo: false)
        #expect(csv == "date,sleep_minutes,steps\r\n2026-12-07,420,8000\r\n2027-01-06,,\r\n")
    }
}
