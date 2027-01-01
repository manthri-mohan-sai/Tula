//
//  PrivacySettingsView.swift
//  Tula
//
//  Settings › Privacy: Hide numbers, App lock, private expenses, the
//  vault and the report option. Every change that weakens privacy asks
//  for unlock first (`PrivacySession.requireUnlock`).
//

import SwiftUI
import SwiftData
import UserNotifications

struct PrivacySettingsView: View {
    @Environment(\.modelContext) private var context

    private let session = PrivacySession.shared
    private let display = PrivacyDisplay.shared
    private let store = EntitlementsStore.shared

    @State private var autoLockSeconds = PrivacySettings.autoLockSeconds
    // Read from the store, not copied, so a change synced from another phone shows while this screen is open.
    @AppStorage(PrivacySettings.Keys.shakeToHide, store: PrivacySettings.defaults) private var shakeToHide = false
    @AppStorage(PrivacySettings.Keys.reportIncludesPrivate, store: PrivacySettings.defaults) private var reportIncludesPrivate = false
    @State private var pinSetup: PINSetupPurpose?
    @State private var showingPaywall = false
    @State private var showingVault = false
    @State private var showingPrivateMerchants = false
    @State private var lockModeError: String?
    @AppStorage(UsageCounter.sharesKey) private var sharesUsage = true
    @State private var notificationDetail = PrivacySettings.notificationDetail
    /// iOS "Show Previews" is When Unlocked; nil until checked.
    @State private var previewsWhenUnlocked: Bool?

    enum PINSetupPurpose: Identifiable {
        case enable(AppLockMode)
        case change
        var id: String {
            switch self {
            case .enable(let mode): return "enable-\(mode.rawValue)"
            case .change: return "change"
            }
        }
    }

    private var biometricName: String { AppLockManager.biometricTypeName }
    private var privateAccess: PlanAccess { store.access(.privateExpenses) }
    private var vaultAccess: PlanAccess { store.access(.privateVault) }

    var body: some View {
        // Read here so the toggles follow changes made elsewhere (Home's eye,
        // a shake, a lock) while this screen is open.
        let _ = (display.hideNumbers, session.lockMode, session.privateRevealed)
        List {
            Section { FeatureIntroCard(intro: .privacy, framed: false) }
            hideNumbersSection
            appLockSection
            privateSection
            reportSection
            notificationsSection
            usageSection
        }
        .tulaSettingsList("Privacy & App Lock")
        .sheet(item: $pinSetup) { purpose in
            PINSetupView(
                title: purpose.id == "change" ? "Choose a new PIN" : "Set a Tula PIN",
                onDone: { pin in finishPINSetup(purpose, pin: pin) },
                onCancel: { pinSetup = nil }
            )
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .pro)
        .fullScreenCover(isPresented: $showingVault) {
            VaultView()
        }
        .sheet(isPresented: $showingPrivateMerchants) {
            PrivateMerchantsView()
        }
        .alert("App lock unavailable", isPresented: Binding(
            get: { lockModeError != nil },
            set: { if !$0 { lockModeError = nil } }
        )) {
            Button("OK", role: .cancel) { lockModeError = nil }
        } message: {
            Text(lockModeError ?? "")
        }
    }

    // MARK: Hide numbers

