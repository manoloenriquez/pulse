import PulseCore
import PulseDevices
import SwiftUI

/// Everything about sensors: the current link, what it provides, adding one, and what to do when it does not work.
struct DeviceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LiveMonitor.self) private var live
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(\.openURL) private var openURL
    @State private var hasRecentHealthData = false
    @State private var forgetting: WearableDevice?
    @State private var showsMorningHRV = false
    @State private var error: String?

    private var snapshot: WearableSnapshot { live.snapshot }
    private var current: WearableDevice? { snapshot.device }
    private var others: [WearableDevice] { history.devices.filter { $0.id != current?.id }.sorted { ($0.lastConnectedAt ?? .distantPast) > ($1.lastConnectedAt ?? .distantPast) } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    if let current { currentDevice(current) } else { introduction }
                    troubleshooting
                    if current?.capabilities.contains(.heartbeatIntervals) == true, live.heartRate != nil { morningHRV }
                    scanning
                    if !others.isEmpty { knownDevices }
                    mode
                    if services?.isDemo == true { DemoSensorPicker() }
                    NavigationLink("Set up a wearable, brand by brand") { WearableGuideView() }
                        .font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(alignment: .leading)).accessibilityIdentifier("device.guide")
                    NavigationLink("Connection details for support") { DiagnosticsView() }
                        .font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(alignment: .leading))
                }
                .padding(Space.l).padding(.bottom, Space.xl)
            }
            .screenBackground()
            .navigationTitle("Sensor").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task(id: history.revision) { await checkHealthData() }
            .onDisappear { Task { await live.provider.stopScan() } }
            .sheet(isPresented: $showsMorningHRV) { MorningHRVView() }
            .confirmationDialog("Forget \(forgetting?.name ?? "this sensor")?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } },
                                titleVisibility: .visible, presenting: forgetting) { device in
                Button("Forget, keep its recordings") { forget(device, deletingData: false) }
                Button("Forget and delete its recordings", role: .destructive) { forget(device, deletingData: true) }
            } message: { _ in Text("Pulse stops connecting to it. Deleting recordings also changes past scores that used them.") }
            .alert("Something went wrong", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) { Button("OK") {} } message: { Text(error ?? "") }
        }
    }

    // MARK: - Current sensor

    private func currentDevice(_ device: WearableDevice) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(device.name).font(.title2.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    HStack(spacing: Space.s) {
                        if isBusy { ProgressView().controlSize(.small) }
                        Text(snapshot.statusText).font(.subheadline).foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer(minLength: Space.m)
                if let bpm = live.heartRate { MetricText(value: bpm.rounded().formatted(), unit: "bpm", style: .title) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("device.status")
            if live.heartRate != nil { LiveTrace(readings: live.recent).frame(height: 48) }
            facts(device)
            if device.kind == .appleWatch {
                Text("Your watch sends heart rate while a workout runs in Pulse there.").font(.footnote).foregroundStyle(Palette.textSecondary)
            } else { HStack(spacing: Space.m) {
                if canConnect {
                    PrimaryActionButton("Connect") { Task { await live.provider.connect(to: device.id) } }
                } else if !isBlocked {
                    Button("Disconnect") { Task { await live.provider.disconnect() } }.buttonStyle(SecondaryButtonStyle())
                }
                if services?.isDemo != true {
                    Button("Forget") { forgetting = device }.buttonStyle(SecondaryButtonStyle())
                }
            } }
        }
        .motionAware(value: snapshot.connection)
    }

    private var isBusy: Bool {
        switch snapshot.connection {
        case .connecting, .discoveringServices, .subscribing, .recovering: true
        default: false
        }
    }

    /// Without Bluetooth there is nothing to connect or disconnect. The advice below says what to do.
    private var isBlocked: Bool {
        switch snapshot.connection {
        case .bluetoothOff, .bluetoothUnavailable, .unauthorized: true
        default: false
        }
    }

    private var canConnect: Bool {
        switch snapshot.connection {
        case .idle, .userDisconnected, .disconnected, .unsupported: true
        default: false
        }
    }

    private func facts(_ device: WearableDevice) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let battery = device.batteryPercent {
                fact("Battery", "\(battery)%" + (device.batteryUpdatedAt.map { ", \($0.formatted(.relative(presentation: .named)))" } ?? ""))
            }
            if let last = snapshot.lastMeasurementAt ?? device.lastMeasurementAt, live.heartRate == nil {
                fact("Last reading", last.formatted(.relative(presentation: .named)))
            }
            fact("Provides", provided(device))
            if let firmware = device.firmwareRevision { fact("Firmware", firmware) }
            if let model = [device.manufacturer, device.model].compactMap({ $0 }).nonEmpty?.joined(separator: " ") { fact("Model", model) }
        }
        .card()
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: Space.l)
            Text(value).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.trailing)
        }
        .font(.subheadline).accessibilityElement(children: .combine)
    }

    private func provided(_ device: WearableDevice) -> String {
        let names = DeviceCapability.allCases.filter(device.capabilities.contains).compactMap(\.title)
        guard let first = names.first else { return "Nothing confirmed yet" }
        return ([first.prefix(1).uppercased() + first.dropFirst()] + names.dropFirst()).formatted(.list(type: .and))
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("No sensor connected").font(.title2.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            Text("Pulse works with any sensor that uses the standard Bluetooth heart rate signal: a chest strap, a WHOOP that broadcasts, or a watch in broadcast mode. Rings and Apple Watch reach Pulse in other ways. No account is needed.")
                .font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var morningHRV: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text("Your sensor sends heartbeat intervals, so you can also measure HRV while awake.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary)
            Button("Measure morning HRV") { showsMorningHRV = true }.font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(alignment: .leading))
        }
    }

    // MARK: - Finding sensors

    private var scanning: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader(current == nil ? "Nearby sensors" : "Add another sensor",
                          subtitle: snapshot.isScanning ? "Put the sensor on. Many send nothing until they are worn." : nil)
            if snapshot.isScanning {
                ForEach(live.discovered) { found in
                    Button {
                        Task { await live.provider.stopScan(); await live.provider.connect(to: found.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(found.name).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                                Text(found.isConnectedToPhone ? "Already connected to this iPhone" : signal(found.signalStrength))
                                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                            }
                            Spacer()
                            Text("Connect").font(.subheadline.weight(.medium)).foregroundStyle(Palette.recovery)
                        }
                        .frame(minHeight: 52).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("device.found")
                }
                HStack(spacing: Space.m) {
                    ProgressView()
                    Text(live.discovered.isEmpty ? "Searching" : "Still searching").font(.subheadline).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    Button("Stop") { Task { await live.provider.stopScan() } }.font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(alignment: .leading))
                }
            } else {
                if current == nil {
                    PrimaryActionButton("Search for sensors") { Task { await live.provider.startScan() } }.accessibilityIdentifier("device.scan")
                } else {
                    Button("Search for sensors") { Task { await live.provider.startScan() } }.buttonStyle(SecondaryButtonStyle())
                        .accessibilityIdentifier("device.scan")
                }
                if current != nil {
                    Text("Pulse records from one sensor at a time. Connecting another one switches to it.").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .motionAware(value: snapshot.isScanning)
        .motionAware(value: live.discovered.count)
    }

    private func signal(_ strength: Int?) -> String {
        guard let strength else { return "Nearby" }
        return strength > -65 ? "Strong signal" : strength > -80 ? "Good signal" : "Weak signal"
    }

    private var knownDevices: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("Used before")
            ForEach(others) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(device.lastConnectedAt.map { "Last connected \($0.formatted(.relative(presentation: .named)))" } ?? "Not connected yet")
                            .font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Menu {
                        Button("Connect") { Task { await live.provider.connect(to: device.id) } }
                        Button("Forget", role: .destructive) { forgetting = device }
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect) }
                        .accessibilityLabel("Options for \(device.name)")
                }
                .frame(minHeight: 52)
            }
        }
    }

    // MARK: - Help

    @ViewBuilder private var troubleshooting: some View {
        let steps = Troubleshooter.advice(for: snapshot)
        if !steps.isEmpty, current != nil || snapshot.connection != .idle, !snapshot.isScanning {
            VStack(alignment: .leading, spacing: Space.l) {
                SectionHeader(steps.count == 1 ? "What to do" : "Try these in order")
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        if steps.count > 1 {
                            Text("\(index + 1)").font(.metric(.subheadline)).foregroundStyle(Palette.textSecondary).frame(width: 18, alignment: .leading)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                            Text(step.detail).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                            if let action = step.action { button(for: action) }
                        }
                    }
                }
            }
        }
    }

    private func button(for action: TroubleshootingStep.Action) -> some View {
        Button(action.title) {
            switch action {
            case .openSettings: if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            case .reconnect: if let id = current?.id { Task { await live.provider.connect(to: id) } }
            case .scan: Task { await live.provider.startScan() }
            }
        }
        .font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle(alignment: .leading))
    }

    private var mode: some View {
        let status = OperatingModeResolver.resolve(capabilities: current?.capabilities ?? history.devices.first?.capabilities ?? [],
                                                   hasRecentHealthKitData: hasRecentHealthData, isDemo: services?.isDemo == true)
        return DetailSection(title: "What Pulse can do now", subtitle: status.title) {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(status.explanation).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                ForEach(status.works, id: \.self) { line($0, symbol: "checkmark", label: "Available") }
                ForEach(status.limitations, id: \.self) { line($0, symbol: "minus", label: "Not available") }
            }
        }
    }

    private func line(_ text: String, symbol: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: symbol).font(.footnote.weight(.semibold)).foregroundStyle(symbol == "checkmark" ? Palette.recovery : Palette.textSecondary)
                .frame(width: 16).accessibilityLabel(label)
            Text(text).font(.subheadline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func checkHealthData() async {
        guard let services else { return }
        let limit = history.currentDate.addingTimeInterval(-3 * 86_400)
        let dates = (try? await services.database.lastSampleDates()) ?? [:]
        hasRecentHealthData = dates.contains { $0.key.rawValue.hasPrefix("healthkit.") && $0.value > limit }
    }

    private func forget(_ device: WearableDevice, deletingData: Bool) {
        Task {
            do { try await services?.recorder.forget(device.id, deletingData: deletingData) } catch { self.error = "The sensor could not be removed. Try again." }
        }
    }
}

