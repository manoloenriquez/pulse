import PulseCore
import SwiftUI

struct OnboardingView: View { @Environment(AppModel.self) private var model; var body: some View { Button("Continue") { model.finishOnboarding() } } }
