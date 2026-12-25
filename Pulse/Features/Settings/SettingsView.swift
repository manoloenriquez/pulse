import PulseCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(Router.self) private var router
    @Environment(HistoryStore.self) private var history
    @Environment(HealthController.self) private var health
    @Environment(LiveMonitor.self) private var live
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDeletion = false
    @State private var isDeleting = false
    @State private var error: String?

    var body: some View {
        @Bindable var preferences = preferences
        NavigationStack {
            PulseForm {
                Section("You") {
                    NavigationLink("Profile and units") { ProfileSettingsView() }.accessibilityIdentifier("settings.profile")
                    NavigationLink("Goals and sleep") { GoalSettingsView() }
                    NavigationLink("Heart rate zones") { ZoneSettingsView() }
                }
                Section("Data") {
                    Button {
                        dismiss()
                        router.sheet = .device
                    } label: { LabeledContent("Sensor", value: live.snapshot.device?.name ?? "None").foregroundStyle(Palette.textPrimary) }
                    NavigationLink { HealthSettingsView() } label: { LabeledContent("Apple Health", value: healthStatus) }
                    NavigationLink("Connect your wearable") { WearableGuideView() }.accessibilityIdentifier("settings.guide")
                    NavigationLink("Sources and priority") { SourceSettingsView() }.accessibilityIdentifier("settings.sources")
                    NavigationLink("Export and backup") { DataSettingsView() }.accessibilityIdentifier("settings.data")
                }
                Section("App") {
                    NavigationLink("Notifications") { NotificationSettingsView() }
                    Button("Arrange Today") {
                        dismiss()
                        router.sheet = .customizeToday
                    }
                    .foregroundStyle(Palette.textPrimary)
                    Picker("Appearance", selection: $preferences.appearance) {
                        ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
                Section {
                    Toggle("Lock Pulse", isOn: $preferences.isAppLockEnabled).accessibilityIdentifier("settings.lock")
                    Toggle("Show values on the Lock Screen", isOn: $preferences.showsHealthOnLockScreen)
                } header: { Text("Privacy") } footer: {
                    Text("The lock uses Face ID, Touch ID or your passcode. Without values on the Lock Screen, widgets there show no numbers while your iPhone is locked, and a running workout shows only its kind and the time.")
                }
                Section {
                    Toggle("Demo", isOn: Binding { preferences.isDemo } set: { isOn in
                        dismiss()
                        Task { await model.setDemo(isOn) }
                    })
                    .accessibilityIdentifier("settings.demo")
                } footer: { Text("Explore Pulse with four months of simulated data. It is stored apart from yours and never reaches Apple Health.") }
                Section("About") {
                    NavigationLink("How the numbers are made") { AlgorithmsView() }
                    NavigationLink("Privacy") { PrivacyView() }
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                    ProjectLinkRow(title: "Privacy policy", link: .privacyPolicy).accessibilityIdentifier("settings.policy")
                    ProjectLinkRow(title: "Help and support", link: .support).accessibilityIdentifier("settings.support")
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
                }
                if !preferences.isDemo {
                    Section {
                        Button("Delete all data", role: .destructive) { confirmsDeletion = true }.disabled(isDeleting)
                            .accessibilityIdentifier("settings.deleteAll")
                    } footer: { Text("Removes everything Pulse has stored on this iPhone. Apple Health is not changed.") }
                }
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: preferences.showsHealthOnLockScreen) {
                model.publishWidgets()
                model.services?.workouts.refreshLockScreen()
            }
            .alert("Delete all data?", isPresented: $confirmsDeletion) {
                Button("Delete everything", role: .destructive) { Task { await deleteAll() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This cannot be undone. Make a backup first if you may want your data back.") }
            .alert("Could not delete", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) { Button("OK") {} } message: { Text(error ?? "") }
        }
    }

    private var healthStatus: String {
        switch health.status {
        case .unavailable: preferences.isDemo ? "Off in demo" : "Unavailable"
        case .off: "Off"
        case .syncing: "Syncing"
        case .idle: "On"
        case .failed: "Needs attention"
        }
    }

    private func deleteAll() async {
        isDeleting = true
        defer { isDeleting = false }
        do {
            try await model.deleteEverything()
            dismiss()
        } catch { self.error = "Some data could not be deleted. Try again." }
    }
}

/// Edits a copy of the profile and stores it when it changed. Scores are recalculated by the store afterwards.
struct ProfileEditing<Content: View>: View {
    let title: String
    @ViewBuilder let content: (Binding<UserProfile>) -> Content
    @Environment(HistoryStore.self) private var history
    @State private var draft: UserProfile?
    @State private var failed = false

    var body: some View {
        let binding = Binding { draft ?? history.profile } set: { draft = $0 }
        PulseForm { content(binding) }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            // Waits for a pause in typing, because every save recalculates the open days.
            .task(id: draft) {
                guard draft != nil else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                await save()
            }
            .onDisappear { Task { await save() } }
            .alert("Could not save your profile", isPresented: $failed) { Button("OK") {} }
    }

    private func save() async {
        guard let draft, draft != history.profile else { return }
        do { try await history.save(profile: draft) } catch { failed = true }
    }
}

struct ProfileSettingsView: View {
    var body: some View {
        ProfileEditing(title: "Profile and units") { ProfileFields(profile: $0) }
    }
}

/// Shared by onboarding and settings.
struct ProfileFields: View {
    @Binding var profile: UserProfile
    var showsUnits = true

    var body: some View {
        Section {
            TextField("Name", text: $profile.name).textContentType(.givenName).accessibilityIdentifier("profile.name")
            OptionalDateRow(title: "Date of birth", date: $profile.birthDate)
            Picker("Sex", selection: $profile.sex) {
                Text("Female").tag(PhysiologicalSex.female)
                Text("Male").tag(PhysiologicalSex.male)
                Text("Not set").tag(PhysiologicalSex.unspecified)
            }
        } footer: { Text("Age estimates your maximum heart rate. Sex changes how heart rate counts towards strain. Everything here is optional.") }
        Section {
            MeasurementRow(title: "Height", value: $profile.heightMeters, unit: profile.units == .metric ? "cm" : "in",
                           factor: profile.units == .metric ? 100 : 39.370_078_7, range: 0.9...2.5)
            MeasurementRow(title: "Weight", value: $profile.bodyMassKilograms, unit: profile.weightUnit == .kilograms ? "kg" : "lb",
                           factor: profile.weightUnit == .kilograms ? 1 : 2.204_622_621_8, range: 25...350)
        }
        if showsUnits {
            Section("Units") {
                Picker("Distance", selection: $profile.units) {
                    Text("Kilometers").tag(UnitSystem.metric)
                    Text("Miles").tag(UnitSystem.imperial)
                }
                Picker("Weights", selection: $profile.weightUnit) {
                    Text("Kilograms").tag(WeightUnit.kilograms)
                    Text("Pounds").tag(WeightUnit.pounds)
                }
            }
        }
    }
}

/// A date that can stay unset.
struct OptionalDateRow: View {
    let title: String
    @Binding var date: Date?

    var body: some View {
        if let value = date {
            HStack {
                DatePicker(title, selection: Binding { value } set: { date = $0 }, in: ...Date(), displayedComponents: .date)
                Button { date = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.textSecondary) }
                    .buttonStyle(.plain).frame(width: 32, height: 44).accessibilityLabel("Clear \(title.lowercased())")
            }
        } else {
            Button { date = Calendar.current.date(byAdding: .year, value: -30, to: Date()) } label: {
                LabeledContent(title, value: "Not set").foregroundStyle(Palette.textPrimary)
            }
        }
    }
}

/// A number in the user's unit, stored in the canonical one. Values outside the plausible range are not stored.
struct MeasurementRow: View {
    let title: String
    @Binding var value: Double?
    let unit: String
    var factor = 1.0
    let range: ClosedRange<Double>
    @State private var text = ""
    @FocusState private var isFocused: Bool

    private var parsed: Double? { (try? Double(text, format: .number)).map { $0 / factor } }
    private var isInvalid: Bool { !text.isEmpty && !(parsed.map(range.contains) ?? false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                TextField("Not set", text: $text).keyboardType(.decimalPad).multilineTextAlignment(.trailing).focused($isFocused)
                    .frame(maxWidth: 110).accessibilityLabel("\(title) in \(unit)")
                Text(unit).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
            if isInvalid, !isFocused {
                Text("Enter a value between \(shown(range.lowerBound)) and \(shown(range.upperBound)).").font(.footnote).foregroundStyle(Palette.caution)
            }
        }
        .onAppear { text = value.map(shown) ?? "" }
        .onChange(of: factor) { text = value.map(shown) ?? "" }
        .onChange(of: text) {
            guard isFocused else { return }
            if text.isEmpty { value = nil } else if let parsed, range.contains(parsed) { value = parsed }
        }
    }

    private func shown(_ value: Double) -> String { (value * factor).formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
}

struct GoalSettingsView: View {
    var body: some View {
        ProfileEditing(title: "Goals and sleep") { profile in
            GoalFields(profile: profile)
            SleepGoalFields(profile: profile)
        }
    }
}

extension FitnessGoal {
    var title: String {
        switch self {
        case .generalHealth: "Stay healthy"
        case .buildFitness: "Build endurance"
        case .buildStrength: "Get stronger"
        case .sleepBetter: "Sleep better"
        case .manageStress: "Manage stress"
        case .returnToTraining: "Return to training"
        }
    }
}

struct GoalFields: View {
    @Binding var profile: UserProfile

    var body: some View {
        Section {
            ForEach(FitnessGoal.allCases) { goal in
                Button {
                    if profile.goals.contains(goal) { profile.goals.remove(goal) } else { profile.goals.insert(goal) }
                } label: {
                    HStack {
                        Text(goal.title).foregroundStyle(Palette.textPrimary)
                        Spacer()
                        if profile.goals.contains(goal) { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Palette.recovery) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(profile.goals.contains(goal) ? .isSelected : [])
            }
        } header: { Text("Goals") }
        Section {
            Stepper(value: $profile.weeklyTrainingDays, in: 0...7) {
                LabeledContent("Training days per week", value: profile.weeklyTrainingDays.formatted())
            }
        }
    }
}

struct SleepGoalFields: View {
    @Binding var profile: UserProfile

    var body: some View {
        Section {
            Stepper(value: $profile.sleepGoalMinutes, in: 300...660, step: 15) {
                LabeledContent("Sleep goal", value: MetricFormatter.duration(minutes: profile.sleepGoalMinutes))
            }
            ClockRow(title: "Usual bedtime", minutes: $profile.typicalBedtimeMinutes)
            ClockRow(title: "Usual wake time", minutes: $profile.typicalWakeMinutes)
        } header: { Text("Sleep") } footer: {
            Text("Most adults need seven to nine hours. Pulse adds a little after short nights and hard days, and always shows how much.\n\nA new day starts after you have slept, not at midnight. Without recorded sleep it starts three hours before your usual wake time.")
        }
    }
}

/// A clock time stored as minutes after midnight, independent of any time zone.
struct ClockRow: View {
    let title: String
    @Binding var minutes: Int

    var body: some View {
        DatePicker(title, selection: Binding {
            Date(timeIntervalSince1970: Double(minutes) * 60)
        } set: { minutes = Int($0.timeIntervalSince1970 / 60) % 1440 }, displayedComponents: .hourAndMinute)
            .environment(\.timeZone, .gmt)
    }
}
