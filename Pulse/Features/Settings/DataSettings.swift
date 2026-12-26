import PulseCore
import PulseMetrics
import PulseServices
import PulseStore
import SwiftUI
import UniformTypeIdentifiers

struct ZoneSettingsView: View {
    @Environment(HistoryStore.self) private var history

    var body: some View {
        let resting = history.recent.reversed().lazy.compactMap { $0.baselines[.restingHeartRate]?.center ?? $0.values[.restingHeartRate] }.first
        ProfileEditing(title: "Heart rate zones") { profile in
            Section {
                MeasurementRow(title: "Maximum heart rate", value: profile.manualMaximumHeartRate, unit: "bpm", range: 120...230)
                MeasurementRow(title: "Resting heart rate", value: profile.manualRestingHeartRate, unit: "bpm", range: 25...110)
            } footer: {
                Text("Leave these empty to use an estimate from your age and the resting heart rate Pulse measures. A tested maximum makes zones and strain more accurate.")
            }
            if let zones = HeartRateZoneModel.zones(profile: profile.wrappedValue, restingHeartRate: resting, on: history.currentDate) {
                Section {
                    ForEach(zones.lowerBounds.indices, id: \.self) { index in
                        let upper = index + 1 < zones.lowerBounds.count ? zones.lowerBounds[index + 1] - 1 : zones.maximum
                        LabeledContent("Zone \(index + 1)", value: "\(Int(zones.lowerBounds[index].rounded()))–\(Int(upper.rounded())) bpm")
                    }
                } header: { Text("Your zones") } footer: {
                    Text("Shares of the range between resting (\(Int(zones.resting.rounded()))) and maximum (\(Int(zones.maximum.rounded()))\(zones.isMaximumEstimated ? ", estimated from your age" : "")).")
                }
            } else {
                Section { Text("Add your date of birth or a maximum heart rate, and a resting heart rate, to see your zones.").foregroundStyle(Palette.textSecondary) }
            }
        }
    }
}

struct HealthSettingsView: View {
    @Environment(HealthController.self) private var health
    @Environment(Preferences.self) private var preferences
    @Environment(\.openURL) private var openURL
    @State private var exportDenied = false

    var body: some View {
        PulseForm {
            switch health.status {
            case .unavailable:
                Section { Text(preferences.isDemo ? "The demo never touches Apple Health." : "Apple Health is not available on this device.").foregroundStyle(Palette.textSecondary) }
            case .off, .failed:
                Section {
                    if case .failed(let message) = health.status { Text(message).foregroundStyle(Palette.caution) }
                    Button("Connect Apple Health") { Task { await health.connect() } }.accessibilityIdentifier("health.connect")
                } footer: {
                    Text("Pulse reads the kinds of data you allow and keeps a copy on this iPhone, so it can calculate trends. You can allow only some of them.")
                }
            case .syncing, .idle:
                Section {
                    LabeledContent("Status", value: status)
                    if let last = health.lastSync { LabeledContent("Last update", value: last.formatted(.relative(presentation: .named))) }
                    if let message = health.emptyMessage { Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary) }
                    Button("Update now") { Task { await health.sync() } }.disabled(health.status != .idle)
                } footer: {
                    Text("Apple Health does not tell apps whether reading was allowed. If something is missing here, check Pulse under Apps in the Health app.")
                }
                if health.canAskForMore {
                    Section {
                        Button("Choose what to add") { Task { await health.askForMore() } }.accessibilityIdentifier("health.askForMore")
                    } header: { Text("New in this version") } footer: {
                        Text("Pulse can now read more about your workouts, such as cycling power, swimming strokes and downhill distance. Apple Health asks you which of them to allow.")
                    }
                }
                Section {
                    Toggle("Save workouts to Apple Health", isOn: Binding { preferences.exportsWorkouts } set: { isOn in
                        if isOn { Task { exportDenied = await !health.enableExport() } } else { health.disableExport() }
                    })
                } footer: {
                    if let error = health.exportError { Text(error).foregroundStyle(Palette.caution) }
                    Text(exportDenied ? "Saving was not allowed. You can change it for Pulse in the Health app." : "Only workouts you record in Pulse are written. Imported and demo workouts never are.")
                }
                Section {
                    Button("Stop using Apple Health", role: .destructive) { Task { await health.disconnect() } }
                } footer: { Text("Data already imported stays in Pulse until you delete it.") }
            }
        }
        .navigationTitle("Apple Health").navigationBarTitleDisplayMode(.inline)
    }

    private var status: String {
        if case .syncing(let progress) = health.status { return progress.map { "Importing, \(Int($0 * 100))%" } ?? "Importing" }
        return "Up to date"
    }
}

struct SourceSettingsView: View {
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @State private var lastDates: [SourceID: Date] = [:]
    @State private var failed = false

    private static let kinds: [(QuantityKind, String)] = [
        (.heartRate, "Heart rate"), (.restingHeartRate, "Resting heart rate"), (.hrvRMSSD, "HRV (RMSSD)"), (.hrvSDNN, "HRV (SDNN)"),
        (.respiratoryRate, "Respiratory rate"), (.oxygenSaturation, "Blood oxygen"), (.wristTemperature, "Wrist temperature"), (.bodyMass, "Weight"),
    ]

