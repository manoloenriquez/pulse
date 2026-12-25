import PulseCore
import PulseMetrics
import SwiftUI

/// Chooses the right screen for a metric.
struct MetricDestination: View {
    let metric: MetricID
    @State private var day: LocalDay?
    private let initialDay: LocalDay?
    @Environment(HistoryStore.self) private var history

    init(metric: MetricID, day: LocalDay?) {
        self.metric = metric
        initialDay = day
        _day = State(initialValue: day)
    }

    var body: some View {
        let binding = Binding { day ?? history.today } set: { day = $0 }
        switch metric {
        case .recovery: RecoveryDetailView(day: binding)
        case .strain, .trainingLoad: StrainDetailView(day: binding)
        case .sleep, .sleepDuration, .sleepDebt, .sleepConsistency, .sleepEfficiency, .napMinutes: SleepDetailView(day: binding, focus: metric)
        case .energy: EnergyDetailView(day: binding)
        case .stress: StressDetailView(day: binding)
        case .heartRate: HeartRateDetailView(day: binding)
        default: MetricDetailView(metric: metric, day: binding)
        }
    }
}

/// Screen for any single measured value.
struct MetricDetailView: View {
    let metric: MetricID
    @Binding var day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router

    var body: some View {
        let summary = history.summary(for: day)
        let value = summary?.values[metric]
        let baseline = summary?.baselines[metric]
        let earlier = value == nil && metric.changesSlowly ? history.latest(metric, upTo: day) : nil
        DetailScreen(title: metric.title, day: $day) {
            MetricHeadline(metric: metric, value: value ?? earlier?.value, baseline: baseline, reason: reason,
                           note: (earlier.map { "Last recorded \(DateNavigator.phrase($0.day, today: history.today)). " } ?? "") + metric.presentation.summary)
            if metric == .hrvMorning, day == history.today, value == nil {
                PrimaryActionButton("Measure now", symbol: "waveform.path") { router.sheet = .morningHRV }
            }
            MetricChartSection(metric: metric, day: day, baseline: baseline)
            NextStepsSection(metrics: [metric], day: day)
            if let note = comparabilityNote { Text(note).font(.footnote).foregroundStyle(Palette.textSecondary) }
            MethodSection(metric: metric, sources: summary?.valueSources[metric].map { [$0] } ?? [])
        }
    }

    private var reason: UnavailableReason { day == history.today ? .notYet : .noData }

    private var comparabilityNote: String? {
        switch metric {
        case .hrvRMSSD, .hrvSDNN, .hrvMorning:
            "Compare HRV only with your own earlier values from the same source and method. Other people's numbers say little about you."
        case .oxygenSaturation, .respiratoryRate, .wristTemperature:
            "Consumer sensors are not medical devices. If a reading worries you or you feel unwell, talk to a healthcare professional."
        default: nil
        }
    }
}

struct RecoveryDetailView: View {
    @Binding var day: LocalDay
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @State private var habits: [(JournalQuestion, JournalAnswer)] = []

    var body: some View {
        let summary = history.summary(for: day)
        let recovery = summary?.recovery ?? .unavailable(day == history.today ? .notYet : .noData)
        let range = history.typicalRange(.recovery, before: day)
        DetailScreen(title: "Recovery", day: $day) {
            MetricHeadline(metric: .recovery, value: recovery.value?.score, baseline: range, reason: recovery.reason, isScore: true,
                           note: recovery.value.map(interpretation))
            if case .calibrating(let have, let need) = recovery.reason { CalibrationProgress(have: have, need: need) }
            if let score = recovery.value {
                ContributionsSection(title: "What shaped it", subtitle: "Points compared with a day exactly at your normal",
                                     contributions: score.contributions, missing: score.missing, day: day)
            }
            if !habits.isEmpty {
                DetailSection(title: "The evening before") {
                    VStack(alignment: .leading, spacing: Space.s) {
                        ForEach(habits, id: \.0.id) { question, answer in
                            HStack {
                                Text(question.shortName.prefix(1).uppercased() + question.shortName.dropFirst()).foregroundStyle(Palette.textSecondary)
                                Spacer()
                                Text(answer.value.displayText(unit: question.unit)).foregroundStyle(Palette.textPrimary)
                            }
                            .font(.subheadline).accessibilityElement(children: .combine)
                        }
                        NavigationLink("See habit insights", value: Route.insights).font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
                    }
                }
            }
            MetricChartSection(metric: .recovery, day: day, baseline: range)
            if let load = summary?.load.value { LoadSection(load: load) }
            NextStepsSection(metrics: [.recovery, .hrvRMSSD, .restingHeartRate, .hrvSDNN, .hrvMorning], day: day)
            MethodSection(metric: .recovery, provenance: recovery.provenance)
        }
        .task(id: day) { await loadHabits() }
    }

