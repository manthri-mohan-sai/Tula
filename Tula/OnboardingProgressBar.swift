import SwiftUI

/// Continuous progress bar for onboarding. A single track fills
/// smoothly as the user advances through steps. Built on the system
/// `ProgressView` so VoiceOver gets a proper progress element with a
/// "Step X of Y" value for free.
struct OnboardingProgressBar: View {
    let totalSteps: Int
    let currentStep: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ProgressView(value: Double(currentStep + 1), total: Double(max(totalSteps, 1)))
            .progressViewStyle(.linear)
            .tint(Color.tulaBrandFallback)
            .accessibilityLabel("Setup progress")
            .accessibilityValue("Step \(currentStep + 1) of \(totalSteps)")
            .animation(reduceMotion ? nil : AppAnimation.gentle, value: currentStep)
    }
}
