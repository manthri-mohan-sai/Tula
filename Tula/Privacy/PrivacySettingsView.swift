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

struct PrivacySettingsView: View {
    @Environment(\.modelContext) private var context

    private let session = PrivacySession.shared
    private let display = PrivacyDisplay.shared
    private let store = EntitlementsStore.shared

    @State private var autoLockSeconds = PrivacySettings.autoLockSeconds
    @State private var shakeToHide = PrivacySettings.shakeToHide
    @State private var reportIncludesPrivate = PrivacySettings.reportIncludesPrivate
    @State private var pinSetup: PINSetupPurpose?
    @State private var showingPaywall = false
    @State private var showingVault = false
    @State private var showingPrivateMerchants = false
    @State private var lockModeError: String?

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
            hideNumbersSection
            appLockSection
            privateSection
            reportSection
            notificationsSection
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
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
                SettingsRowLabel(title: "Hide numbers", icon: "eye.slash.fill", color: .indigo)
            }
            Toggle(isOn: $shakeToHide) {
                SettingsRowLabel(title: "Shake to hide numbers", icon: "iphone.radiowaves.left.and.right", color: .indigo)
            }
            .onChange(of: shakeToHide) { _, value in PrivacySettings.shakeToHide = value }
        } header: {
            Text("Hide numbers")
        } footer: {
            Text("Shows every amount as ₹ •••• — in the app, widgets, Apple Watch and notifications. Tap the eye on Home to switch quickly.")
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
                Text(biometricName == "Passcode" ? "Device passcode" : "Device \(biometricName)").tag(AppLockMode.device)
                Text("Tula PIN only").tag(AppLockMode.pinOnly)
                Text("Tula PIN + \(biometricName)").tag(AppLockMode.pinAndBiometrics)
            } label: {
                SettingsRowLabel(title: "App lock", icon: "lock.fill", color: .blue)
            }
            .pickerStyle(.menu)

            if session.lockMode.isOn {
                Picker(selection: Binding(
                    get: { autoLockSeconds },
                    set: { value in changeAutoLock(to: value) }
                )) {
                    Text("Immediately").tag(0)
                    Text("After 1 minute").tag(60)
                    Text("After 5 minutes").tag(300)
                    Text("After 15 minutes").tag(900)
                } label: {
                    SettingsRowLabel(title: "Auto-lock", icon: "timer", color: .blue)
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
                    SettingsRowLabel(title: "Change PIN", icon: "key.fill", color: .gray)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("App lock")
        } footer: {
            Text(appLockFooter)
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
                    SettingsRowLabel(title: "Show private expenses", icon: "lock.open.fill", color: .gray)
                }
            } else {
                proRow(title: "Private expenses", icon: "lock.fill")
            }

            if privateAccess.isGranted || !session.scope.isEmpty {
                Button {
                    Task {
                        guard await session.requireUnlock(reason: "Unlock to see private merchants", fresh: true) else { return }
                        showingPrivateMerchants = true
                    }
                } label: {
                    HStack {
                        SettingsRowLabel(title: "Private merchants", icon: "storefront.fill", color: .gray)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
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
                        SettingsRowLabel(title: "Private vault", icon: "lock.rectangle.stack.fill", color: .black)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                proRow(title: "Private vault", icon: "lock.rectangle.stack.fill")
            }
        } header: {
            Text("Private expenses")
        } footer: {
            Text("Mark an expense, category or merchant private from its menu, or add merchants under Private merchants. Private items are hidden until you unlock, count in totals as one \u{201C}Private\u{201D} line, never appear on the widget or watch, and never go to cloud AI.")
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
                SettingsRowLabel(title: title, icon: icon, color: .gray)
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
                    SettingsRowLabel(title: "Include private items as one total", icon: "doc.text.fill", color: .teal)
                }
            } else {
                proRow(title: "Include private items in reports", icon: "doc.text.fill")
            }
        } header: {
            Text("Monthly report")
        } footer: {
            Text("Off: private items are left out of the report and its email. On: they're added as a single \u{201C}Private\u{201D} total, never itemised.")
        }
    }

    private func setReportIncludesPrivate(_ include: Bool) {
        Task {
            if include {
                guard await session.requireUnlock(reason: "Unlock to include private items", fresh: true) else { return }
            }
            PrivacySettings.reportIncludesPrivate = include
            reportIncludesPrivate = include
            MonthlyReportCenter.shared.privacySettingsChanged()
        }
    }

    // MARK: Notifications

    private var notificationsSection: some View {
        Section {
            EmptyView()
        } footer: {
            Text("While App lock or Hide numbers is on, and for private expenses, notifications say only \u{201C}New expense added\u{201D} or \u{201C}Budget update\u{201D} — no amounts or merchants.")
        }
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
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
            }
            Text(title)
                .foregroundStyle(.primary)
        }
    }
}
