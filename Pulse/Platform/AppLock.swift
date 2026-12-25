import LocalAuthentication
import SwiftUI

/// When the app is covered, and when it asks who is there. Has no side effects, so that every path can be tested.
nonisolated struct AppLockState: Equatable {
    var isEnabled: Bool
    private(set) var isUnlocked = false
    private(set) var isActive = false
    /// One question per return. After a refusal the person decides when to try again.
    private var mayAsk = true

    init(isEnabled: Bool) { self.isEnabled = isEnabled }

    /// Covered whenever the app is not in front, so the app switcher shows nothing either.
    var isCovered: Bool { isEnabled && (!isUnlocked || !isActive) }

    /// Returns whether to ask for Face ID, Touch ID or the passcode now.
    mutating func becameActive() -> Bool {
        isActive = true
        guard isEnabled, !isUnlocked, mayAsk else { return false }
        mayAsk = false
        return true
    }

    mutating func resignedActive() { isActive = false }

    mutating func enteredBackground() {
        isActive = false
        isUnlocked = false
        mayAsk = true
    }

    /// Ignores an answer that arrives after the app went to the background: that question belongs to an earlier visit.
    mutating func unlocked() {
        guard !mayAsk else { return }
        isUnlocked = true
    }

    /// Turning the lock on must not lock out the person who just did it.
    mutating func setEnabled(_ enabled: Bool) {
        if enabled, !isEnabled, isActive { isUnlocked = true }
        isEnabled = enabled
    }
}

extension View {
    /// Covers the app whenever it leaves the foreground, and asks for Face ID, Touch ID or the passcode to return.
    func appLock(_ preferences: Preferences) -> some View { modifier(AppLock(preferences: preferences)) }
}

/// Draws the cover in its own window, because sheets and full-screen workouts lie above anything a view can overlay.
@Observable
private final class AppLockController {
    private(set) var state: AppLockState
    private(set) var isAuthenticating = false
    private(set) var message: String?
    @ObservationIgnored private var window: UIWindow?

    init(isEnabled: Bool) { state = AppLockState(isEnabled: isEnabled) }

    func setEnabled(_ isEnabled: Bool) { state.setEnabled(isEnabled) }

    func sceneChanged(to phase: ScenePhase) {
        switch phase {
        case .active: if state.becameActive() { authenticate() }
        case .background:
            state.enteredBackground()
            if state.isEnabled { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        default: state.resignedActive()
        }
    }

    func updateWindow(appearance: Appearance) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        // VoiceOver could otherwise still read what lies behind the cover.
        for other in scene?.windows ?? [] where other !== window { other.accessibilityElementsHidden = state.isCovered }
        guard state.isCovered else {
            window?.isHidden = true
            window = nil
            return
        }
        if window == nil, let scene {
            let cover = UIWindow(windowScene: scene)
            cover.windowLevel = .alert + 1
            cover.rootViewController = UIHostingController(rootView: AppLockCover(lock: self))
            window = cover
        }
        window?.overrideUserInterfaceStyle = switch appearance {
        case .dark: .dark
        case .light: .light
        case .system: .unspecified
        }
        window?.isHidden = false
    }

    func authenticate() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        message = nil
        Task {
            defer { isAuthenticating = false }
            let context = LAContext()
            var problem: NSError?
            // Falls back to the passcode. Without a passcode the phone itself is unprotected, so there is nothing to ask for.
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
                if problem?.code == LAError.passcodeNotSet.rawValue { state.unlocked() } else { message = "Unlocking is not available right now." }
                return
            }
            do {
                if try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your health data") { state.unlocked() }
            } catch {
                message = "Pulse stays locked until you confirm it is you."
            }
        }
    }
}

private struct AppLock: ViewModifier {
    let preferences: Preferences
    @Environment(\.scenePhase) private var scenePhase
    @State private var lock: AppLockController

    init(preferences: Preferences) {
        self.preferences = preferences
        _lock = State(initialValue: AppLockController(isEnabled: preferences.isAppLockEnabled))
    }

    func body(content: Content) -> some View {
        content
            // Hides the first frame, before the window exists.
            .overlay { if lock.state.isCovered { Palette.background.ignoresSafeArea() } }
            .onChange(of: scenePhase, initial: true) { _, phase in lock.sceneChanged(to: phase) }
            .onChange(of: preferences.isAppLockEnabled) { _, isEnabled in lock.setEnabled(isEnabled) }
            .onChange(of: lock.state.isCovered, initial: true) { lock.updateWindow(appearance: preferences.appearance) }
    }
}

private struct AppLockCover: View {
    let lock: AppLockController

    var body: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "lock").font(.largeTitle).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            Text("Pulse is locked").font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            if let message = lock.message {
                Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
            }
            if lock.state.isActive, !lock.isAuthenticating {
                Button("Unlock", action: lock.authenticate).buttonStyle(PrimaryButtonStyle()).fixedSize()
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background.ignoresSafeArea())
        .accessibilityAddTraits(.isModal)
    }
}
