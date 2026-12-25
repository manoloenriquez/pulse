import PulseCore
import PulseDevices
import SwiftUI

/// A short setup. Every step after the first can be skipped, and everything can be changed later in Settings.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case welcome, source, profile, goals, sleep, ready }

    @Environment(AppModel.self) private var model
    @Environment(HistoryStore.self) private var history
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = Step.welcome
    @State private var draft: UserProfile?
    @State private var isForward = true
    @State private var failed = false

    private var profile: Binding<UserProfile> { Binding { draft ?? history.profile } set: { draft = $0 } }

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome { header }
            ZStack {
                switch step {
                case .welcome: WelcomeStep(start: { go(.source) }, demo: { Task { await model.setDemo(true) } })
                case .source: SourceStep { go(.profile) }
                case .profile:
                    form("About you", "This makes your heart rate zones and strain fit you. Leave out what you like.") { ProfileFields(profile: profile) }
                case .goals:
                    form("What matters to you", "Decides which suggestions and metrics come first on Today. It never changes your scores.") { GoalFields(profile: profile) }
                case .sleep:
                    form("Your nights", "Pulse uses this to suggest a bedtime.") { SleepGoalFields(profile: profile) }
                case .ready: ReadyStep { Task { await finish() } }
                }
            }
            .id(step)
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .move(edge: isForward ? .trailing : .leading).combined(with: .opacity),
                removal: .move(edge: isForward ? .leading : .trailing).combined(with: .opacity)))
            if [.profile, .goals, .sleep].contains(step) {
                PrimaryActionButton("Continue") { next() }.padding(Space.l).accessibilityIdentifier("onboarding.continue")
            }
        }
        .screenBackground()
        .onAppear {
            guard draft == nil, Locale.current.measurementSystem != .metric else { return }
            var value = history.profile
            value.units = .imperial
            value.weightUnit = .pounds
            draft = value
        }
        .alert("Your profile could not be saved", isPresented: $failed) { Button("OK") {} } message: { Text("You can add it later in Settings.") }
    }

    private var header: some View {
        HStack {
            Button { back() } label: { Image(systemName: "chevron.left").fontWeight(.semibold).frame(width: 44, height: 44).contentShape(.rect) }
                .foregroundStyle(Palette.textPrimary).accessibilityLabel("Back")
            Spacer()
            HStack(spacing: Space.xs) {
                ForEach(Step.allCases.dropFirst(), id: \.self) { item in
                    Capsule().fill(item.rawValue <= step.rawValue ? Palette.recovery : Palette.track).frame(width: 24, height: 4)
                }
            }
            .accessibilityElement().accessibilityLabel("Step \(step.rawValue) of \(Step.allCases.count - 1)")
            Spacer()
            Button("Skip") { next() }.font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
                .opacity(step == .ready ? 0 : 1).disabled(step == .ready)
                .accessibilityIdentifier("onboarding.skip")
        }
        .padding(.horizontal, Space.s)
    }

    private func form(_ title: String, _ text: String, @ViewBuilder content: () -> some View) -> some View {
        PulseForm {
            Section {} header: { StepTitle(title: title, text: text).textCase(nil).listRowInsets(.init()) }
            content()
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func go(_ target: Step) {
        isForward = target.rawValue > step.rawValue
        withAnimation(.settle) { step = target }
    }
    private func next() { if let target = Step(rawValue: step.rawValue + 1) { go(target) } }
    private func back() { if let target = Step(rawValue: step.rawValue - 1) { go(target) } }

    /// Starting set of metrics on Today: the ones that go with the goals, then the usual ones.
    static func pinned(for goals: Set<FitnessGoal>) -> [MetricID] {
        var metrics: [MetricID] = []
        if goals.contains(.sleepBetter) { metrics += [.sleepDuration, .sleepDebt] }
        if goals.contains(.manageStress) { metrics += [.stress] }
        if goals.contains(.buildFitness) { metrics += [.vo2Max] }
        if goals.contains(.buildStrength) { metrics += [.workoutMinutes] }
        return metrics + Preferences.defaultPinned.filter { !metrics.contains($0) }
    }

    private func finish() async {
        if let draft {
            do { try await history.save(profile: draft) } catch { failed = true }
            model.preferences.pinnedMetrics = Self.pinned(for: draft.goals)
        }
        model.finishOnboarding()
    }
}

private struct StepTitle: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(title).font(.largeTitle.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Text(text).font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct WelcomeStep: View {
    let start: () -> Void
    let demo: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                MetricRing(value: 74, color: Palette.recovery, reference: 48...70, lineWidth: 16) {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 52, weight: .medium)).foregroundStyle(Palette.textPrimary)
                }
                .frame(maxWidth: 210).frame(maxWidth: .infinity).padding(.top, Space.section).accessibilityHidden(true)
                StepTitle(title: "Know your normal", text: "Pulse reads your heart, sleep and training against your own usual range, and tells you what that means for today.")
                VStack(alignment: .leading, spacing: Space.l) {
                    point("Private by design", "No account and no server. Your data stays on this iPhone.")
                    point("Open about its numbers", "Every score shows what went into it and how sure it is.")
                    point("Yours for free", "Open source, without a subscription.")
                }
            }
            .padding(Space.xl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Space.s) {
                PrimaryActionButton("Set up Pulse", action: start).accessibilityIdentifier("onboarding.start")
                Button("Look around with demo data", action: demo).font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
                    .accessibilityIdentifier("onboarding.demo")
            }
            .padding(.horizontal, Space.xl).padding(.vertical, Space.m).background(Palette.background)
        }
    }

    private func point(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
            Text(text).font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Permissions are asked for only after the user picks the matching source.
private struct SourceStep: View {
    let next: () -> Void
    @Environment(HealthController.self) private var health
    @Environment(LiveMonitor.self) private var live
    @State private var showsSensor = false
    @State private var showsGuide = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                StepTitle(title: "Where your data comes from", text: "Pick any that apply. You can add more later.")
                VStack(spacing: 0) {
                    if health.status != .unavailable {
                        option("Apple Health", "Sleep, workouts and more from Apple Watch, Garmin, WHOOP, Oura and most other wearables.", state: healthState, id: "health") {
                            Task { await health.connect() }
                        }
                        Divider().overlay(Palette.hairline)
                    }
                    option("Heart rate sensor", "Live over Bluetooth from a chest strap, a WHOOP or a watch that broadcasts.", state: sensorState, id: "sensor") { showsSensor = true }
                    Divider().overlay(Palette.hairline)
                    Button { showsGuide = true } label: { LinkRow(title: "Find your wearable", detail: "What to turn on, brand by brand") }
                        .buttonStyle(RowButtonStyle()).accessibilityIdentifier("onboarding.guide")
                }
                if case .failed(let message) = health.status { Text(message).font(.footnote).foregroundStyle(Palette.caution) }
                Text("No device? Skip this step. The journal, strength training and sleep you enter yourself work without one.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .padding(Space.l)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryActionButton("Continue", action: next).padding(Space.l).background(Palette.background).accessibilityIdentifier("onboarding.continue")
        }
        .sheet(isPresented: $showsSensor) { DeviceView() }
        .sheet(isPresented: $showsGuide) {
            NavigationStack {
                WearableGuideView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsGuide = false } } }
            }
        }
    }

    private func option(_ title: String, _ text: String, state: String?, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
                    Text(text).font(.subheadline).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Text(state ?? "Connect").font(.subheadline.weight(.medium)).foregroundStyle(state == nil ? Palette.recovery : Palette.textSecondary)
            }
            .padding(.vertical, Space.l).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(state != nil).accessibilityIdentifier("onboarding.source.\(id)")
    }

    private var sensorState: String? {
        guard live.snapshot.device != nil else { return nil }
        switch live.snapshot.connection {
        case .receiving: return "Connected"
        case .connecting, .discoveringServices, .subscribing, .connected: return "Connecting"
        default: return nil
        }
    }

    private var healthState: String? {
        switch health.status {
        case .syncing(let progress): progress.map { "\(Int($0 * 100))%" } ?? "Importing"
        case .idle: "Connected"
        default: nil
        }
    }
}

private struct ReadyStep: View {
    let finish: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                StepTitle(title: "The first week", text: "Pulse compares you only with yourself, so it first has to learn what is normal for you.")
                VStack(alignment: .leading, spacing: Space.xl) {
                    phase("Today", "Live heart rate, workouts, journal and sleep you add yourself.")
                    phase("After 7 nights", "Recovery appears. Early scores are marked as less certain.")
                    phase("After 4 weeks", "Your ranges settle, and habits can be compared with how you recover.")
                }
                Text("If Apple Health already holds earlier nights, Pulse uses them and you can start sooner.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
                Text("Pulse is for general wellness. It does not diagnose or treat anything.").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .padding(Space.l)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryActionButton("Open Pulse", action: finish).padding(Space.l).background(Palette.background).accessibilityIdentifier("onboarding.finish")
        }
    }

    private func phase(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
            Text(text).font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
