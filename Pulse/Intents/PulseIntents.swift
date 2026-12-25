import AppIntents
import PulseCore

/// Speaks today's scores without opening the app. Needs an unlocked iPhone, because the answer is health data.
struct TodayScoresIntent: AppIntent {
    static let title: LocalizedStringResource = "Get today's scores"
    static let description = IntentDescription("Tells you today's recovery, sleep and strain.")
    static let authenticationPolicy = IntentAuthenticationPolicy.requiresLocalDeviceAuthentication

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = Self.sentence(for: WidgetSnapshotStore.read(), at: Date())
        return .result(value: text, dialog: "\(text)")
    }

    static func sentence(for snapshot: WidgetSnapshot?, at date: Date) -> String {
        guard let snapshot, !snapshot.isOutdated(at: date) else { return "Pulse has no scores for today yet. Open it once to update." }
        var parts: [String] = []
        if let value = snapshot.recovery.value { parts.append("Recovery is \(Int(value)), \(snapshot.recovery.note.lowercasedFirst)") }
        if let duration = snapshot.sleepDuration { parts.append("you slept \(duration)") }
        if let value = snapshot.strain.value { parts.append("strain is \(Int(value))") }
        guard !parts.isEmpty else { return "Pulse has no scores for today yet." }
        let sentence = parts.joined(separator: ", ") + "."
        return (snapshot.isDemo ? "Demo data. " : "") + sentence.prefix(1).uppercased() + sentence.dropFirst()
    }
}

private nonisolated extension String { var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() } }

struct StartWorkoutIntent: AppIntent {
    static let title: LocalizedStringResource = "Start a workout"
    static let description = IntentDescription("Opens Pulse, ready to start a workout.")
    static let openAppWhenRun = true
    @Dependency private var router: Router

    @MainActor func perform() async throws -> some IntentResult {
        router.open(.startWorkout)
        return .result()
    }
}

struct OpenJournalIntent: AppIntent {
    static let title: LocalizedStringResource = "Open today's journal"
    static let description = IntentDescription("Opens the journal for today.")
    static let openAppWhenRun = true
    @Dependency private var router: Router

    @MainActor func perform() async throws -> some IntentResult {
        router.open(.journal(nil))
        return .result()
    }
}

struct AddSleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Add last night's sleep"
    static let description = IntentDescription("Opens Pulse to enter or correct last night.")
    static let openAppWhenRun = true
    @Dependency private var router: Router

    @MainActor func perform() async throws -> some IntentResult {
        router.tab = .today
        // After midnight and before bed, last night is still the one before today.
        let snapshot = WidgetSnapshotStore.read().flatMap { $0.isOutdated(at: Date()) ? nil : LocalDay($0.day) }
        router.sheet = .logSleep(snapshot ?? LocalDay(Date(), in: .current))
        return .result()
    }
}

struct PulseShortcuts: AppShortcutsProvider {
    static let shortcutTileColor = ShortcutTileColor.teal

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TodayScoresIntent(), phrases: ["How recovered am I in \(.applicationName)", "Get my \(.applicationName) scores"],
                    shortTitle: "Today's scores", systemImageName: "gauge.with.needle")
        AppShortcut(intent: StartWorkoutIntent(), phrases: ["Start a workout in \(.applicationName)", "Start a \(.applicationName) workout"],
                    shortTitle: "Start a workout", systemImageName: "figure.run")
        AppShortcut(intent: OpenJournalIntent(), phrases: ["Open my \(.applicationName) journal", "Journal in \(.applicationName)"],
                    shortTitle: "Journal", systemImageName: "square.and.pencil")
        AppShortcut(intent: AddSleepIntent(), phrases: ["Add sleep in \(.applicationName)", "Log my sleep in \(.applicationName)"],
                    shortTitle: "Add sleep", systemImageName: "moon")
    }
}