    private var sources: [DataSource] {
        history.sources.values.filter { $0.kind != .derived }.sorted { ($0.kind.title, $0.name) < ($1.kind.title, $1.name) }
    }

    var body: some View {
        PulseForm {
            Section {
                if sources.isEmpty { Text("No source has recorded anything yet.").foregroundStyle(Palette.textSecondary) }
                ForEach(sources) { source in
                    Toggle(isOn: enabled(source.id)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(source.name)
                            Text(detail(source)).font(.footnote).foregroundStyle(Palette.textSecondary)
                        }
                    }
                }
            } header: { Text("Sources") } footer: {
                Text("Turn off a source to ignore its data in every calculation. Nothing is deleted.")
            }
            Section {
                Toggle("Estimate sleep from heart rate", isOn: enabled(.estimatedSleep)).accessibilityIdentifier("sources.estimateSleep")
            } footer: {
                Text("For nights that no source recorded as sleep. It needs a sensor that measures heart rate all night, and gives no sleep stages.")
            }
            Section {
                NavigationLink { PriorityEditor(title: "Sleep", kind: nil) } label: { LabeledContent("Sleep", value: preferred(nil)) }
                ForEach(Self.kinds, id: \.0) { kind, title in
                    NavigationLink { PriorityEditor(title: title, kind: kind) } label: {
                        LabeledContent(title, value: preferred(kind))
                    }
                }
            } header: { Text("Preferred source") } footer: {
                Text("When several sources measured the same moment, Pulse uses the first one in the list and never mixes or adds them. Steps and active energy come from Apple Health as one total, which already counts everything once.")
            }
        }
        .navigationTitle("Sources and priority").navigationBarTitleDisplayMode(.inline)
        .task(id: history.revision) { lastDates = (try? await services?.database.lastSampleDates()) ?? [:] }
        .alert("Could not save", isPresented: $failed) { Button("OK") {} }
    }

    private func preferred(_ kind: QuantityKind?) -> String { history.priority.preferred(for: kind)?.first?.title ?? "Automatic" }

    private func detail(_ source: DataSource) -> String {
        let last = lastDates[source.id].map { "last data \($0.formatted(.relative(presentation: .named)))" } ?? "no recent readings"
        return source.kind.title == source.name ? last.prefix(1).uppercased() + last.dropFirst() : "\(source.kind.title), \(last)"
    }

    private func enabled(_ id: SourceID) -> Binding<Bool> {
        Binding { !history.priority.disabled.contains(id) } set: { isOn in
            var priority = history.priority
            if isOn { priority.disabled.remove(id) } else { priority.disabled.insert(id) }
            Task { do { try await history.save(priority: priority) } catch { failed = true } }
        }
    }
}

/// Order of source kinds for one measurement. `kind` nil edits sleep.
private struct PriorityEditor: View {
    let title: String
    let kind: QuantityKind?
    @Environment(HistoryStore.self) private var history
    @State private var order: [SourceKind] = []
    @State private var failed = false

    private var isCustom: Bool { history.priority.preferred(for: kind) != nil }

    var body: some View {
        List {
            Section {
                ForEach(order, id: \.self) { Text($0.title) }
                    .onMove { from, to in
                        order.move(fromOffsets: from, toOffset: to)
                        save(order)
                    }
            } footer: {
                Text(kind == nil && !isCustom ? "Automatic prefers the source that measured sleep stages. Drag to set your own order."
                     : "The first source that has data is used. Drag to change the order.")
            }
            .listRowBackground(Palette.surface)
            if isCustom { Section { Button("Use the automatic order") { save(nil) } }.listRowBackground(Palette.surface) }
        }
        .environment(\.editMode, .constant(.active))
        .scrollContentBackground(.hidden).screenBackground()
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .alert("Could not save", isPresented: $failed) { Button("OK") {} }
    }

    private func load() {
        // Only what can matter here: kinds that have recorded something, and those already placed.
        let used = Set(history.sources.values.map(\.kind)).union(history.priority.preferred(for: kind) ?? []).union([.manual])
        order = history.priority.order(for: kind).filter { used.contains($0) && $0 != .derived && $0 != .simulated }
    }

    private func save(_ value: [SourceKind]?) {
        var priority = history.priority
        if let kind { priority.overrides[kind] = value } else { priority.sleepOrder = value }
        Task {
            do { try await history.save(priority: priority) } catch { failed = true }
            load()
        }
    }
}

struct DataSettingsView: View {
    private enum Job: Equatable { case json, csv, backup, restore, trim }

    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @State private var job: Job?
    @State private var shared: SharedFile?
    @State private var picksBackup = false
    @State private var restoreURL: URL?
    @State private var message: (title: String, text: String)?
    @State private var usage: Int64?

