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
                Text(ending.isPromo ? "Your time with Tula Pro" : "14 days with Tula Pro")
                    .font(.tula(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(eyebrow)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if !stats.isEmpty {
                HStack(spacing: Spacing.sm) {
                    ForEach(stats) { stat in
                        VStack(spacing: 2) {
                            Text("\(stat.value)")
                                .font(.tula(.title3, weight: .bold))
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

/// Asks before Tula AI or the user's own key first reads entries, listing what's sent
/// and what never is (the same lists as What's shared). From the key flow it's the last
/// step before the key is saved; elsewhere declining keeps the current choice.
struct AIConsentSheet: View {
    enum Context { case choice, keyFlow }

    let subject: AIConsent.Subject
    var context: Context = .choice
    let onDecision: (AIConsent.Decision) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var title: String {
        switch subject {
        case .tulaAI: return "Use Tula AI?"
        case .byok(let provider): return "Send entries to \(provider.companyName)?"
        }
    }

    private var lead: String {
        switch subject {
        case .tulaAI:
            return "Tula AI sends your entries to Tula's servers, where Google Cloud's Vertex AI processes them to fill in your expenses. Google doesn't use them to train its models. Tula doesn't keep your entries after processing."
        case .byok(let provider):
            return "Your entries go straight from your iPhone to \(provider.keyName) using your API key, not through Tula's servers. " + AISharing.ownKeyTerms(provider)
        }
    }

    private var allowTitle: String {
        switch (subject, context) {
        case (.tulaAI, _): return "Use Tula AI"
        case (.byok, .keyFlow): return "Allow and Save Key"
        case (.byok, .choice): return "Allow"
        }
    }

    private var declineTitle: String { context == .keyFlow ? "Don't Save Key" : "Not Now" }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView { content }
                .presentationDetents([.large])
                .presentationBackground(Color.tulaCardSurface)
                .interactiveDismissDisabled()
        } else {
            content
                .fittedSheet()
                .interactiveDismissDisabled()
        }
    }

    private var content: some View {
        VStack(spacing: Spacing.lg) {
            VStack(spacing: Spacing.sm) {
                Text(title)
                    .font(.tula(.title3, weight: .bold))
                    .multilineTextAlignment(.center)
                Text(lead)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text("For each AI request, here's what is and isn't included")
                    .font(.tula(.footnote, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                card("Included", sent: true, AISharing.included)
                card("Not Included", sent: false, AISharing.notIncluded)
            }

            VStack(spacing: Spacing.xs) {
                Button {
                    onDecision(.granted)
                } label: {
                    Text(allowTitle)
                        .font(.tula(.body, weight: .bold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Capsule().fill(Color.tulaBrandFallback))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))

                Button(declineTitle) {
                    onDecision(.declined)
                }
                .font(.tula(.body, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(maxWidth: .infinity, minHeight: 44)

                Text(footnote)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .tint(Color.tulaBrandFallback)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        .opensLegalPagesInApp()
    }

    /// How to withdraw, and where the privacy policy is.
    private var footnote: AttributedString {
        let lead: String
        switch subject {
        case .tulaAI: lead = "Not now keeps your current choice. You can change this anytime in Settings. "
        case .byok: lead = "Remove your key anytime to stop. "
        }
        var link = AttributedString("Learn\u{00A0}more")
        link.link = TulaLegal.privacyURL
        return AttributedString(lead) + link
    }

    private func card(_ heading: String, sent: Bool, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(heading)
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                    Image(systemName: sent ? "checkmark" : "xmark")
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(sent ? Color.green : Color.red)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(line)
                        .font(.tula(.subheadline))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel((sent ? "Included: " : "Not included: ") + line)
            }
        }
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.tulaBackground, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
    }
}

// MARK: - Updated terms

struct UpdatedTermsSheet: View {
    let onAcknowledge: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(UsageCounter.sharesKey) private var sharesUsage = true

    var body: some View {
        // The largest sizes need more than a screen.
        if typeSize.isAccessibilitySize {
            ScrollView { content }
                .presentationBackground(Color.tulaCardSurface)
                .interactiveDismissDisabled()
        } else {
            content
                .fittedSheet()
                .interactiveDismissDisabled()
        }
    }

    private var content: some View {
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
            }

            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text("We don't track you")
                    .font(.tula(.body, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Tula now counts how often each part of the app is used, like \u{201C}voice: 4 times\u{201D}. Just basic numbers, so we know what to improve. Never what you record, nothing that says it's you, and never for tracking or ads.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                Toggle("Share Usage Counts", isOn: $sharesUsage)
                    .font(.tula(.body))
                    .tint(Color.tulaBrandFallback)
                    .onChange(of: sharesUsage) { UsageCounter.sharingChanged() }
            }
            .padding(Spacing.lg)
            .background(Color.tulaBackground, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))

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
    }

    private func legalRow(_ title: String, systemImage: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: Spacing.md) {
                Image(systemName: systemImage)
                    .font(.tula(.body))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 28)
                Text(title)
                    .font(.tula(.body))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Spacing.lg)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opensLegalPagesInApp()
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
