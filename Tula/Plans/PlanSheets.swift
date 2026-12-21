//
//  PlanSheets.swift
//  Tula
//
//  Trial/promo last-day sheet (TrialEnding mockup), the AI consent sheet
//  (App Review 5.1.2(i)) and the "We've updated our Terms" sheet.
//

import SwiftUI

// MARK: - Trial ending

struct TrialEndingSheet: View {
    let ending: GrantEnding
    let onClose: () -> Void

    @State private var showingPaywall = false
    private let counters = AIUsageCounters.load()

    private var hasEnded: Bool { ending.endsAt <= .now }

    private var eyebrow: String {
        if hasEnded {
            return ending.isPromo ? "Your Pro code has ended" : "Your Pro trial has ended"
        }
        return ending.isPromo ? "Last day of your Pro code" : "Last day of your trial"
    }

    private struct Stat: Identifiable {
        let value: Int
        let label: String
        var id: String { label }
    }

    private var stats: [Stat] {
        [
            Stat(value: counters.expensesFilled, label: "expenses filled"),
            Stat(value: counters.receiptsRead, label: "receipts read"),
        ].filter { $0.value > 0 }
    }

    var body: some View {
        VStack(spacing: Spacing.xl) {
            VStack(spacing: Spacing.sm) {
                Image(systemName: "sparkles")
                    .font(.tula(.title2, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 56, height: 56)
                    .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text(eyebrow.uppercased())
                    .font(.tula(.caption, weight: .semibold))
                    .tracking(0.8)
                    .foregroundStyle(Color.tulaBrandFallback)
                Text(ending.isPromo ? "Your time with Tula Pro" : "14 days with Tula Pro")
                    .font(.tula(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
            }

            if !stats.isEmpty {
                HStack(spacing: Spacing.sm) {
                    ForEach(stats) { stat in
                        VStack(spacing: 2) {
                            Text("\(stat.value)")
                                .font(.tula(.title3, weight: .bold))
                                .monospacedDigit()
                            Text(stat.label)
                                .font(.tula(.caption2))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Spacing.md)
                        .background(Color.tulaBackground,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                        .accessibilityElement(children: .combine)
                    }
                }
            }

            VStack(alignment: .leading, spacing: Spacing.sm) {
                keepRow("checkmark.circle.fill", .green, "Every expense, budget and receipt stays")
                keepRow("checkmark.circle.fill", .green, "Logging, bank alerts and Catch Up stay free")
                keepRow("minus.circle.fill", .secondary, "Tula AI goes back to on-device parsing")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: Spacing.sm) {
                Button {
                    Haptics.tap()
                    showingPaywall = true
                } label: {
                    Text("Keep Pro · \(AppServices.proYearlyPriceLine())")
                        .font(.tula(.body, weight: .semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.tulaBrandFallback,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))

                Button("Continue on Free", action: onClose)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        .fittedSheet()
        .paywallSheet(isPresented: $showingPaywall, highlight: .pro)
    }

    private func keepRow(_ icon: String, _ tint: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.tula(.subheadline))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - AI consent

/// Names the processor and the data sent before the first Tula AI or
/// own-key request. Declining keeps AI on device; it can be changed later
/// in Settings › AI.
struct AIConsentSheet: View {
    let subject: AIConsent.Subject
    let onDecision: (AIConsent.Decision) -> Void

    private var processor: String {
        switch subject {
        case .tulaAI:
            return "Google (Vertex AI) on Tula's behalf"
        case .byok(let provider):
            return "\(provider.companyName) (\(provider.productName)) with your own key"
        }
    }

    private var title: String {
        switch subject {
        case .tulaAI: return "Use Tula AI?"
        case .byok(let provider): return "Send data to \(provider.companyName)?"
        }
    }

    var body: some View {
        VStack(spacing: Spacing.xl) {
            VStack(spacing: Spacing.sm) {
                Image(systemName: "sparkles")
                    .font(.tula(.title2, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 56, height: 56)
                    .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text(title)
                    .font(.tula(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
                Text("To read what you type, say or photograph, Tula sends it to \(processor). It's used only to fill in your expense.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Spacing.sm) {
                bullet("text.bubble", "What you type or dictate to log an expense")
                bullet("doc.text.viewfinder", "Receipt images and their text")
                bullet("tag", "Your category and account names")
                bullet("lock.shield", SensitiveDataCopy.short)
            }
            .padding(Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.tulaBackground,
                        in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))

            VStack(spacing: Spacing.sm) {
                Button {
                    onDecision(.granted)
                } label: {
                    Text("Allow")
                        .font(.tula(.body, weight: .semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.tulaBrandFallback,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))

                Button("Not now — keep AI on this iPhone") {
                    onDecision(.declined)
                }
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)

                Text("You can change this any time in Settings › AI.")
                    .font(.tula(.caption))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        .fittedSheet()
        .interactiveDismissDisabled()
    }

    private func bullet(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.tula(.subheadline))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(text)
                .font(.tula(.subheadline))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Updated terms

struct UpdatedTermsSheet: View {
    let onAcknowledge: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: Spacing.xl) {
            VStack(spacing: Spacing.md) {
                Image(systemName: "doc.text.fill")
                    .font(.tula(.title2, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 56, height: 56)
                    .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text("We've updated our Terms")
                    .font(.tula(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
                Text("Tula now has Plus and Pro plans and Tula AI. Here's what changed and how we handle your data.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 0) {
                legalRow("Terms of Service", systemImage: "doc.plaintext", url: TulaLegal.termsURL)
                Divider().padding(.leading, 52)
                legalRow("Privacy Policy", systemImage: "hand.raised.fill", url: TulaLegal.privacyURL)
            }
            .background(Color.tulaBackground, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))

            VStack(spacing: Spacing.sm) {
                Button(action: onAcknowledge) {
                    Text("Got it")
                        .font(.tula(.body, weight: .semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.tulaBrandFallback,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
                Text("By continuing to use Tula, you agree to the updated terms.")
                    .font(.tula(.caption))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        .fittedSheet()
        .interactiveDismissDisabled()
    }

    private func legalRow(_ title: String, systemImage: String, url: URL) -> some View {
        Button { openURL(url) } label: {
            HStack(spacing: Spacing.md) {
                Image(systemName: systemImage)
                    .font(.tula(.body))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 28)
                Text(title)
                    .font(.tula(.body))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Spacing.lg)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens in your browser")
    }
}

/// Sizes a sheet to its content with an opaque surface. Partial-height sheets on iOS 26
/// default to translucent glass, which lets the screen behind bleed through and muddy the text.
private struct FittedSheet: ViewModifier {
    /// Extra detents, e.g. `.large` for sheets with a text field.
    var extraDetents: Set<PresentationDetent> = []
    @State private var height: CGFloat = 0

    private var detents: Set<PresentationDetent> {
        let fitted: Set<PresentationDetent> = height > 0 ? [.height(height)] : [.medium]
        return fitted.union(extraDetents)
    }

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .presentationDetents(detents)
            .presentationBackground(Color.tulaCardSurface)
            .presentationCornerRadius(CornerRadius.xLarge)
            .presentationDragIndicator(.hidden)
    }
}

extension View {
    func fittedSheet() -> some View { modifier(FittedSheet()) }

    func fittedSheet(adding extraDetents: Set<PresentationDetent>) -> some View {
        modifier(FittedSheet(extraDetents: extraDetents))
    }
}
