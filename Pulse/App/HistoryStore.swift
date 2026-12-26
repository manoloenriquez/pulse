import Foundation
import OSLog
import PulseCore
import PulseStore

/// What the screens show: recent summaries, the profile and the known sources, kept current as data changes.
///
/// Holds the last `window` days in memory. Older days are loaded when a screen asks for them.
@Observable
final class HistoryStore {
    static let window = 90
    private static let log = Logger(subsystem: "Pulse", category: "history")

    let database: PulseDatabase
    @ObservationIgnored private let now: () -> Date

    /// Stays yesterday's date after midnight until the night is over. See ``DayStarts``.
    private(set) var today: LocalDay
    private(set) var timeline: TimeZoneTimeline
    private(set) var summaries: [LocalDay: DailySummary] = [:]
    private(set) var firstDay: LocalDay?
    private(set) var profile = UserProfile()
    private(set) var priority = SourcePriority()
    private(set) var sources: [SourceID: DataSource] = [:]
    private(set) var devices: [WearableDevice] = []
    private(set) var isLoaded = false
    /// Increases whenever stored data changed. Use as a task identity to reload a query.
    private(set) var revision = 0

    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var pending: Set<StoreDomain> = []

    init(database: PulseDatabase, now: @escaping () -> Date) {
        self.database = database
        self.now = now
        // Until the first load, days as someone without a recorded night has them.
        let timeline = TimeZoneTimeline(timeZone: .current, dayStarts: DayStarts())
        self.timeline = timeline
        today = timeline.day(for: now())
    }

    isolated deinit { listener?.cancel() }

    var currentDate: Date { now() }
    var formatter: MetricFormatter { MetricFormatter(units: profile.units, weight: profile.weightUnit) }

    func start() async {
        await reload(Set(StoreDomain.allCases))
        guard listener == nil else { return }
        let changes = database.changes()
        listener = Task { [weak self] in
            for await domains in changes {
                guard let self else { return }
                let isScheduled = !pending.isEmpty
                pending.formUnion(domains)
                guard !isScheduled else { continue }
                // Coalesce bursts, such as a recalculation of many days.
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    guard let self else { return }
                    let domains = pending
                    pending = []
                    await reload(domains)
                }
            }
        }
    }

    func summary(for day: LocalDay) -> DailySummary? { summaries[day] }
    var recent: [DailySummary] { summaries.values.sorted { $0.day < $1.day } }

    /// The most recent `count` daily values ending with `day`; missing days stay `nil`.
    func trend(_ metric: MetricID, endingAt day: LocalDay, count: Int = 14) -> [Double?] {
        DayRange(endingAt: day, count: count).days.map { summaries[$0]?.values[metric] }
    }

    /// The last value up to `day` among the loaded days, for metrics nobody measures daily.
    func latest(_ metric: MetricID, upTo day: LocalDay) -> (day: LocalDay, value: Double)? {
        summaries.values.filter { $0.day <= day && $0.values[metric] != nil }.max { $0.day < $1.day }
            .flatMap { summary in summary.values[metric].map { (summary.day, $0) } }
    }

    func sourceName(_ id: SourceID) -> String {
        id == .estimatedSleep ? "Estimated by Pulse" : sources[id]?.name ?? sources[id]?.kind.title ?? "Unknown source"
    }

    /// Makes sure `range` is available from `summary(for:)`.
    func ensure(_ range: DayRange) async {
        let missing = range.days.filter { summaries[$0] == nil && $0 <= today && $0 >= (firstDay ?? today) }
        guard let first = missing.first, let last = missing.last else { return }
        do {
            for summary in try await database.summaries(in: DayRange(first, last)) { summaries[summary.day] = summary }
        } catch { report(error) }
    }

    /// When `today` ends at the latest. Going to sleep ends it earlier, but that is only known afterwards.
    var todayEnds: Date { timeline.start(of: today + 1) }

    /// Call when the clock or the time zone may have moved on.
    func refreshClock() async {
        do {
            timeline = try await database.dayTimeline()
            let day = timeline.day(for: now())
            if day != today { today = day }
        } catch { report(error) }
    }

    func save(profile: UserProfile) async throws {
        try await database.setSetting(.profile, profile)
        self.profile = profile
    }

    func save(priority: SourcePriority) async throws {
        try await database.setSetting(.sourcePriority, priority)
        self.priority = priority
        // A different choice of source changes every score that used the old one.
        if let firstDay { try await database.markDirty(from: firstDay) }
    }

    private func reload(_ domains: Set<StoreDomain>) async {
        do {
            await refreshClock()
            if !domains.isDisjoint(with: [.settings]) {
                profile = try await database.setting(.profile)
                priority = try await database.setting(.sourcePriority)
            }
            if !domains.isDisjoint(with: [.devices, .samples, .sleep, .workouts]) {
                devices = try await database.devices()
                sources = Dictionary(try await database.sources().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            if !domains.isDisjoint(with: [.summaries, .samples, .sleep]) {
                firstDay = try await database.firstRecordedDay()
            }
            if domains.contains(.summaries) {
                let first = min(today - Self.window, summaries.keys.min() ?? today)
                let loaded = try await database.summaries(in: DayRange(first, today))
                summaries = Dictionary(loaded.map { ($0.day, $0) }, uniquingKeysWith: { _, new in new })
            }
            isLoaded = true
            revision &+= 1
        } catch { report(error) }
    }

    private func report(_ error: any Error) {
        Self.log.error("Load failed: \(error.localizedDescription, privacy: .public)")
    }
}
