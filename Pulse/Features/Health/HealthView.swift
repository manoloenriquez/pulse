import PulseCore
import SwiftUI

/// Every measured value of one day, grouped by what it tells you. Metrics without any source are listed apart,
/// with what would provide them, so an empty sensor never looks like a reading.
struct HealthView: View {
    @State private var chosenDay: LocalDay?
    @Environment(HistoryStore.self) private var history
    @Environment(LiveMonitor.self) private var live
    @Environment(HealthController.self) private var health
    @Environment(Router.self) private var router

    private static let groups: [(title: String, metrics: [MetricID])] = [
        ("Heart", [.restingHeartRate, .hrvRMSSD, .hrvSDNN, .hrvMorning]),
        ("Sleep and recovery", [.recovery, .sleepDuration, .sleepDebt]),
        ("Load through the day", [.energy, .stress]),
        ("Activity", [.steps, .activeEnergy, .vo2Max]),
        ("Body", [.respiratoryRate, .oxygenSaturation, .wristTemperature, .bodyMass]),
    ]

    private var day: LocalDay { min(chosenDay ?? history.today, history.today) }

    var body: some View {
        let recorded = Set(history.summaries.values.flatMap(\.values.keys))
        let missing = Self.groups.flatMap(\.metrics).filter { !recorded.contains($0) }
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                DateNavigator(day: Binding { day } set: { chosenDay = $0 }, today: history.today, earliest: history.firstDay)
                    .frame(maxWidth: .infinity).padding(.bottom, -Space.l)
                if day == history.today { livePanel }
                ForEach(Self.groups, id: \.title) { group in
                    let metrics = group.metrics.filter(recorded.contains)
                    if !metrics.isEmpty { section(group.title, metrics) }
                }
                if history.isLoaded, recorded.isEmpty { nothingYet }
                if !missing.isEmpty, !recorded.isEmpty { missingSection(missing) }
            }
            .padding(.horizontal, Space.l).padding(.bottom, Space.section)
        }
        .screenBackground()
        .navigationTitle("Health")
        .toolbar { AppToolbar() }
        .refreshable { await health.sync() }
        .task(id: day) { await history.ensure(DayRange(endingAt: day, count: 30)) }
    }

    @ViewBuilder private var livePanel: some View {
        if live.heartRate != nil {
            NavigationLink(value: Route.metric(.heartRate)) { LiveHeartRatePanel().contentShape(.rect) }
                .buttonStyle(.plain).accessibilityHint("Opens heart rate")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                LiveHeartRatePanel()
                NavigationLink("Heart rate today", value: Route.metric(.heartRate)).font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
            }
        }
    }

    private func section(_ title: String, _ metrics: [MetricID]) -> some View {
        let summary = history.summary(for: day)
        return VStack(alignment: .leading, spacing: Space.xs) {
            SectionHeader(title)
            VStack(spacing: 0) {
                ForEach(metrics) { metric in
                    NavigationLink(value: Route.metric(metric, day: chosenDay)) {
                        let earlier = summary?.values[metric] == nil && metric.changesSlowly ? history.latest(metric, upTo: day) : nil
                        MetricSummary(metric: metric, value: summary?.values[metric] ?? earlier?.value,
                                      baseline: summary?.baselines[metric] ?? (metric.isScore ? history.typicalRange(metric, before: day) : nil),
                                      trend: metric.changesSlowly ? [] : history.trend(metric, endingAt: day),
                                      unavailableText: day == history.today ? "Nothing yet today" : "Not recorded",
                                      note: earlier.map { "Last recorded \(DateNavigator.phrase($0.day, today: history.today))" })
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("health.\(metric.rawValue)")
                    if metric != metrics.last { Divider().overlay(Palette.hairline) }
                }
            }
        }
    }

    private var nothingYet: some View {
        EmptyState(symbol: "heart.text.square", title: "No measurements yet",
                   message: "Connect a heart rate sensor or Apple Health. Values appear here as soon as they are recorded.",
                   actionTitle: "Connect a sensor") { router.sheet = .device }
    }

    private func missingSection(_ metrics: [MetricID]) -> some View {
        DetailSection(title: "Not recorded by your sources") {
            VStack(alignment: .leading, spacing: Space.l) {
                ForEach(metrics) { metric in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(metric.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(metric.requirement).font(.footnote).foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

extension MetricID {
    var isScore: Bool {
        switch self {
        case .recovery, .strain, .sleep, .energy, .stress: true
        default: false
        }
    }

    /// Not measured every day, so the last value stays meaningful.
    var changesSlowly: Bool { self == .bodyMass || self == .vo2Max }

    /// What has to be connected for this value to exist.
    var requirement: String {
        switch self {
        case .restingHeartRate: "Needs heart rate overnight, or a value from Apple Health."
        case .hrvRMSSD: "Needs a sensor that sends heartbeat intervals overnight, such as a chest strap or a WHOOP."
        case .hrvSDNN: "Comes from Apple Health when Apple Watch or another device saves it."
        case .hrvMorning: "Take a short morning measurement with a sensor that sends heartbeat intervals."
        case .recovery: "Needs a week of nights with resting heart rate or HRV."
        case .sleepDuration, .sleepDebt: "Needs sleep from Apple Health, or nights you enter yourself."
        case .energy, .stress: "Needs heart rate during the day and a resting heart rate."
        case .steps: "Comes from Apple Health. Your iPhone counts steps by itself."
        case .activeEnergy: "Comes from Apple Health. Pulse does not guess calories."
        case .vo2Max: "Comes from Apple Health when a watch estimates it."
        case .respiratoryRate, .oxygenSaturation, .wristTemperature:
            "Needs a device that saves it to Apple Health. The live Bluetooth signal of a sensor does not include it."
        case .bodyMass: "Comes from Apple Health when you or a scale record it."
        default: "Nothing has recorded this yet."
        }
    }
}

/// Sensor and settings, in the same place on every tab.
struct AppToolbar: ToolbarContent {
    @Environment(Router.self) private var router
    @Environment(LiveMonitor.self) private var live

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { router.sheet = .device } label: {
                Label(live.heartRate.map { "Sensor, \(Int($0.rounded())) beats per minute" } ?? "Sensor, \(live.snapshot.statusText)",
                      systemImage: symbol)
            }
            .tint(live.heartRate == nil ? Palette.textPrimary : Palette.recovery)
            .accessibilityIdentifier("toolbar.device")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { router.sheet = .settings } label: { Label("Settings", systemImage: "gearshape") }
                .tint(Palette.textPrimary).accessibilityIdentifier("toolbar.settings")
        }
    }

    private var symbol: String {
        switch live.snapshot.connection {
        case .receiving where live.snapshot.freshness == .live: "sensor.tag.radiowaves.forward.fill"
        case .bluetoothOff, .bluetoothUnavailable, .unauthorized: "exclamationmark.triangle"
        default: "sensor.tag.radiowaves.forward"
        }
    }
}
