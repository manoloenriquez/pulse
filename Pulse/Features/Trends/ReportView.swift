import OSLog
import PulseCore
import PulseMetrics
import SwiftUI

struct ReportView: View {
    let period: ReportPeriod
    @Environment(HistoryStore.self) private var history
    @State private var offset = 0
    @State private var data: ReportData?
    @State private var failed = false
    @State private var retry = 0
    @State private var shares = false

    private nonisolated struct Query: Hashable {
        let offset: Int
        let revision: Int
        let retry: Int
    }

    private var anchor: LocalDay { ReportData.anchor(period, offset: offset, today: history.today) }
    private var range: DayRange { ReportData.range(period, containing: anchor) }
    private var shown: ReportData? { data.flatMap { $0.range == range ? $0 : nil } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                navigator
                if let shown {
                    ReportContent(data: shown)
                } else if failed {
                    ErrorState(title: "Report not loaded", message: "Your data is safe on this iPhone.") { retry += 1 }
                } else {
                    LoadingState()
                }
            }
            .padding(Space.l)
        }
        .screenBackground()
        .navigationTitle(period == .week ? "Weekly report" : "Monthly report")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Share", systemImage: "square.and.arrow.up") { shares = true }
                    .disabled(shown?.isEmpty ?? true)
                    .accessibilityIdentifier("report.share")
            }
        }
        .sheet(isPresented: $shares) {
            if let shown { ReportShareView(data: shown) }
        }
        .task(id: Query(offset: offset, revision: history.revision, retry: retry)) { await load() }
    }

    private var navigator: some View {
        HStack {
            step("chevron.left", "Previous \(ReportText.noun(period))", enabled: range.first > (history.firstDay ?? history.today)) { offset += 1 }
            Spacer()
            VStack(spacing: 2) {
                Text(period == .week ? range.shortTitle : range.first.chartDate.formatted(.dateTime.month(.wide).year()))
                    .font(.headline).foregroundStyle(Palette.textPrimary)
                if offset == 0 { Text("This \(ReportText.noun(period))").font(.footnote).foregroundStyle(Palette.textSecondary) }
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            Spacer()
            step("chevron.right", "Next \(ReportText.noun(period))", enabled: offset > 0) { offset -= 1 }
        }
    }

    private func step(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(.rect)
        }
        .foregroundStyle(enabled ? Palette.textPrimary : Palette.textSecondary.opacity(0.4))
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func load() async {
        do {
            let loaded = try await ReportData.load(database: history.database, period: period, containing: anchor,
                                                   today: history.today, timeline: history.timeline)
            guard !Task.isCancelled else { return }
            data = loaded
            failed = false
        } catch {
            Logger(subsystem: "Pulse", category: "report").error("Load failed: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
    }
}
