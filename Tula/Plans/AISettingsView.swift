//
//  AISettingsView.swift
//  Tula
//
//  Settings › AI (variant C): a hero, the plan's usage, the Tula AI controls,
//  then your own key, on-phone reading and What's shared.
//

import SwiftUI

struct AISettingsView: View {
    @State private var showingPaywall = false
    @State private var paywallPlan: PlanTier = .pro
    @State private var consentSubject: AIConsent.Subject?
    /// Re-reads consent and key settings (UserDefaults isn't observable) after a change.
    @State private var version = 0
    @State private var showingShared = false

    private var store: EntitlementsStore { EntitlementsStore.shared }

    private var tulaAIAccess: PlanAccess { store.access(.tulaAi) }
    private var scanAccess: PlanAccess { store.access(.scanCloud) }
    private var byokAccess: PlanAccess { store.access(.byok) }
    private var usesTulaAI: Bool { tulaAIAccess.isGranted || scanAccess.isGranted }

    var body: some View {
        List {
            Section {
                hero
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())

            if usesTulaAI {
                Section {
                    usageCard
                } footer: {
                    Text("Used up? Your own key or this iPhone takes over.").font(.tula(.footnote))
                }
                if AppServices.shared.isOnlineServicesAvailable { tulaAISection }
            } else {
                Section {
                    freeCard
                } footer: {
                    Text("Without a plan, this iPhone still reads your entries.").font(.tula(.footnote))
                }
            }

            Section {
                ownKeyRow
                onPhoneRow
                NavigationLink {
                    AIDataDisclosureView()
                } label: {
                    rowLabel("What's shared", icon: "shield.lefthalf.filled", tint: .green)
                }
            } footer: {
                Text("On this iPhone, nothing leaves your phone.").font(.tula(.footnote))
            }
        }
        .navigationTitle("AI")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingShared) { AIDataDisclosureView() }
        .paywallSheet(isPresented: $showingPaywall, highlight: paywallPlan)
        .sheet(item: $consentSubject) { subject in
            AIConsentSheet(subject: subject) { decision in
                AIConsent.record(decision, for: subject)
                consentSubject = nil
                version += 1
            }
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: Spacing.sm) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: [Color.tulaBrandFallback.opacity(0.85), Color.tulaBrandFallback],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 56, height: 56)
                Image(systemName: "sparkles")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
            Text("Tula AI")
                .font(.tula(.title2, weight: .bold))
            Text("Log a spend the way you'd say it. Tula reads it and fills in the rest.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            // A button, not a NavigationLink: a link inside a list row takes over the whole row.
            Button("Learn more…") { showingShared = true }
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
    }

    // MARK: Usage

    private var usageCard: some View {
        let e = store.current
        return VStack(alignment: .leading, spacing: Spacing.md) {
            HStack {
                Text(e.plan.displayName).font(.tula(.subheadline, weight: .semibold))
                Spacer()
                Text("Resets \(Self.resetDay)")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
            meter("Entries", used: e.usage.aiCredits, cap: e.limits.aiCreditsPerMonth)
            meter("Receipt scans", used: e.usage.scans, cap: e.limits.scanPerMonth)
            if let today = Self.todayLine(e) {
                Text(today)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if let fairUse = AILimitCopy.fairUseLine(e) {
                ProgressView(value: Double(e.usage.fairUsePct), total: 100)
                    .tint(Self.meterColor(Double(e.usage.fairUsePct) / 100))
                Text(fairUse)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Spacing.xs)
    }

    /// iCloud-style legend row: a dot, the name, "12 of 40", and a thin bar. No bar without a monthly cap.
    private func meter(_ title: String, used: Int, cap: Int) -> some View {
        let fraction = cap > 0 ? min(Double(used) / Double(cap), 1) : 0
        let color = Self.meterColor(fraction)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Spacing.sm) {
                Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(title).font(.tula(.subheadline))
                Spacer()
                Text(cap > 0 ? "\(used) of \(cap)" : "\(used) this month")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if cap > 0 {
                ProgressView(value: fraction).tint(color)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private static func meterColor(_ fraction: Double) -> Color {
        if fraction >= 1 { return .red }
        if fraction >= 0.8 { return .orange }
        return Color.tulaBrandFallback
    }

    private static func todayLine(_ e: Entitlements) -> String? {
        var parts: [String] = []
        if e.limits.aiPerDay > 0 { parts.append("\(e.usage.today.aiCredits) of \(e.limits.aiPerDay) entries") }
        if e.limits.scanPerDay > 0 { parts.append("\(e.usage.today.scans) of \(e.limits.scanPerDay) scans") }
        return parts.isEmpty ? nil : "Today: " + parts.joined(separator: " · ")
    }

    /// Limits reset on the 1st of each month.
    private static var resetDay: String {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .month, for: .now)?.end ?? .now
        return start.formatted(.dateTime.day().month(.abbreviated))
    }

    // MARK: Tula AI controls

    private var tulaAISection: some View {
        Section {
            let _ = version
            Toggle(isOn: Binding(
                get: { AIConsent.isGranted(.tulaAI) },
                set: { allowed in
                    if allowed {
                        consentSubject = .tulaAI
                    } else {
                        AIConsent.record(.declined, for: .tulaAI)
                        version += 1
                    }
                }
            )) {
                rowLabel("Tula AI", icon: "sparkles", tint: Color.tulaBrandFallback,
                         subtitle: "Reads entries and receipts on Google's servers.")
            }
            .tint(Color.tulaBrandFallback)
            if tulaAIAccess.isGranted && hasOwnKey {
                Toggle(isOn: Binding(
                    get: { _ = version; return ByokPreferences.overridesTulaAI },
                    set: { ByokPreferences.overridesTulaAI = $0; version += 1 }
                )) {
                    rowLabel("Use my key first", icon: "key.fill", tint: .orange,
                             subtitle: "Your key reads entries before Tula AI.")
                }
                .tint(Color.tulaBrandFallback)
            }
            Button("Review what you agreed to…") { consentSubject = .tulaAI }
                .buttonStyle(.borderless)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
        } footer: {
            Text("Turn Tula AI off to stop sending right away.").font(.tula(.footnote))
        }
    }

    // MARK: Free

    private var freeCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("You type")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("chai 40 and auto 120 yesterday")
                    .font(.tula(.subheadline))
                Text("Tula AI logs")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, Spacing.xs)
                Text("Chai · Food · ₹40 · Yesterday").font(.tula(.subheadline))
                Text("Auto · Transport · ₹120 · Yesterday").font(.tula(.subheadline))
            }
            .padding(Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous).fill(Color.tulaBackground))
            Text("Tula AI comes with Plus and Pro.")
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
        .padding(.vertical, Spacing.xs)
    }

    // MARK: Rows

    @ViewBuilder private var ownKeyRow: some View {
        if byokAccess.isGranted {
            NavigationLink {
                UseYourOwnKeyView()
            } label: {
                rowLabel("Your own key", icon: "key.fill", tint: .orange, value: ownKeyValue)
            }
        } else {
            Button {
                paywallPlan = .plus
                showingPaywall = true
            } label: {
                HStack {
                    rowLabel("Your own key", icon: "key.fill", tint: .orange)
                    Spacer()
                    LockedPlanPill(plan: .plus)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var onPhoneRow: some View {
        HStack {
            rowLabel("On this iPhone", icon: "iphone", tint: .gray)
            Spacer()
            if SmartExpenseParser.isAppleIntelligenceDownloading {
                ProgressView().controlSize(.small)
                Text("Getting ready").font(.tula(.subheadline)).foregroundStyle(.secondary)
            } else {
                Text("Always on").font(.tula(.subheadline)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var hasOwnKey: Bool { _ = version; return ByokProvider.allCases.contains(where: ByokKeyStore.hasKey) }

    private var ownKeyValue: String {
        _ = version
        let selected: ByokProvider = AIProviderStorage.selected == .openAI ? .openAI : .gemini
        if ByokKeyStore.hasKey(selected) { return selected.productName }
        if let other = ByokProvider.allCases.first(where: ByokKeyStore.hasKey) { return other.productName }
        return "Not added"
    }

    private func rowLabel(_ title: String, icon: String, tint: Color, subtitle: String? = nil, value: String? = nil) -> some View {
        HStack(spacing: Spacing.md) {
            iconTile(icon, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle).font(.tula(.footnote)).foregroundStyle(.secondary)
                }
            }
            if let value {
                Spacer()
                Text(value).font(.tula(.subheadline)).foregroundStyle(.secondary)
            }
        }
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

/// "What's shared": a privacy label per path, matching what the apps and the server actually send.
struct AIDataDisclosureView: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: Spacing.sm) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(Color.green.gradient)
                            .frame(width: 52, height: 52)
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(.white)
                    }
                    .accessibilityHidden(true)
                    Text("Only what's needed to read an entry leaves your iPhone.")
                        .font(.tula(.subheadline))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.sm)
            }
            .listRowBackground(Color.clear)

            Section {
                label(title: "Tula AI", detail: "Goes to Google Vertex AI · Plus and Pro", icon: "sparkles", tint: Color.tulaBrandFallback)
                group("Sent", sent: true, [
                    "What you type or say, or the receipt",
                    "Your category and subcategory names",
                    "Your account names, type and last 4 digits",
                    "Your most-used shops and their usual amounts",
                    "Today's date",
                ])
                group("Not sent", sent: false, [
                    "Private expenses and private categories",
                    "Balances and your list of expenses",
                    "Contacts, location and your Tula ID",
                ])
                kept("Tula doesn't store it. Only the number of entries and scans you used is kept.")
            }

            Section {
                label(title: "Your own key", detail: "Goes to Google or OpenAI, with your key", icon: "key.fill", tint: .orange)
                group("Sent", sent: true, [
                    "What you type or say, or the receipt",
                    "Your category names",
                    "Your account names, type and last 4 digits",
                    "Today's date",
                ])
                group("Not sent", sent: false, [
                    "Your shops and usual amounts",
                    "Private expenses, balances and contacts",
                ])
                kept("Your provider's terms apply. Tula never sees it.")
            }

            Section {
                label(title: "On this iPhone", detail: "Always on, works offline", icon: "iphone", tint: .gray)
                group(nil, sent: true, ["Nothing leaves your iPhone"])
            }

            Section {
                example("You say", "Lunch at Paradise 450 from SBI")
                example("Sent with it", "Your category names, like Food and Groceries\nYour account names, like SBI Bank (ending 7858) and Cash\nToday: Mon, 28 Dec")
                example("Comes back", "Food · ₹450 · Paradise · SBI Bank · Today")
            } header: {
                Text("Example with Tula AI").font(.tula(.subheadline, weight: .medium))
            }

            Section {
                SensitiveDataNotice()
            }
        }
        .navigationTitle("What's shared")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func label(title: String, detail: String, icon: String, tint: Color) -> some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint).frame(width: 28, height: 28)
                Image(systemName: icon).font(.tula(.subheadline, weight: .medium)).foregroundStyle(.white)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.tula(.body, weight: .semibold))
                Text(detail).font(.tula(.footnote)).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func group(_ heading: String?, sent: Bool, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let heading {
                Text(heading).font(.tula(.footnote, weight: .semibold)).foregroundStyle(.secondary)
            }
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                    Image(systemName: sent ? "checkmark" : "xmark")
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(sent ? Color.green : Color.red)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(line).font(.tula(.subheadline))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel((sent ? "" : "Not sent: ") + line)
            }
        }
        .padding(.vertical, 2)
    }

    private func kept(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Text("Kept").font(.tula(.footnote, weight: .semibold)).foregroundStyle(.secondary)
            Text(text).font(.tula(.subheadline))
        }
    }

    private func example(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.tula(.caption2, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            Text(value).font(.tula(.subheadline))
        }
        .padding(.vertical, 2)
    }
}
