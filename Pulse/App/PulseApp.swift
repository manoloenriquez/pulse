import SwiftUI

@main
struct PulseApp: App {
    var body: some Scene {
        WindowGroup {
            ScrollView {
                VStack(spacing: 24) {
                    MetricRing(value: 72, color: Palette.recovery, reference: 48...74) { MetricText(value: "72", style: .largeTitle) }.frame(width: 240)
                    HeartRateZoneChart(zoneSeconds: [620, 1310, 1840, 720, 95], zones: PreviewData.zones).card()
                    SleepTimeline(session: PreviewData.sleep).card()
                    DailyTimeline(interval: PreviewData.dayInterval, blocks: PreviewData.blocks, heartRate: PreviewData.dayHeartRate).card()
                    CalendarHeatmap(range: PreviewData.heatRange, values: PreviewData.heat).card()
                    InteractiveTimeSeriesChart(points: PreviewData.trend, color: Palette.recovery, baseline: 42...55, format: { "\(Int($0)) ms" }, caption: "30-day average", summaryValue: "49 ms").card()
                    ForEach(PreviewData.contributions) { ContributionBar(contribution: $0, scale: 14) }
                }.padding()
            }.screenBackground()
        }
    }
}
