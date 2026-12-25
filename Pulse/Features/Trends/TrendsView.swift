import OSLog
import PulseCore
import SwiftUI

struct TrendsView: View {
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router
    @State private var choice = TrendRange.fourWeeks
    @State private var data: TrendsData?
    @State private var failed = false
    @State private var retry = 0

    private nonisolated struct Query: Hashable {
        let choice: TrendRange
        let revision: Int
        let retry: Int
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                reports
                Picker("Range", selection: $choice) {
                    ForEach(TrendRange.allCases) { Text($0.shortTitle).accessibilityLabel($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("trends.range")
                content
            }
            .padding(Space.l)
        }
        .screenBackground()
        .navigationTitle("Trends")
        .toolbar { AppToolbar() }
        .task(id: Query(choice: choice, revision: history.revision, retry: retry)) { await load() }
    }

    private var reports: some View {
        VStack(spacing: 0) {
            TrendLinkRow(title: "This week", detail: "Weekly report, \(week.shortTitle)", route: .report(.week))
                .accessibilityIdentifier("trends.weekReport")
            Divider().overlay(Palette.hairline)
            TrendLinkRow(title: "This month",
                         detail: "Monthly report, \(history.today.chartDate.formatted(.dateTime.month(.wide)))",
                         route: .report(.month))
                .accessibilityIdentifier("trends.monthReport")
        }
        .padding(.horizontal, Space.l)
        .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
    }

    private var week: DayRange { DayRange(history.today.startOfWeek, history.today.startOfWeek + 6) }

    @ViewBuilder private var content: some View {
        if let data {
            if data.hasAnything {
                TrendSections(data: data)
            } else {
                EmptyState(symbol: "chart.xyaxis.line", title: "No trends yet",
                           message: "Recovery, sleep and training appear here after a few days of data.",
                           actionTitle: "Set up a sensor") { router.sheet = .device }
            }
        } else if failed {
            ErrorState(title: "Trends not loaded", message: "Your data is safe on this iPhone.") { retry += 1 }
        } else {
            LoadingState()
        }
    }

    private func load() async {
        do {
            let loaded = try await TrendsData.load(database: history.database, choice: choice, today: history.today,
                                                   timeline: history.timeline)
            guard !Task.isCancelled else { return }
            data = loaded
            failed = false
        } catch {
            Logger(subsystem: "Pulse", category: "trends").error("Load failed: \(error.localizedDescription, privacy: .public)")
            data = nil
            failed = true
        }
    }
}

private struct TrendSections: View {
    let data: TrendsData

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Space.section) {
            MetricTrendSection(metric: .recovery, data: data)
            MetricTrendSection(metric: data.hrv, data: data)
            MetricTrendSection(metric: .restingHeartRate, data: data)
            MetricTrendSection(metric: .sleepDuration, data: data, title: "Sleep")
            TrainingLoadSection(data: data)
            WorkoutFrequencySection(data: data)
            StrengthSection(data: data)
            VStack(spacing: 0) {
                TrendLinkRow(title: "Personal records", detail: "Your best lifts and sessions", route: .records)
                Divider().overlay(Palette.hairline)
                TrendLinkRow(title: "Habits and your body", detail: "What your journal is associated with", route: .insights)
                    .accessibilityIdentifier("trends.insights")
            }
            .padding(.horizontal, Space.l)
            .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
            TrendCalendarSection(data: data)
            PeriodComparisonSection(data: data)
            CoverageSection(data: data)
        }
    }
}

#if DEBUG
import PulseStore

#Preview("Trends") {
    if let database = try? PulseDatabase.inMemory() {
        NavigationStack { TrendsView() }
            .environment(HistoryStore(database: database, now: { Date() }))
            .environment(Router())
    }
}
#endif
