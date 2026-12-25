import Foundation
import Observation
import PulseCore

enum AppTab: String, CaseIterable, Hashable {
    case today, health, train, trends, journal

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var symbol: String {
        switch self {
        case .today: "sun.horizon"
        case .health: "heart.text.square"
        case .train: "figure.run"
        case .trends: "chart.xyaxis.line"
        case .journal: "square.and.pencil"
        }
    }
}

/// Screens that can be pushed on any tab.
enum Route: Hashable {
    /// `day` nil means the current day.
    case metric(MetricID, day: LocalDay? = nil)
    case workout(UUID)
    case exercise(String)
    case insights
    case report(ReportPeriod)
    case workoutHistory
    case records
}

enum ReportPeriod: String, Hashable, CaseIterable { case week, month }

enum AppSheet: Identifiable, Hashable {
    case settings
    case device
    case startWorkout
    case journal(LocalDay)
    case logSleep(LocalDay)
    case customizeToday
    case morningHRV

    var id: String { String(describing: self) }
}

/// Each tab keeps its own navigation path; switching tabs never loses your place.
@Observable
final class Router {
    var tab: AppTab = .today
    var paths: [AppTab: [Route]] = [:]
    var sheet: AppSheet?
    /// The full-screen workout. Minimising it leaves the session running.
    var showsActiveWorkout = false
    /// A day requested by a link; the Journal tab consumes it.
    var requestedDay: LocalDay?
    /// Workout files another app handed over; the Train tab consumes them, after onboarding if need be.
    var files: [URL] = []

    func path(for tab: AppTab) -> [Route] { paths[tab] ?? [] }
    func reset() {
        tab = .today
        paths = [:]
        sheet = nil
        showsActiveWorkout = false
        requestedDay = nil
    }

    func push(_ route: Route) { paths[tab, default: []].append(route) }

    func open(file: URL) {
        sheet = nil
        tab = .train
        files.append(file)
    }

    func open(_ link: DeepLink) {
        sheet = nil
        switch link {
        case .tab(let tab): self.tab = tab
        case .metric(let metric, let day):
            tab = metric == .recovery || metric == .strain || metric == .sleep ? .today : .health
            paths[tab] = [.metric(metric, day: day)]
        case .activeWorkout:
            tab = .train
            showsActiveWorkout = true
        case .startWorkout:
            tab = .train
            sheet = .startWorkout
        case .journal(let day):
            tab = .journal
            requestedDay = day
        case .device: sheet = .device
        }
    }
}

/// `pulse://metric/recovery?day=2026-12-25`, `pulse://workout/active`, `pulse://device`, `pulse://tab/trends`
enum DeepLink: Hashable {
    case tab(AppTab)
    case metric(MetricID, day: LocalDay?)
    case activeWorkout
    case startWorkout
    case journal(LocalDay?)
    case device

    init?(_ url: URL) {
        guard url.scheme == "pulse", let host = url.host() else { return nil }
        let argument = url.pathComponents.dropFirst().first
        let day = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "day" }?.value.flatMap(LocalDay.init)
        switch (host, argument) {
        case ("tab", let name?): guard let tab = AppTab(rawValue: name) else { return nil }; self = .tab(tab)
        case ("metric", let name?): guard let metric = MetricID(rawValue: name) else { return nil }; self = .metric(metric, day: day)
        case ("workout", "active"): self = .activeWorkout
        case ("workout", "start"): self = .startWorkout
        case ("journal", _): self = .journal(day)
        case ("device", _): self = .device
        default: return nil
        }
    }
}
