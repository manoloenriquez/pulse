import SwiftUI
import UserNotifications

struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(HistoryStore.self) private var history
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var isDenied = false

    var body: some View {
        @Bindable var preferences = preferences
        PulseForm {
            if isDenied {
                Section {
                    Text("Notifications for Pulse are turned off in Settings.").foregroundStyle(Palette.textPrimary)
                    Button("Open Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }
                }
            }
            Section {
                Toggle("Morning summary", isOn: asking(\.morningSummary))
                if preferences.notifications.morningSummary { ClockRow(title: "Time", minutes: $preferences.notifications.morningMinutes) }
            }
            Section {
                Toggle("Bedtime reminder", isOn: asking(\.bedtimeReminder))
                if preferences.notifications.bedtimeReminder {
                    Stepper(value: $preferences.notifications.bedtimeLeadMinutes, in: 0...120, step: 15) {
                        LabeledContent("Before bedtime", value: MetricFormatter.duration(minutes: Double(preferences.notifications.bedtimeLeadMinutes)))
                    }
                }
            }
            Section {
                Toggle("Journal reminder", isOn: asking(\.journalReminder))
                if preferences.notifications.journalReminder { ClockRow(title: "Time", minutes: $preferences.notifications.journalMinutes) }
            }
            Section { Toggle("Rest timer during workouts", isOn: asking(\.restTimer)) }
            Section {
                Toggle("Show health values", isOn: $preferences.notifications.showsHealthValues)
            } footer: { Text("When off, notifications contain no numbers, so nobody can read them on your Lock Screen.") }
        }
        .navigationTitle("Notifications").navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            isDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
        .onChange(of: preferences.notifications) {
            model.services?.workouts.updateRestAlert()
            Task { await model.notifications.reschedule(history: history) }
        }
    }

    /// Turning something on is the moment to ask for permission.
    private func asking(_ path: WritableKeyPath<NotificationPreferences, Bool>) -> Binding<Bool> {
        Binding { preferences.notifications[keyPath: path] } set: { isOn in
            preferences.notifications[keyPath: path] = isOn
            guard isOn else { return }
            Task {
                let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                isDenied = !allowed
                model.services?.workouts.updateRestAlert()
                if allowed { await model.notifications.reschedule(history: history) }
            }
        }
    }
}
