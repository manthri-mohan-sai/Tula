//
//  AISettingsView.swift
//  Tula
//
//  Settings › AI per plan (AiSettingsPlans mockup). On-device parsing is
//  always on; Tula AI is Pro (receipts also on Plus); "Use your own key"
//  lives under Advanced for Plus and Pro.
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
                        Text("On-device parsing").font(.body.weight(.medium))
                        Text("Rules, voice and receipt OCR · always on, works offline")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PlanPill(text: "ACTIVE")
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Smart parsing")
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
                        byokLabel(subtitle: "Gemini or OpenAI key · Plus and Pro", locked: true)
                    }
                    .buttonStyle(.plain)
                }
                NavigationLink {
                    AIDataDisclosureView()
                } label: {
                    HStack(spacing: Spacing.md) {
                        iconTile("shield.lefthalf.filled", tint: .green)
                        Text("What's sent to AI")
                    }
                }
            } header: {
                Text("Advanced")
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
        if tulaAIAccess.isGranted {
            proCard
        } else if scanAccess.isGranted {
            upsellCard(
                title: "Tula AI is in Pro",
                subtitle: "No key needed, smart parsing and receipt itemisation",
                footnote: "\(store.current.usage.scans) of \(store.current.limits.scanPerMonth) receipt scans used this month"
            )
        } else {
            freeCard
        }
    }

    private var proCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    iconTile("sparkles", tint: Color.tulaBrandFallback)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tula AI").font(.headline)
                        Text("Smart parsing and receipts")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    PlanPill(text: "PRO", prominent: true)
                }
                HStack {
                    Text("\(store.current.usage.aiCredits) smart actions this month")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                    Spacer()
                    Text("Fair use")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text("Plenty for normal use. If you ever hit the limit, Tula quietly switches to on-device parsing for the rest of the month.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var freeCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    iconTile("sparkles", tint: Color.tulaBrandFallback)
                    Text("Tula AI").font(.headline)
                    Spacer()
                    LockedPlanPill(plan: .pro)
                }
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("YOU TYPE")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("chai 40 and auto 120 yesterday")
                        .font(.subheadline.monospaced())
                    Text("TULA AI LOGS")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, Spacing.xs)
                    Text("Chai · Food · ₹40 · Yesterday")
                        .font(.subheadline)
                    Text("Auto · Transport · ₹120 · Yesterday")
                        .font(.subheadline)
                }
                .padding(Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                        .fill(Color.tulaBackground)
                )
                Text("Understands messy sentences and itemises receipts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    paywallPlan = .pro
                    showingPaywall = true
                } label: {
                    Text("See Pro")
                        .font(.subheadline.weight(.semibold))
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
                        Text(title).font(.headline)
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("See Pro") {
                        paywallPlan = .pro
                        showingPaywall = true
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                }
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    // MARK: Helpers

    private var byokSubtitle: String {
        let key = CloudAIConfig.loadGemini().apiKey.isEmpty && CloudAIConfig.load().apiKey.isEmpty
            ? "not set" : "set"
        if tulaAIAccess.isGranted {
            return "Optional · overrides Tula AI · key \(key)"
        }
        return "Key \(key) · you pay the provider directly"
    }

    private func byokLabel(subtitle: String, locked: Bool) -> some View {
        HStack(spacing: Spacing.md) {
            iconTile("key.fill", tint: .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Use your own key").foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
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
                .font(.subheadline.weight(.medium))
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
            Section("Tula AI (Pro, and receipts on Plus)") {
                Text("What you type or dictate to log an expense, receipt images and their text, and your category and account names go to Google (Vertex AI), which processes them on Tula's behalf.")
            }
            Section("Your own key") {
                Text("The same data goes directly from your iPhone to the provider you chose (Google Gemini or OpenAI) under your own account with them.")
            }
            Section("Never sent") {
                Text("Your balances, other expenses, contacts or your Tula ID.")
            }
            Section {
                SensitiveDataNotice()
            }
        }
        .navigationTitle("What's sent to AI")
        .navigationBarTitleDisplayMode(.inline)
    }
}
