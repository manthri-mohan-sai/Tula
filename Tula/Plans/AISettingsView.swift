//
//  AISettingsView.swift
//  Tula
//
//  Settings › Tula AI: who reads entries (Tula AI, the user's own API key or
//  this iPhone only), the backup between the two cloud readers, this month's
//  allowance, the key and What's shared.
//

import SwiftUI

struct AISettingsView: View {
    @State private var showingPaywall = false
    @State private var consentSubject: AIConsent.Subject?
    /// The reader to switch to once its consent is given.
    @State private var pendingReader: AIReader?
    /// The backup to turn on once its consent is given.
    @State private var pendingBackup = false
    /// Re-reads the reader, consent and key (UserDefaults and the Keychain aren't observable).
    @State private var version = 0
    @State private var showingShared = false

    private var store: EntitlementsStore { EntitlementsStore.shared }
    private var isPaid: Bool { store.access(.tulaAi).isGranted || store.access(.scanCloud).isGranted }
    private var reader: AIReader { _ = version; return AIReaderSettings.reader }
    private var keyProvider: ByokProvider? { _ = version; return AIReaderUsage.keyProvider }
    private var tulaAIAvailable: Bool { AppServices.shared.isOnlineServicesAvailable }

    var body: some View {
        List {
            Section {
                FeatureIntroCard(intro: .tulaAI, framed: false, learnMore: { showingShared = true })
            }
            if isPaid {
                readerSection
                backupSection
                AIUsageSection()
                keySection
            } else {
                freeSection
                Section { sharedLink }
            }
        }
        .tulaSettingsList("Tula AI")
        .navigationDestination(isPresented: $showingShared) { AIDataDisclosureView() }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
        .task { await store.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: OwnKeyRecord.arrived)) { _ in version += 1 }
        .sheet(item: $consentSubject) { subject in
            // Not now changes nothing: the tick and the switch stay where they were.
            AIConsentSheet(subject: subject) { decision in
                if decision == .granted { AIConsent.record(.granted, for: subject) }
                let outcome = AIConsentOutcome.apply(decision, pendingReader: pendingReader, pendingBackup: pendingBackup)
                if let reader = outcome.reader { AIReaderSettings.reader = reader }
                if let backup = outcome.backup { AIReaderSettings.backup = backup }
                pendingReader = nil
                pendingBackup = false
                consentSubject = nil
                version += 1
            }
        }
    }

    // MARK: Reader

    private var readerSection: some View {
        Section {
            if tulaAIAvailable {
                choice(.tulaAI, title: "Tula AI", subtitle: nil)
            }
            if let keyProvider {
                choice(.ownKey, title: keyProvider.keyName, subtitle: "Your API key, billed by \(keyProvider.companyName)")
            }
            choice(.onDevice, title: "This iPhone Only", subtitle: "Less accurate. Entries are read on this iPhone.")
        } header: {
            SettingsHeader("Read Entries With")
        } footer: {
            if reader == .onDevice {
                Text("Voice entries are sent to Apple's servers to turn speech into text.").font(.tula(.footnote))
            } else if SmartExpenseParser.isFMAvailable {
                Text("Without a connection, Apple Intelligence reads typed and spoken entries.").font(.tula(.footnote))
            }
        }
    }

    private func choice(_ option: AIReader, title: String, subtitle: String?) -> some View {
        Button {
            select(option)
        } label: {
            HStack(spacing: Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle).font(.tula(.footnote)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if reader == option {
                    Image(systemName: "checkmark")
                        .font(.tula(.body, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(reader == option ? .isSelected : [])
    }

    /// Tula AI and the own key each ask for consent the first time; declining keeps the current choice.
    private func select(_ option: AIReader) {
        guard option != reader else { return }
        Haptics.selection()
        let needsConsent: AIConsent.Subject? = switch option {
        case .tulaAI: AIConsent.isGranted(.tulaAI) ? nil : .tulaAI
        case .ownKey: keyProvider.flatMap { p -> AIConsent.Subject? in AIConsent.isGranted(.byok(p)) ? nil : .byok(p) }
        case .onDevice: nil
        }
        if let needsConsent {
            pendingReader = option
            consentSubject = needsConsent
        } else {
            AIReaderSettings.reader = option
            version += 1
        }
    }

    // MARK: Backup

    /// The consent the backup still needs: the key's when Tula AI reads, Tula AI's when the key does.
    private var backupConsent: AIConsent.Subject? {
        _ = version
        guard let keyProvider else { return nil }
        if reader == .tulaAI { return AIConsent.isGranted(.byok(keyProvider)) ? nil : .byok(keyProvider) }
        return AIConsent.isGranted(.tulaAI) ? nil : .tulaAI
    }

    @ViewBuilder private var backupSection: some View {
        if let keyProvider, tulaAIAvailable, reader != .onDevice {
            Section {
                Toggle(isOn: Binding(
                    get: { _ = version; return AIReaderSettings.backup && backupConsent == nil },
                    set: { on in
                        if on, let backupConsent {
                            pendingBackup = true
                            consentSubject = backupConsent
                        } else {
                            AIReaderSettings.backup = on
                            version += 1
                        }
                    }
                )) {
                    Text(reader == .tulaAI
                         ? "Use \(keyProvider.keyName) as Backup"
                         : "Use Tula AI as Backup")
                }
                .tint(Color.tulaBrandFallback)
            }
        }
    }

    // MARK: Key and What's shared

    private var keySection: some View {
        Section {
            NavigationLink {
                UseYourOwnKeyView()
            } label: {
                if let keyProvider {
                    LabeledContent("\(keyProvider.keyName) API Key") {
                        Text("••••\(AIReaderUsage.keySuffix(keyProvider))")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("Add a Gemini or OpenAI API Key").foregroundStyle(Color.tulaBrandFallback)
                }
            }
            sharedLink
        }
    }

    private var sharedLink: some View {
        NavigationLink("What's Shared") { AIDataDisclosureView() }
    }

    // MARK: Free

    @ViewBuilder private var freeSection: some View {
        Section {
            lockedRow("Tula AI")
            lockedRow("Your API Key")
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This iPhone Only")
                    Text("Typed entries. Receipts are kept, not read.")
                        .font(.tula(.footnote)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.tula(.body, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isSelected)
        } header: {
            SettingsHeader("Read Entries With")
        }
        Section {
            Button {
                showingPaywall = true
            } label: {
                Text("See Plus")
                    .font(.tula(.body, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.onBrand)
                    .background(Capsule().fill(Color.tulaBrandFallback))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
    }

    private func lockedRow(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(.tertiary)
            Text("Included with Plus").font(.tula(.footnote)).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "This month": real counts on Plus and the trial; on Pro one bar without numbers,
/// since its hidden fair-use budget can end it before the counts would.
struct AIUsageSection: View {
    private var store: EntitlementsStore { EntitlementsStore.shared }

    var body: some View {
        let e = store.current
        Section {
            VStack(alignment: .leading, spacing: Spacing.md) {
                if AIReaderUsage.isPaidPro(e) {
                    TulaAIAllowanceBar(entitlements: e)
                } else {
                    meter("Entries", used: e.usage.aiCredits, cap: e.limits.aiCreditsPerMonth)
                    meter("Receipts", used: e.usage.scans, cap: e.limits.scanPerMonth)
                    if let note = AIReaderUsage.countsNote(e) {
                        Text(note).font(.tula(.footnote)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .padding(.vertical, Spacing.xs)
        } header: {
            SettingsHeader("This Month")
        }
    }

    private func meter(_ title: String, used: Int, cap: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.tula(.subheadline))
                Spacer()
                Text(cap > 0 ? "\(used) of \(cap)" : "\(used)")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            if cap > 0 {
                UsageBar(fraction: Double(used) / Double(cap), marker: nil)
            }
        }
        .accessibilityElement(children: .combine)
    }

}

/// Paid Pro's allowance: one bar with no numbers (Pro's limit is a fair-use budget, so no figure is promised).
/// Shared by Settings › Tula AI and Settings › Plan.
struct TulaAIAllowanceBar: View {
    let entitlements: Entitlements

    var body: some View {
        let e = entitlements
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Tula AI Allowance").font(.tula(.subheadline))
                Spacer()
                Text("Resets \(AIReaderUsage.resetDay)").font(.tula(.subheadline)).foregroundStyle(.secondary)
            }
            UsageBar(fraction: AIReaderUsage.proFill(e), marker: AIReaderUsage.monthElapsed())
            Text("Fills as you use Tula AI. The line marks today.")
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tula AI allowance, \(Int((AIReaderUsage.proFill(e) * 100).rounded())) percent used. Resets \(AIReaderUsage.resetDay).")
    }
}

/// A thin bar; `marker` draws today's point in the month.
private struct UsageBar: View {
    let fraction: Double
    let marker: Double?

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color(uiColor: .tertiarySystemFill))
                Capsule()
                    .fill(fraction >= 1 ? Color.red : Color.tulaBrandFallback)
                    .frame(width: width * min(max(fraction, 0), 1))
                if let marker {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.7))
                        .frame(width: 2, height: 14)
                        .offset(x: width * min(max(marker, 0), 1) - 1)
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

/// Usage numbers and the Settings row's summary, shared by Settings and Settings › Tula AI.
enum AIReaderUsage {
    /// The own-key provider with a saved key: the selected one first.
    static var keyProvider: ByokProvider? {
        let order: [ByokProvider] = AIProviderStorage.selected == .openAI ? [.openAI, .gemini] : [.gemini, .openAI]
        return order.first(where: ByokKeyStore.hasKey)
    }

    static func keySuffix(_ provider: ByokProvider) -> String {
        String(ByokKeyStore.load(provider).apiKey.suffix(4))
    }

    /// Paid Pro, not the trial: the trial has counted limits.
    static func isPaidPro(_ e: Entitlements) -> Bool { e.plan == .pro && e.source != .trial }

    nonisolated static func fraction(used: Int, cap: Int) -> Double {
        cap > 0 ? Double(used) / Double(cap) : 0
    }

    /// Pro's single bar: whichever is furthest along, the fair-use budget or either count.
    nonisolated static func proFill(fairUsePct: Int, credits: Int, creditCap: Int, scans: Int, scanCap: Int) -> Double {
        min(max(Double(fairUsePct) / 100, fraction(used: credits, cap: creditCap), fraction(used: scans, cap: scanCap)), 1)
    }

    static func proFill(_ e: Entitlements) -> Double {
        proFill(fairUsePct: e.usage.fairUsePct, credits: e.usage.aiCredits, creditCap: e.limits.aiCreditsPerMonth,
                scans: e.usage.scans, scanCap: e.limits.scanPerMonth)
    }

    /// How far along the allowance is, for the Settings row.
    static func used(_ e: Entitlements) -> Double {
        if isPaidPro(e) { return proFill(e) }
        return max(fraction(used: e.usage.aiCredits, cap: e.limits.aiCreditsPerMonth),
                   fraction(used: e.usage.scans, cap: e.limits.scanPerMonth))
    }

    static func isUsedUp(_ e: Entitlements) -> Bool {
        used(e) >= 1 || (TulaAIQuota.isExhausted(.credits) && TulaAIQuota.isExhausted(.scans))
    }

    /// "Up to 5 entries and 3 receipts a day. Resets 1 Jan."
    static func countsNote(_ e: Entitlements) -> String? {
        var parts: [String] = []
        if e.limits.aiPerDay > 0 && e.limits.scanPerDay > 0 {
            parts.append("Up to \(e.limits.aiPerDay) entries and \(e.limits.scanPerDay) receipts a day.")
        }
        parts.append(e.source == .trial ? "For your trial." : "Resets \(resetDay).")
        return parts.joined(separator: " ")
    }

    /// The first of next month, when the server's counts reset (UTC).
    static var resetDay: String {
        let utc = TulaAIQuota.utcCalendar
        let next = utc.dateInterval(of: .month, for: .now)?.end ?? .now
        var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        style.timeZone = utc.timeZone
        return next.formatted(style)
    }

    /// Share of the current UTC month gone, for the today line.
    nonisolated static func monthElapsed(now: Date = .now) -> Double {
        let utc = TulaAIQuota.utcCalendar
        guard let month = utc.dateInterval(of: .month, for: now) else { return 0 }
        return now.timeIntervalSince(month.start) / month.duration
    }

    /// Settings › Tula AI row value.
    static var summary: String {
        let e = EntitlementsStore.shared.current
        guard e.plan > .free else { return "This iPhone Only" }
        switch AIReaderSettings.reader {
        case .tulaAI:
            if isUsedUp(e) { return "Used Up Until \(resetDay)" }
            if used(e) >= 0.8 { return "Almost Used Up" }
            return "Tula AI"
        case .ownKey: return keyProvider?.keyName ?? "Tula AI"
        case .onDevice: return "This iPhone Only"
        }
    }
}

/// What reaches Tula AI or the user's own key, for What's shared and the consent sheet,
/// so the two can't drift. Both readers get the context `FMContextBuilder.cloudContext` builds.
enum AISharing {
    static let included = [
        "The text you type or the voice transcript (with other ways it may have been heard), or the receipt image",
        "Category, subcategory and account names. Account numbers: last 4 digits only",
        "Shops you use often and their usual amounts",
        "Past corrections, and today's date and time",
    ]
    static let notIncluded = [
        "Voice recordings",
        "Private items, vault accounts, balances, your expense list, contacts or location",
    ]

    /// Google's unpaid Gemini API tier lets Google use content to improve its products, with human review.
    static let geminiFreeTier = "On Google's free tier, Google may use them to improve its products, and reviewers may read them."

    static func ownKeyTerms(_ provider: ByokProvider) -> String {
        "\(provider.companyName) processes them under its API terms." + (provider == .gemini ? " " + geminiFreeTier : "")
    }
}

/// "What's shared": a privacy label per path, matching what the apps and the server actually send.
struct AIDataDisclosureView: View {
    private var ownKeyKept: String {
        guard let provider = AIReaderUsage.keyProvider else {
            return "Sent directly to your provider, not through Tula's servers. Their API terms apply."
        }
        return "Sent directly to \(provider.companyName), not through Tula's servers. \(provider.companyName)'s API terms apply."
            + (provider == .gemini ? " " + AISharing.geminiFreeTier : "")
    }

    var body: some View {
        List {
            Section {
                label(title: "Tula AI", detail: "Via Tula to Google Vertex AI · Plus & Pro")
                group("Sent", mark: .sent, AISharing.included)
                group("Not Sent", mark: .notSent, AISharing.notIncluded)
                kept("Processed by Google Cloud for Tula. Google doesn't use it to train its models. Tula doesn't keep your entries after processing; usage is recorded to manage your allowance.")
            } header: {
                // The page's one-line intro sits in the first section's header, so it's spaced like any
                // other header instead of adding an empty section above the cards.
                Text("When Tula AI or your API key processes an entry, this is included in the AI request.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            }

            Section {
                label(title: "\(AIReaderUsage.keyProvider?.keyName ?? "Your API Key") · With Your Key",
                      detail: AIReaderUsage.keyProvider.map { "Sent straight to \($0.companyName)" } ?? "Sent straight to Google or OpenAI")
                group("Sent", mark: .sent, AISharing.included)
                group("Not Sent", mark: .notSent, AISharing.notIncluded)
                kept(ownKeyKept)
            }

            Section {
                label(title: "This iPhone Only", detail: "Works offline")
                group(nil, mark: .sent, ["Typed entries and receipts are read on this iPhone"])
                // Not a "not sent" item: voice still goes through Apple, so it's a neutral note.
                group(nil, mark: .info, ["Voice uses Apple's speech recognition"])
            }

            Section {
                SensitiveDataNotice()
            }
        }
        .tulaSettingsList("What's Shared")
    }

    private func label(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.tula(.body, weight: .semibold))
            Text(detail).font(.tula(.footnote)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// ✓ sent, ✕ never sent, ⓘ a neutral note that's neither.
    private enum Mark { case sent, notSent, info }

    private func group(_ heading: String?, mark: Mark, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let heading {
                Text(heading).font(.tula(.footnote, weight: .semibold)).foregroundStyle(.secondary)
            }
            ForEach(lines, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                    Image(systemName: mark == .sent ? "checkmark" : mark == .notSent ? "xmark" : "info.circle")
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(mark == .sent ? Color.green : mark == .notSent ? Color.red : Color.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    Text(line).font(.tula(.subheadline))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel((mark == .notSent ? "Not sent: " : "") + line)
            }
        }
        .padding(.vertical, 2)
    }

    private func kept(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Kept").font(.tula(.footnote, weight: .semibold)).foregroundStyle(.secondary)
            Text(text).font(.tula(.subheadline))
        }
    }
}