private extension Array { var nonEmpty: Self? { isEmpty ? nil : self } }

private extension TroubleshootingStep.Action {
    var title: String {
        switch self {
        case .openSettings: "Open Settings"
        case .reconnect: "Reconnect"
        case .scan: "Search for sensors"
        }
    }
}

extension DeviceCapability {
    var title: String? {
        switch self {
        case .liveHeartRate: "heart rate"
        case .heartbeatIntervals: "heartbeat intervals"
        case .sensorContact: "skin contact"
        case .energyExpended: "energy"
        case .battery: "battery level"
        case .historicalRecordings: "stored recordings"
        case .deviceInformation: nil
        }
    }
}

/// A report about the Bluetooth link, without identifiers or health values, that the user can read before sharing.
struct DiagnosticsView: View {
    @Environment(LiveMonitor.self) private var live
    @State private var report: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                Text("This describes the Bluetooth connection only. It contains no heart rate values and no names. Nothing is sent unless you share it.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
                if let report {
                    Text(report).font(.footnote.monospaced()).foregroundStyle(Palette.textPrimary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).card()
                } else { LoadingState(title: "Collecting") }
            }
            .padding(Space.l)
        }
        .screenBackground()
        .navigationTitle("Connection details").navigationBarTitleDisplayMode(.inline)
        .toolbar { if let report { ToolbarItem(placement: .primaryAction) { ShareLink(item: report) } } }
        .task { report = await live.provider.diagnostics().text }
    }
}