    var body: some View {
        PulseForm {
            Section {
                row("Export as JSON", .json) { try await export(.json) }
                row("Export as CSV", .csv) { try await export(.csv) }
            } header: { Text("Export") } footer: { Text("Everything Pulse has stored, in open formats. The files are not encrypted, so share them with care.") }
            if services?.isDemo != true {
                Section {
                    row("Create a backup", .backup) { try await export(.backup) }
                    Button { picksBackup = true } label: { label("Restore a backup", .restore) }.disabled(job != nil)
                } header: { Text("Backup") } footer: { Text("A backup restores Pulse exactly, for example on a new iPhone. Restoring replaces everything that is here now.") }
                Section {
                    Picker("Keep detailed readings", selection: Binding { preferences.rawRetentionDays ?? 0 } set: { days in
                        preferences.rawRetentionDays = days == 0 ? nil : days
                        run(.trim) { try await services?.trim(olderThan: preferences.rawRetentionDays) }
                    }) {
                        Text("Forever").tag(0)
                        Text("2 years").tag(730)
                        Text("1 year").tag(365)
                        Text("90 days").tag(90)
                    }
                    if let usage { LabeledContent("Storage used", value: usage.formatted(.byteCount(style: .file))) }
                } header: { Text("Storage") } footer: {
                    Text("Older second-by-second heart rate and heartbeat intervals are removed. Minute averages, nightly values, workouts and scores stay.")
                }
            }
        }
        .navigationTitle("Export and backup").navigationBarTitleDisplayMode(.inline)
        .task(id: job) { usage = try? await services?.database.storageUsage() }
        .sheet(item: $shared, onDismiss: Self.clearTemporaryFiles) { ShareSheet(url: $0.url) }
        .fileImporter(isPresented: $picksBackup, allowedContentTypes: [.pulseBackup, .database, .data]) { result in
            if case .success(let url) = result { restoreURL = url }
        }
        .confirmationDialog("Replace all data with this backup?", isPresented: Binding { restoreURL != nil } set: { if !$0 { restoreURL = nil } },
                            titleVisibility: .visible, presenting: restoreURL) { url in
            Button("Replace my data", role: .destructive) { run(.restore) { try await restore(url) } }
        } message: { _ in Text("What is in Pulse now will be lost.") }
        .alert(message?.title ?? "", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) { Button("OK") {} } message: { Text(message?.text ?? "") }
    }

    private func row(_ title: String, _ kind: Job, action: @escaping () async throws -> Void) -> some View {
        Button { run(kind, action) } label: { label(title, kind) }.disabled(job != nil)
    }

    private func label(_ title: String, _ kind: Job) -> some View {
        HStack {
            Text(title)
            Spacer()
            if job == kind { ProgressView() }
        }
    }

    private func run(_ kind: Job, _ action: @escaping () async throws -> Void) {
        job = kind
        Task {
            defer { job = nil }
            do { try await action() } catch is CancellationError {
                // A newer choice, or the app replaced this data.
            } catch StoreError.newerSchema {
                message = ("Backup is newer", "It was made with a newer version of Pulse. Update Pulse, then try again.")
            } catch StoreError.invalidBackup {
                message = ("Not a Pulse backup", "This file is not a complete Pulse backup. Nothing was changed.")
            } catch StoreError.demoBackup {
                message = ("This is demo data", "The backup was made in the demo, so it cannot replace your own data. Nothing was changed.")
            } catch {
                message = ("That did not work", "Nothing was changed. Check that there is enough free storage and try again.")
            }
        }
    }

    private func export(_ kind: Job) async throws {
        guard let database = services?.database else { return }
        Self.clearTemporaryFiles()
        let folder = Self.temporaryFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        let name = "Pulse\(services?.isDemo == true ? " demo" : "") \(history.today)"
        switch kind {
        case .json:
            let url = folder.appending(path: "\(name).json")
            try await database.exportJSON(to: url)
            shared = SharedFile(url: url)
        case .csv:
            let directory = folder.appending(path: name, directoryHint: .isDirectory)
            try await database.exportCSV(to: directory)
            shared = SharedFile(url: try await Self.zip(directory))
        default:
            let url = folder.appending(path: "\(name).pulsebackup")
            try await database.backup(to: url)
            shared = SharedFile(url: url)
        }
    }

    private func restore(_ url: URL) async throws {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        try await model.restore(from: url)
    }

    static var temporaryFolder: URL { URL.temporaryDirectory.appending(path: "export", directoryHint: .isDirectory) }
    static func clearTemporaryFiles() { try? FileManager.default.removeItem(at: temporaryFolder) }

    /// The file coordinator hands out a zipped copy of a directory.
    @concurrent private static func zip(_ directory: URL) async throws -> URL {
        let target = directory.appendingPathExtension("zip")
        var coordinationError: NSError?, copyError: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: directory, options: .forUploading, error: &coordinationError) { url in
            do { try FileManager.default.copyItem(at: url, to: target) } catch { copyError = error }
        }
        if let error = coordinationError ?? copyError { throw error }
        return target
    }
}

private extension UTType { static let pulseBackup = UTType(filenameExtension: "pulsebackup") ?? .data }

private struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
