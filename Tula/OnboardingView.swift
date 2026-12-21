import SwiftUI
import SwiftData
import UserNotifications

/// First run. Three intro scenes built around Tula's balance scale, then six
/// short setup steps under one header (back, progress beads, Skip). The first
/// real expense is logged during setup, permissions are asked next to a
/// preview of what they give, and the step survives the app being closed.
/// Finishing sets `onboardingComplete`.
struct OnboardingView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"
    @AppStorage("onboardingComplete") private var onboardingComplete: Bool = false
    /// Where setup was left; -1 while the intro plays.
    @AppStorage("onboarding.step") private var savedStep: Int = -1

    @Query(sort: \Account.sortOrder) private var accounts: [Account]

    @State private var scene = 0
    @State private var step: Step = .money
    @State private var inIntro = true
    @State private var forward = true
    @State private var budget: Double = 0
    @State private var firstExpense: String?
    @State private var lockOn = false
    @State private var notificationsOn = false
    @State private var finishing = false
    /// Opened again from Settings: closes itself instead of flipping the flag.
    @State private var isReplay = false

    enum Step: Int, CaseIterable {
        case money, firstSpend, budget, bankAlerts, nudges, keepItYours

        /// Accounts are needed to log anything; everything else can wait.
        var skippable: Bool { self != .money }
    }

    var body: some View {
        ZStack {
            OnboardingBackdrop()
            if finishing {
                OnboardingFinish(accounts: accounts.count, budget: budget, currencyCode: currencyCode,
                                 firstExpense: firstExpense, onOpen: complete)
                    .transition(.opacity)
            } else if inIntro {
                OnboardingIntro(scene: $scene, onStart: startSetup)
                    .transition(.opacity)
            } else {
                setup.transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.gentle, value: inIntro)
        .animation(reduceMotion ? nil : AppAnimation.gentle, value: finishing)
        .interactiveDismissDisabled()
        .onAppear {
            isReplay = onboardingComplete
            if !isReplay, savedStep >= 0, let resumed = Step(rawValue: savedStep) {
                step = resumed
                inIntro = false
            }
        }
    }

    // MARK: Setup

    private var setup: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                stepView(step)
                    .id(step)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: Spacing.md) {
            Button {
                Haptics.tap()
                back()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.tula(.body).weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back")

            OnboardingBeads(count: Step.allCases.count, index: step.rawValue)
                .frame(maxWidth: .infinity)

            Button("Skip") {
                Haptics.tap()
                advance()
            }
            .font(.tula(.subheadline).weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: 44, height: 44)
            .opacity(step.skippable ? 1 : 0)
            .disabled(!step.skippable)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.top, Spacing.xs)
    }

    @ViewBuilder
    private func stepView(_ step: Step) -> some View {
        switch step {
        case .money:
            MoneyStep(currencyCode: $currencyCode, onContinue: advance)
        case .firstSpend:
            FirstSpendStep(onSaved: { label in firstExpense = label; advance() }, onSkip: advance)
        case .budget:
            BudgetStep(amount: $budget, currencyCode: currencyCode, onContinue: advance)
        case .bankAlerts:
            BankAlertsStep(currencyCode: currencyCode, onContinue: advance)
        case .nudges:
            NudgesStep(currencyCode: currencyCode, granted: $notificationsOn, onContinue: advance)
        case .keepItYours:
            KeepItYoursStep(lockOn: $lockOn, onContinue: advance)
        }
    }

    // MARK: Navigation

    private func startSetup() {
        Haptics.tap()
        inIntro = false
        savedStep = step.rawValue
    }

    private func advance() {
        forward = true
        if let next = Step(rawValue: step.rawValue + 1) {
            withAnimation(reduceMotion ? nil : AppAnimation.gentle) { step = next }
            savedStep = next.rawValue
        } else {
            Haptics.success()
            finishing = true
        }
    }

    private func back() {
        forward = false
        if let previous = Step(rawValue: step.rawValue - 1) {
            withAnimation(reduceMotion ? nil : AppAnimation.gentle) { step = previous }
            savedStep = previous.rawValue
        } else {
            scene = OnboardingIntro.sceneCount - 1
            inIntro = true
            savedStep = -1
        }
    }

    private func complete() {
        if budget > 0 {
            context.insert(Budget(amount: budget, category: nil, period: .monthly))
            context.safeSave()
        }
        if lockOn { PrivacySettings.lockMode = .device }
        TulaLegal.recordAcceptance()
        savedStep = -1
        if isReplay {
            dismiss()
        } else {
            // First run: flipping the flag closes the cover; dismiss() would fight its binding.
            onboardingComplete = true
        }
    }
}

// MARK: - Shared pieces

/// A headline with one accented word, marked `*like this*`.
struct AccentHeadline: View {
    let text: String
    var alignment: TextAlignment = .leading

    var body: some View {
        Self.render(text)
            .font(.tulaSystem(.largeTitle, design: .serif, weight: .bold))
            .multilineTextAlignment(alignment)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    static func render(_ text: String) -> Text {
        text.split(separator: "*", omittingEmptySubsequences: false).enumerated().reduce(Text("")) { result, part in
            let piece = Text(String(part.element))
            return result + (part.offset.isMultiple(of: 2) ? piece : piece.foregroundStyle(Color.tulaBrandFallback).italic())
        }
    }
}

/// Progress without numbers: one capsule per step; the current one stretches.
struct OnboardingBeads: View {
    let count: Int
    let index: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i <= index ? Color.tulaBrandFallback : Color.secondary.opacity(0.22))
                    .frame(width: i == index ? 26 : 8, height: 8)
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.72), value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(index + 1) of \(count)")
    }
}

/// A soft warm wash behind every screen.
struct OnboardingBackdrop: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
            RadialGradient(colors: [Color.tulaBrandFallback.opacity(0.16), .clear],
                           center: .topTrailing, startRadius: 20, endRadius: 520)
            RadialGradient(colors: [Color.tulaBrandFallback.opacity(0.08), .clear],
                           center: .bottomLeading, startRadius: 10, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

/// Title, lead and content with a primary button pinned at the bottom.
struct StepScaffold<Content: View>: View {
    let title: String
    let lead: String
    var primary: String = "Continue"
    var primaryEnabled = true
    var secondary: String?
    let onPrimary: () -> Void
    var onSecondary: (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    AccentHeadline(text: title)
                    Text(lead)
                        .font(.tula(.body))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Spacing.lg)
                content
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.xl)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: Spacing.sm) {
                OnboardingPrimaryButton(title: primary, enabled: primaryEnabled, action: onPrimary)
                if let secondary, let onSecondary {
                    Button(secondary, action: onSecondary)
                        .font(.tula(.subheadline).weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 36)
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.md)
        }
    }
}

struct OnboardingPrimaryButton: View {
    let title: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(.tula(.headline))
                .foregroundStyle(Color.onBrand)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(enabled ? Color.tulaBrandFallback : Color.secondary.opacity(0.3),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .disabled(!enabled)
    }
}
