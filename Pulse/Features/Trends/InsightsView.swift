import OSLog
import PulseCore
import PulseMetrics
import PulseStore
import SwiftUI

nonisolated enum InsightsLoader {
    static let window = 120

    /// Statistics run off the main actor.
    @concurrent static func load(database: PulseDatabase, endingAt day: LocalDay) async throws -> [HabitAssociation] {
        let range = DayRange(endingAt: day, count: window)
        let questions = try await database.questions()
        // Outcomes follow evening answers by a day, so summaries end where the answers do.
        let answers = try await database.answers(in: range)
        let summaries = try await database.summaries(in: range)
        guard !answers.isEmpty else {
            return InsightEngine.associations(questions: questions, answers: [], summaries: [])
        }
        let values = try await database.dailyValues(metrics: [.hrvRMSSD, .hrvSDNN, .hrvMorning], in: range)
        return InsightEngine.associations(questions: questions, answers: answers, summaries: summaries,
                                          outcomes: [.recovery, .sleep, TrendsMath.primaryHRV(values), .restingHeartRate])
    }
}

struct InsightsView: View {
    @Environment(HistoryStore.self) private var history
    @State private var sections: InsightsLogic.Sections?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                intro
                if let sections {
                    InsightsContent(sections: sections)
                } else if failed {
                    ErrorState(title: "Not calculated", message: "Your journal and readings are safe.") { retry += 1 }
                } else {
                    LoadingState(title: "Comparing your days")
                }
            }
            .padding(Space.l)
        }
        .screenBackground()
        .navigationTitle("Habits")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: JournalQuery(day: history.today, revision: history.revision, retry: retry)) { await load() }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Compares days with and without each habit over the last \(InsightsLoader.window) days. It shows what tends to go together, not what causes what.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary)
            DisclosureGroup("How this is calculated") {
                Text("""
                Morning answers are compared with the same day, evening answers with the following day. Each habit splits your days into two groups: yes and no, or above and below your median. The difference between the group averages is tested with Welch's t-test, which allows the groups to vary differently. A result needs at least 5 days in each group and 14 in total.

                Testing many habits at once would turn up chance results, so the Benjamini–Hochberg false discovery correction is applied across all of them. Only differences that pass at 0.10 are listed as findings. Days without an answer or a reading are left out, and other habits that happened on the same days are named.
                """)
                .font(.footnote).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, Space.s)
            }
            .font(.subheadline.weight(.medium)).tint(Palette.textPrimary)
        }
    }

    private func load() async {
        do {
            let associations = try await InsightsLoader.load(database: history.database, endingAt: history.today)
            guard !Task.isCancelled else { return }
            sections = InsightsLogic.sections(associations)
            failed = false
        } catch {
            Logger(subsystem: "Pulse", category: "insights").error("Load failed: \(error.localizedDescription, privacy: .public)")
            failed = true
        }
    }
}

private struct InsightsContent: View {
    let sections: InsightsLogic.Sections

    var body: some View {
        if sections.isEmpty {
            EmptyState(symbol: "square.and.pencil", title: "Nothing to compare yet",
                       message: "Answer a few journal questions each day. Results appear after about two weeks.")
        } else {
            findings
            if !sections.inconclusive.isEmpty { inconclusive }
            if !sections.collecting.isEmpty { collecting }
        }
    }

    private var findings: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("Findings")
            if sections.findings.isEmpty {
                Text("No habit stands out from chance so far. That is a normal result.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            ForEach(sections.findings) { FindingCard(association: $0) }
        }
    }

    private var inconclusive: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("No clear difference", subtitle: "Enough days, but the difference could be chance")
            ForEach(sections.inconclusive) { group in
                row(group.question.shortName,
                    group.items.map { $0.outcome.title }.formatted(.list(type: .and)))
            }
        }
    }

    private var collecting: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("Still collecting")
            ForEach(sections.collecting) { group in
                row(group.question.shortName, InsightsLogic.progress(group))
            }
        }
    }

    private func row(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
            Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
    }
}
