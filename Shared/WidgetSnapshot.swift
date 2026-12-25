import Foundation

/// The only data shared with the widget extension: a few rounded numbers, never raw samples.
nonisolated struct WidgetSnapshot: Codable, Hashable, Sendable {
    struct Score: Codable, Hashable, Sendable {
        /// `nil` when unavailable; `note` then says why.
        var value: Double?
        var note: String
        /// Typical range on the same scale, if a baseline exists.
        var lower: Double?
        var upper: Double?
    }

    var day: String
    /// When the day ends if no sleep ends it earlier. `nil` in a file from an older version.
    var expiresAt: Date?
    var updatedAt: Date
    var isDemo: Bool
    /// Set by the user. When false, widgets on the Lock Screen show no values.
    var showsOnLockScreen: Bool
    var recovery: Score
    var sleep: Score
    /// Hours and minutes asleep, for example "7h 12m".
    var sleepDuration: String?
    var strain: Score
    var strainTarget: ClosedRange<Double>?
    var recommendation: String

    /// True once a new day has begun, so yesterday's score is never shown as today's.
    func isOutdated(at date: Date) -> Bool {
        guard updatedAt != .distantPast else { return false }
        return expiresAt.map { date >= $0 } ?? true
    }

    static let empty = WidgetSnapshot(
        day: "", updatedAt: .distantPast, isDemo: false, showsOnLockScreen: false,
        recovery: Score(value: nil, note: "Open Pulse to start"), sleep: Score(value: nil, note: "No sleep yet"),
        sleepDuration: nil, strain: Score(value: nil, note: "No heart rate yet"), strainTarget: nil,
        recommendation: "Open Pulse to set up your data.")

    static let sample = WidgetSnapshot(
        day: "2026-01-15", expiresAt: .distantFuture, updatedAt: Date(timeIntervalSince1970: 1_768_460_400), isDemo: true, showsOnLockScreen: true,
        recovery: Score(value: 72, note: "Above your normal", lower: 48, upper: 74),
        sleep: Score(value: 84, note: "7h 12m of 7h 50m"), sleepDuration: "7h 12m",
        strain: Score(value: 31, note: "Target 40–58"), strainTarget: 40...58,
        recommendation: "Ready for a solid session.")
}

nonisolated enum WidgetSnapshotStore {
    private static var url: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "PulseAppGroup") as? String,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return container.appending(path: "widget-snapshot.json")
    }

    static func read() -> WidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    static func write(_ snapshot: WidgetSnapshot) throws {
        guard let url else { return }
        try JSONEncoder().encode(snapshot)
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func delete() {
        if let url { try? FileManager.default.removeItem(at: url) }
    }
}