    private var hideNumbersSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { display.hideNumbers },
                set: { newValue in setHideNumbers(newValue) }
            )) {
                SettingsRowText(title: "Hide Amounts")
            }
            Toggle(isOn: $shakeToHide) {
                SettingsRowText(title: "Shake to Hide")
            }
        } header: {
            SettingsHeader("Hide Amounts")
        } footer: {
            Text("Shows every amount as ₹ •••• in the app, widgets and Apple Watch. Tap the eye on Home to switch quickly.")
                .font(.tula(.footnote))
        }
    }

    private func setHideNumbers(_ hide: Bool) {
        Haptics.tap()
        if hide || !session.lockMode.isOn {
            display.hideNumbers = hide
            refreshExternalSurfaces()
            return
        }
        Task {
            guard await session.requireUnlock(reason: "Unlock to show amounts") else { return }
            display.hideNumbers = false
            refreshExternalSurfaces()
        }
    }

    // MARK: App lock

    private var appLockSection: some View {
        Section {
            Picker(selection: Binding(
                get: { session.lockMode },
                set: { mode in changeLockMode(to: mode) }
            )) {
                Text("Off").tag(AppLockMode.off)
                Text(biometricName == "Passcode" ? "Device Passcode" : "Device \(biometricName)").tag(AppLockMode.device)
                Text("Tula PIN Only").tag(AppLockMode.pinOnly)
                Text("Tula PIN + \(biometricName)").tag(AppLockMode.pinAndBiometrics)
            } label: {
                SettingsRowText(title: "App Lock")
            }
            .pickerStyle(.menu)

            if session.lockMode.isOn {
                Picker(selection: Binding(
                    get: { autoLockSeconds },
                    set: { value in changeAutoLock(to: value) }
                )) {
                    Text("Immediately").tag(0)
                    Text("After 1 Minute").tag(60)
                    Text("After 5 Minutes").tag(300)
                    Text("After 15 Minutes").tag(900)
                } label: {
                    SettingsRowText(title: "Auto-Lock")
                }
                .pickerStyle(.menu)
            }

            if session.lockMode.usesPIN {
                Button {
                    Task {
                        guard await session.requireUnlock(reason: "Unlock to change your PIN") else { return }
                        pinSetup = .change
                    }
                } label: {
                    SettingsRowText(title: "Change PIN")
                }
                .buttonStyle(.plain)
            }
        } header: {
            SettingsHeader("App Lock")
        } footer: {
            Text(appLockFooter)
                .font(.tula(.footnote))
        }
    }

    private var appLockFooter: String {
        switch session.lockMode {
        case .off:
            return "Exports and private items still ask for \(biometricName) or your passcode."
        case .device:
            return "Tula asks for \(biometricName) or your device passcode."
        case .pinOnly:
            return "Only your Tula PIN opens Tula — \(biometricName) is never accepted, so others who use this iPhone can't get in. \(forgotPINNote)"
        case .pinAndBiometrics:
            return "\(biometricName) works for quick unlocks. Your PIN is needed once a day after Tula restarts, and whenever \(biometricName) changes on this iPhone. \(forgotPINNote)"
        }
    }

    private var forgotPINNote: String {
        AppServices.shared.account.isSignedIn
            ? "Forgot it? Confirm with the Apple or Google login linked to Tula to set a new one."
            : "Forgot it? Without signing in with Apple or Google, the only way back in is erasing your private expenses and vault."
    }

    private func changeLockMode(to mode: AppLockMode) {
        guard mode != session.lockMode else { return }
        Haptics.tap()
        Task {
            guard await session.requireUnlock(reason: "Unlock to change App lock") else { return }
            if mode == .device {
                let availability = AppLockManager.deviceAuthenticationAvailability()
                guard availability.available else {
                    lockModeError = availability.message
                    return
                }
            }
            if mode.usesPIN && !session.pinStore.hasPIN {
                pinSetup = .enable(mode)
            } else {
                session.setLockMode(mode)
            }
        }
    }

    private func changeAutoLock(to seconds: Int) {
        Task {
            guard await session.requireUnlock(reason: "Unlock to change Auto-lock") else { return }
            PrivacySettings.autoLockSeconds = seconds
            autoLockSeconds = PrivacySettings.autoLockSeconds
        }
    }

    private func finishPINSetup(_ purpose: PINSetupPurpose, pin: String) {
        guard session.pinStore.setPIN(pin) else { return }
        session.didResetPIN()
        if case .enable(let mode) = purpose {
            session.setLockMode(mode)
        }
        pinSetup = nil
    }

    // MARK: Private expenses and vault

    private var privateSection: some View {
        Section {
            if privateAccess.isGranted || !session.scope.isEmpty {
                Toggle(isOn: Binding(
                    get: { session.privateRevealed },
                    set: { value in Task { await session.setPrivateRevealed(value) } }
                )) {
                    SettingsRowText(title: "Show Private Expenses")
                }
            } else {
                proRow(title: "Private Expenses", icon: "lock.fill")
            }

            if privateAccess.isGranted || !session.scope.isEmpty {
                Button {
                    Task {
                        guard await session.requireUnlock(reason: "Unlock to see private merchants", fresh: true) else { return }
                        showingPrivateMerchants = true
                    }
                } label: {
                    HStack {
                        SettingsRowText(title: "Private Merchants")
                        Spacer()
                        SettingsChevron()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if vaultAccess.isGranted || hasVaultData {
                Button {
                    Task {
                        guard await session.requireUnlock(reason: "Unlock to open the vault", fresh: true) else { return }
                        showingVault = true
                    }
                } label: {
                    HStack {
                        SettingsRowText(title: "Private Vault")
                        Spacer()
                        SettingsChevron()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                proRow(title: "Private Vault", icon: "lock.rectangle.stack.fill")
            }
        } header: {
            SettingsHeader("Private Expenses")
        } footer: {
            Text("Mark any expense, category or merchant as private from its menu. Private items stay hidden until you unlock, appear in totals as one \u{201C}Private\u{201D} line, and never show in widgets, Apple Watch or Tula AI.")
                .font(.tula(.footnote))
        }
    }

    private var hasVaultData: Bool {
        !session.scope.vaultAccountIDs.isEmpty
    }

    private func proRow(title: String, icon: String) -> some View {
        Button {
            Haptics.tap()
            showingPaywall = true
        } label: {
            HStack {
                SettingsRowText(title: title)
                Spacer()
                LockedPlanPill(plan: .pro)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Report

    private var reportSection: some View {
        Section {
            if privateAccess.isGranted {
                Toggle(isOn: Binding(
                    get: { reportIncludesPrivate },
                    set: { value in setReportIncludesPrivate(value) }
                )) {
                    SettingsRowText(title: "Include Private Total")
                }
            } else {
                proRow(title: "Include Private Total", icon: "doc.text.fill")
            }
        } header: {
            SettingsHeader("Monthly Report")
        } footer: {
            Text("When on, private expenses appear in your monthly report and its email as one \u{201C}Private\u{201D} total, never itemised. When off, they're left out.")
                .font(.tula(.footnote))
        }
    }

    private func setReportIncludesPrivate(_ include: Bool) {
        Task {
            if include {
                guard await session.requireUnlock(reason: "Unlock to include private items", fresh: true) else { return }
            }
            PrivacySettings.reportIncludesPrivate = include
            MonthlyReportCenter.shared.privacySettingsChanged()
        }
    }

    // MARK: Usage counts

    private var usageSection: some View {
        Section {
            Toggle(isOn: $sharesUsage) {
                SettingsRowText(title: "Share Usage Counts")
            }
            .onChange(of: sharesUsage) {
                Haptics.selection()
                UsageCounter.sharingChanged()
            }
        } header: {
            SettingsHeader("Usage Counts")
        } footer: {
            Text("Basic numbers only, like how often voice is used. Never what you record, nothing that says it's you, and never for tracking or ads.")
                .font(.tula(.footnote))
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        Section {
            Picker(selection: $notificationDetail) {
                ForEach(NotificationDetail.allCases, id: \.self) { Text($0.title).tag($0) }
            } label: {
                SettingsRowText(title: "Notification Details")
            }
            if notificationDetail == .lockScreen, previewsWhenUnlocked == false {
                Button {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text("Set Show Previews to When Unlocked")
                        .foregroundStyle(Color.tulaBrandFallback)
                }
            }
        } header: {
            SettingsHeader("Notifications")
        } footer: {
            Text(notificationFooter)
                .font(.tula(.footnote))
        }
        .onChange(of: notificationDetail) { _, detail in
            Haptics.selection()
            PrivacySettings.notificationDetail = detail
            rescheduleNotifications()
        }
        .task(id: notificationDetail) { await checkPreviews() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await checkPreviews() }
        }
    }

    private var notificationFooter: String {
        switch notificationDetail {
        case .show:
            "Amounts, merchants and bill names appear in notifications. Private items always stay generic."
        case .lockScreen:
            previewsWhenUnlocked == false
                ? "iOS shows notification text on the Lock Screen right now. In Tula\u{2019}s notification settings, set Show Previews to When Unlocked."
                : "The Lock Screen shows only \u{201C}Tula\u{201D}; details appear once your iPhone is unlocked. Private items always stay generic."
        case .hide:
            "Notifications say only \u{201C}New expense added\u{201D}, \u{201C}Bill reminder\u{201D} and the like — no amounts or merchants."
        }
    }

    private func checkPreviews() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        previewsWhenUnlocked = settings.showPreviewsSetting == .whenAuthenticated
    }

    /// Pending reminders were written with the old setting; write them again.
    private func rescheduleNotifications() {
        NotificationPlanner.requestPlan()
        NotificationManager.refreshDailyReminder(using: context)
        for debt in (try? context.fetch(FetchDescriptor<Debt>())) ?? [] {
            DebtReminders.reschedule(for: debt)
        }
        MonthlyReportCenter.shared.scheduleNotification()
    }

    private func refreshExternalSurfaces() {
        WidgetRefresh.refresh(using: context)
    }
}

/// Icon tile + title, matching Settings rows.
struct SettingsRowLabel: View {
    let title: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.white)
            }
            Text(title)
                .foregroundStyle(.primary)
        }
    }
}