/// Lets the demo show every situation a real sensor can bring about, without owning one.
private struct DemoSensorPicker: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences

    var body: some View {
        DetailSection(title: "Try another situation") {
            VStack(alignment: .leading, spacing: Space.s) {
                Picker("Simulated sensor", selection: Binding { preferences.demoScenario } set: { choice in Task { await model.setDemoScenario(choice) } }) {
                    ForEach(SimulationScenario.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().tint(Palette.textPrimary).frame(minHeight: 44)
                .accessibilityLabel("Simulated sensor").accessibilityIdentifier("device.scenario")
                Text(preferences.demoScenario.explanation).font(.footnote).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension SimulationScenario {
    var title: String {
        switch self {
        case .steady: "Resting with a good signal"
        case .workout: "During a workout"
        case .heartRateOnly: "Watch without heartbeat intervals"
        case .contactLoss: "Loose strap"
        case .dropouts: "Going out of range"
        case .silent: "WHOOP that sends nothing"
        case .malformedPackets: "Damaged data"
        case .batteryDecline: "Battery running low"
        case .unsupportedDevice: "Not a heart rate sensor"
        case .bluetoothOff: "Bluetooth switched off"
        case .accessDenied: "Bluetooth not allowed"
        }
    }

    var explanation: String {
        switch self {
        case .steady: "Heart rate around 60 with every heartbeat interval."
        case .workout: "Five minutes of warm-up, ten hard minutes, then recovery."
        case .heartRateOnly: "Heart rate works, HRV does not. Many watches broadcast like this."
        case .contactLoss: "Skin contact is lost for 30 seconds every 3 minutes."
        case .dropouts: "The connection breaks after 90 seconds and returns 40 seconds later."
        case .silent: "It connects, then sends no heart rate. A band behaves like this when its broadcast is off."
        case .malformedPackets: "Every tenth packet is damaged and is left out."
        case .batteryDecline: "The battery starts at 24 percent and falls quickly."
        case .unsupportedDevice: "It connects but offers no heart rate."
        case .bluetoothOff: "What you see when Bluetooth is off on your iPhone."
        case .accessDenied: "What you see when Pulse may not use Bluetooth."
        }
    }
}
