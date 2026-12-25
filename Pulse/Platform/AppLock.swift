import LocalAuthentication
import SwiftUI

extension View {
    /// Covers the app whenever it leaves the foreground, and asks for Face ID, Touch ID or the passcode to return.
    func appLock(isEnabled: Bool) -> some View { modifier(AppLock(isEnabled: isEnabled)) }
}

private struct AppLock: ViewModifier {
    let isEnabled: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var isUnlocked = false
    @State private var isAuthenticating = false
    @State private var message: String?

    private var isCovered: Bool { isEnabled && (!isUnlocked || scenePhase != .active) }

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(isCovered)
            .overlay { if isCovered { cover } }
            .onChange(of: scenePhase, initial: true) { _, phase in
                switch phase {
                case .active: if isEnabled, !isUnlocked { authenticate() }
                case .background: isUnlocked = false
                default: break
                }
            }
            .onChange(of: isEnabled) { _, enabled in
                // Turning the lock on must not lock out the person who just did it.
                if enabled, scenePhase == .active { isUnlocked = true }
            }
    }

    private var cover: some View {
        VStack(spacing: Space.l) {
            Image(systemName: "lock").font(.largeTitle).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            Text("Pulse is locked").font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            if let message {
                Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
            }
            if scenePhase == .active, !isAuthenticating {
                Button("Unlock", action: authenticate).buttonStyle(PrimaryButtonStyle()).fixedSize()
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background.ignoresSafeArea())
    }

    private func authenticate() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        message = nil
        Task {
            defer { isAuthenticating = false }
            let context = LAContext()
            var problem: NSError?
            // Falls back to the passcode. Without a passcode the phone itself is unprotected, so there is nothing to ask for.
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
                if problem?.code == LAError.passcodeNotSet.rawValue { isUnlocked = true } else { message = "Unlocking is not available right now." }
                return
            }
            do {
                isUnlocked = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock your health data")
            } catch {
                message = "Pulse stays locked until you confirm it is you."
            }
        }
    }
}