    private func interpretation(_ score: RecoveryScore) -> String {
        switch score.band {
        case .low: "Your body shows signs of strain compared with your normal. An easier day gives it room to catch up."
        case .moderate: "You are close to your usual state. Train as you normally would and watch how you feel."
        case .high: "Your readings are at or above your normal. A demanding session is reasonable if you feel ready."
        }
    }

    private func loadHabits() async {
        habits = []
        guard let database = services?.database, let answers = try? await database.answers(for: day - 1), !answers.isEmpty,
              let questions = try? await database.questions() else { return }
        let relevant = questions.filter { $0.moment == .evening && $0.answerType != .text }
        habits = relevant.compactMap { question in
            guard let answer = answers.first(where: { $0.questionID == question.id }), answer.value != .yesNo(false) else { return nil }
            return (question, answer)
        }.prefix(5).map { $0 }
    }
}

extension JournalValue {
    func displayText(unit: String?) -> String {
        switch self {
        case .yesNo(let value): value ? "Yes" : "No"
        case .number(let value): value.formatted(.number.precision(.fractionLength(0...1))) + (unit.map { " \(value == 1 && $0.hasSuffix("s") ? String($0.dropLast()) : $0)" } ?? "")
        case .rating(let value): "\(value) of 5"
        case .time(let minutes): LocalClock.text(minutes: Double(minutes))
        case .text(let value): value
        }
    }
}

enum LocalClock {
    /// Formats minutes after midnight in the user's 12- or 24-hour style.
    static func text(minutes: Double) -> String {
        let wrapped = (Int(minutes.rounded()) % 1440 + 1440) % 1440
        let date = Date(timeIntervalSince1970: Double(wrapped) * 60)
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = .gmt
        return date.formatted(style)
    }
}

extension HistoryStore {
    /// The spread of a score over the 60 days before `day`: its middle half, given at least 14 days.
    /// Scores have no baseline of their own in the engine because they already are relative to one.
    func typicalRange(_ metric: MetricID, before day: LocalDay) -> Baseline? {
        let values = DayRange(day - 60, day - 1).days.compactMap { summaries[$0]?.values[metric] }.sorted()
        guard values.count >= 14 else { return nil }
        func quantile(_ q: Double) -> Double {
            let position = q * Double(values.count - 1), low = Int(position)
            return values[low] + (values[min(low + 1, values.count - 1)] - values[low]) * (position - Double(low))
        }
        return Baseline(metric: metric, center: quantile(0.5), lower: quantile(0.25), upper: quantile(0.75), count: values.count,
                        confidence: values.count >= 28 ? .high : .medium)
    }
}

/// Progress towards a personal baseline.
struct CalibrationProgress: View {
    let have: Int
    let need: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.xs) {
                ForEach(0..<need, id: \.self) { index in
                    Capsule().fill(index < have ? Palette.recovery : Palette.track).frame(height: 8)
                }
            }
            Text("\(have) of \(need) nights with readings").font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Short-term against long-term load, as two bars on one scale.
struct LoadSection: View {
    let load: TrainingLoad

    var body: some View {
        DetailSection(title: "Recent training load", subtitle: phrase) {
            VStack(alignment: .leading, spacing: Space.m) {
                bar("Last 7 days", load.acute, Palette.strain)
                bar("Last 28 days", load.chronic, Palette.strain.opacity(0.5))
            }
        }
    }

    private var phrase: String {
        guard load.chronic > 1 else { return "Too little load to compare yet" }
        let ratio = load.acute / load.chronic
        return ratio > 1.25 ? "Higher than you are used to" : ratio < 0.8 ? "Lighter than you are used to" : "In line with what you are used to"
    }

    private func bar(_ name: String, _ value: Double, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                Text(name).font(.subheadline).foregroundStyle(Palette.textSecondary)
                Spacer()
                Text("\(Int(value.rounded())) per day").font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textPrimary)
            }
            GeometryReader { proxy in
                Capsule().fill(color).frame(width: max(4, proxy.size.width * value / max(load.acute, load.chronic, 1)))
            }
            .frame(height: 8)
        }
        .accessibilityElement(children: .combine)
    }
}
