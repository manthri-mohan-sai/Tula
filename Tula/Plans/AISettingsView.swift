//
//  AISettingsView.swift
//  Tula
//
//  Settings › AI per plan (AiSettingsPlans mockup). On-device parsing is
//  always on; Tula AI is on Plus and Pro with per-plan limits; "Use your
//  own key" lives under Advanced for Plus and Pro.
//

import SwiftUI

struct AISettingsView: View {
    @State private var showingPaywall = false
    @State private var paywallPlan: PlanTier = .pro
    @State private var consentSubject: AIConsent.Subject?
    /// Re-reads consent (UserDefaults isn't observable) after a change.
    @State private var consentVersion = 0

    private var store: EntitlementsStore { EntitlementsStore.shared }

    private var tulaAIAccess: PlanAccess { store.access(.tulaAi) }
    private var scanAccess: PlanAccess { store.access(.scanCloud) }
    private var byokAccess: PlanAccess { store.access(.byok) }
    private var usesTulaAI: Bool { tulaAIAccess.isGranted || scanAccess.isGranted }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: Spacing.md) {
                    iconTile("iphone", tint: .gray)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On this iPhone").font(.tula(.body, weight: .medium))
                        Text("Understands bank alerts, typed and spoken entries. Works offline, nothing leaves your phone.")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .accessibilityLabel("Always on")
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Always on")
                    .font(.tula(.subheadline, weight: .medium))
            }

            Section {
                tulaAICard
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            if usesTulaAI && AppServices.shared.isOnlineServicesAvailable {
                Section {
                    let _ = consentVersion
                    Toggle(isOn: Binding(
                        get: { AIConsent.isGranted(.tulaAI) },
                        set: { allowed in
                            if allowed {
                                consentSubject = .tulaAI
                            } else {
                                AIConsent.record(.declined, for: .tulaAI)
                                consentVersion += 1
                            }
                        }
                    )) {
                        Text("Allow Tula AI")
                    }
                    .tint(Color.tulaBrandFallback)
                } footer: {
                    Text("Sends what you type, say or scan to Google (Vertex AI) on Tula's behalf. Off keeps everything on this device.")
                        .font(.tula(.footnote))
                }
            }

            Section {
                if byokAccess.isGranted {
                    NavigationLink {
                        UseYourOwnKeyView()
                    } label: {
                        byokLabel(subtitle: byokSubtitle, locked: false)
                    }
                } else {
                    Button {
                        paywallPlan = .plus
                        showingPaywall = true
                    } label: {
                        byokLabel(subtitle: "Unlimited scans with a Gemini or OpenAI key · Plus and Pro", locked: true)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Unlimited")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("Connect your own Google Gemini or OpenAI key for unlimited receipt scans and AI entries. Your provider bills you directly.")
                    .font(.tula(.footnote))
            }

            Section {
                NavigationLink {
                    AIDataDisclosureView()
                } label: {
                    HStack(spacing: Spacing.md) {
                        iconTile("shield.lefthalf.filled", tint: .green)
                        Text("What's sent to AI")
                    }
                }
            } header: {
                Text("Privacy")
                    .font(.tula(.subheadline, weight: .medium))
            }
        }
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .paywallSheet(isPresented: $showingPaywall, highlight: paywallPlan)
        .sheet(item: $consentSubject) { subject in
            AIConsentSheet(subject: subject) { decision in
                AIConsent.record(decision, for: subject)
                consentSubject = nil
                consentVersion += 1
            }
        }
    }

    // MARK: Tula AI card

    @ViewBuilder
    private var tulaAICard: some View {
        if tulaAIAccess.isGranted || scanAccess.isGranted {
            usageCard
        } else {
            freeCard
        }
    }

    private var usageCard: some View {
        let current = store.current
        return Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    iconTile("sparkles", tint: Color.tulaBrandFallback)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tula AI").font(.tula(.headline))
                        Text("Receipts, typed and spoken entries")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PlanPill(text: current.plan.displayName.uppercased(), prominent: true)
                }
                usageRow("Receipt scans", AILimitCopy.scansLine(current))
                usageRow("AI entries", AILimitCopy.entriesLine(current))
                if let fairUse = AILimitCopy.fairUseLine(current) {
                    ProgressView(value: Double(current.usage.fairUsePct), total: 100)
                        .tint(current.usage.fairUsePct >= 90 ? .orange : Color.tulaBrandFallback)
                    Text(fairUse)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                Text("When a limit is reached, rules parsing keeps working and your own key, if you add one, takes over.")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func usageRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.tula(.subheadline, weight: .medium))
            Text(value)
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var freeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    iconTile("sparkles", tint: Color.tulaBrandFallback)
                    Text("Tula AI").font(.tula(.headline))
                    Spacer()
                    LockedPlanPill(plan: .plus)
                }
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("YOU TYPE")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("chai 40 and auto 120 yesterday")
                        .font(.tula(.subheadline).monospaced())
                    Text("TULA AI LOGS")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, Spacing.xs)
                    Text("Chai · Food · ₹40 · Yesterday")
                        .font(.tula(.subheadline))
                    Text("Auto · Transport · ₹120 · Yesterday")
                        .font(.tula(.subheadline))
                }
                .padding(Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                        .fill(Color.tulaBackground)
                )
                Text("Understands messy sentences and itemises receipts.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                Button {
                    paywallPlan = .plus
                    showingPaywall = true
                } label: {
                    Text("See plans")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.tulaBrandFallback,
                                    in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
            }
        }
    }

    private func upsellCard(title: String, subtitle: String, footnote: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    iconTile("sparkles", tint: Color.tulaBrandFallback)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.tula(.headline))
                        Text(subtitle)
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("See Pro") {
                        paywallPlan = .pro
                        showingPaywall = true
                    }
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                }
                Text(footnote)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    // MARK: Helpers

    private var byokSubtitle: String {
        let selected: ByokProvider = AIProviderStorage.selected == .openAI ? .openAI : .gemini
        if ByokKeyStore.hasKey(selected) { return "Connected · \(selected.companyName) \(selected.productName)" }
        if let other = ByokProvider.allCases.first(where: ByokKeyStore.hasKey) { return "Connected · \(other.companyName) \(other.productName)" }
        return "Not connected"
    }

    private func byokLabel(subtitle: String, locked: Bool) -> some View {
        HStack(spacing: Spacing.md) {
            iconTile("key.fill", tint: .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your own AI key").foregroundStyle(.primary)
                Text(subtitle)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if locked {
                LockedPlanPill(plan: .plus)
            }
        }
        .contentShape(Rectangle())
    }

    private func iconTile(_ systemName: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tint)
                .frame(width: 28, height: 28)
            Image(systemName: systemName)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }
}

/// "What's sent to AI" — plain-language disclosure.
struct AIDataDisclosureView: View {
    var body: some View {
        List {
            Section("On this device") {
                Text("Rule-based parsing, voice transcription and receipt OCR run on your iPhone. Nothing leaves it.")
            }
            Section("Tula AI (Plus and Pro)") {
                Text("What you type or dictate to log an expense, receipt images, and your category, account and frequent merchant names go to Google (Vertex AI), which processes them on Tula's behalf. Your other expenses are not sent.")
            }
            Section("Your own key") {
                Text("The same data goes directly from your iPhone to the provider you chose (Google Gemini or OpenAI) under your own account with them.")
            }
            Section("Never sent") {
                Text("Private items, your balances, other expenses, contacts or your Tula ID.")
            }
            Section {
                SensitiveDataNotice()
            }
        }
        .navigationTitle("What's sent to AI")
        .navigationBarTitleDisplayMode(.inline)
    }
}
