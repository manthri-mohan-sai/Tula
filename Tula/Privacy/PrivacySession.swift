//
//  PrivacySession.swift
//  Tula
//
//  Runtime privacy state: whether Tula is locked, whether this session has
//  been unlocked (which covers the vault, revealing private expenses,
//  exports and privacy-settings changes until the next lock), and the
//  cached private scope every list filters with.
//

import Foundation
import Observation
import SwiftData
import UIKit

@MainActor
@Observable
final class PrivacySession {
    static let shared = PrivacySession()

    // MARK: State

    private(set) var lockMode: AppLockMode = PrivacySettings.lockMode
    /// Full-screen lock over all content.
    private(set) var isLocked = false
    /// App-switcher cover (scene inactive / background) without a lock.
    private(set) var isCovered = false
    /// Tula left the screen unlocked with an auto-lock delay set, so coming
    /// back may not need an unlock. Until `resumeFromBackground` decides, the
    /// overlay shows the cover instead of the lock screen.
    private(set) var lockUndecided = false
    /// An unlock happened since the last lock. Vault, reveal, export and
    /// settings changes don't ask again while this holds.
    private(set) var sessionUnlocked = false
    /// Private expenses are shown (with a lock badge) until the next lock.
    private(set) var privateRevealed = false
    /// The vault screen is open; drives the app-switcher cover.
    var vaultVisible = false
    /// A PIN challenge raised by `requireUnlock(reason:)`.
    private(set) var challenge: UnlockChallenge?
    private(set) var scope: PrivacyScope = PrivacyScopeStore.load()

    @ObservationIgnored private var backgroundedAt: Date?
    @ObservationIgnored private var lastPhase: ScenePhaseKind = .active
    @ObservationIgnored private var hasUnlockedThisProcess = false
    @ObservationIgnored private var challengeContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored let pinStore = PINStore.shared

    struct UnlockChallenge: Identifiable, Equatable {
        let id = UUID()
        let reason: String
    }

    private init() {}

    // MARK: Launch and lifecycle

    /// Call once at launch, before the first frame.
    func configureAtLaunch() {
        PrivacySettings.migrateLegacyLockIfNeeded()
        lockMode = PrivacySettings.lockMode
        if lockMode.usesPIN && !pinStore.hasPIN {
            // A PIN mode without a PIN (e.g. Keychain wiped) would strand the
            // user; fall back to the device lock.
            setLockMode(.device)
        }
        isLocked = lockMode.isOn
    }

    func scenePhaseChanged(to phase: ScenePhaseKind) {
        let previous = lastPhase
        lastPhase = phase
        switch phase {
        case .inactive:
            // Inactive on the way back from the background isn't the app switcher.
            if previous == .active && !isLocked && needsAppSwitcherCover { isCovered = true }
        case .background:
            backgroundedAt = .now
            if challenge != nil { cancelChallenge() }
            // Private items and the vault close whenever Tula leaves the
            // screen, even inside the auto-lock grace period.
            privateRevealed = false
            vaultVisible = false
            if lockMode.isOn {
                if !isLocked {
                    lockUndecided = hasUnlockedThisProcess && PrivacySettings.autoLockSeconds > 0
                }
                isLocked = true
                isCovered = false
            } else {
                endSession()
                isCovered = needsAppSwitcherCover
            }
        case .active:
            resumeFromBackground()
            return
        }
        PrivacyOverlayWindow.shared.sync()
    }

    /// Back in the foreground: lifts the lock when Tula left the screen
    /// unlocked within the auto-lock delay, otherwise the lock stays and the
    /// session ends. Runs before any unlock prompt (the lock screen calls it
    /// first on activation) and again from the scene phase; only the first
    /// call after a background acts, so the order iOS reports them in
    /// doesn't matter.
    func resumeFromBackground(now: Date = .now) {
        isCovered = false
        if lockUndecided && Self.resumesUnlocked(isLocked: isLocked, lockOn: lockMode.isOn, backgroundedAt: backgroundedAt,
                                unlockedThisProcess: hasUnlockedThisProcess,
                                autoLockSeconds: PrivacySettings.autoLockSeconds, now: now) {
            isLocked = false
        } else if isLocked {
            endSession()
        }
        lockUndecided = false
        backgroundedAt = nil
        PrivacyOverlayWindow.shared.sync()
    }

    /// The auto-lock rule: unlock again without asking only when Tula was
    /// unlocked in this process, a delay is set, and less than that delay
    /// has passed since it left the screen.
    nonisolated static func resumesUnlocked(
        isLocked: Bool, lockOn: Bool, backgroundedAt: Date?, unlockedThisProcess: Bool,
        autoLockSeconds: Int, now: Date
    ) -> Bool {
        guard isLocked, lockOn, unlockedThisProcess, autoLockSeconds > 0, let backgroundedAt else { return false }
        let away = now.timeIntervalSince(backgroundedAt)
        return away >= 0 && away < Double(autoLockSeconds)
    }

    enum ScenePhaseKind { case active, inactive, background }

    /// Lock on, Hide numbers on, or private content on screen.
    var needsAppSwitcherCover: Bool {
        lockMode.isOn || PrivacyDisplay.shared.hideNumbers || privateRevealed || vaultVisible
    }

    var isColdStart: Bool { !hasUnlockedThisProcess }

    // MARK: Lock / unlock

    /// The device lock was switched off because the device can't
    /// authenticate (no passcode); let the user in.
    func resolveDisabledLock() {
        lockMode = PrivacySettings.lockMode
        guard !lockMode.isOn else { return }
        isLocked = false
        PrivacyOverlayWindow.shared.sync()
    }

    func lockNow() {
        guard lockMode.isOn else { endSession(); return }
        isLocked = true
        lockUndecided = false
        endSession()
        PrivacyOverlayWindow.shared.sync()
    }

    private func endSession() {
        sessionUnlocked = false
        privateRevealed = false
        vaultVisible = false
    }

    /// Whether the lock screen / challenge may offer Face ID right now.
    var biometricsAllowed: Bool {
        switch lockMode {
        case .off, .pinOnly: return false
        case .device: return true
        case .pinAndBiometrics:
            return !PINRequirementPolicy.requiresPIN(
                mode: lockMode, coldStart: isColdStart, lastPINEntry: pinStore.lastPINEntry,
                now: .now, storedDomainState: pinStore.storedDomainState,
                currentDomainState: AppLockManager.currentBiometricDomainState())
        }
    }

    func verifyPIN(_ pin: String) -> PINStore.VerifyResult {
        let result = pinStore.verify(pin)
        if result == .success {
            pinStore.recordPINEntry(domainState: AppLockManager.currentBiometricDomainState())
            didUnlock()
        }
        return result
    }

    /// Face ID / Touch ID for the current mode. `.device` falls back to the
    /// device passcode; PIN modes fall back to the PIN.
    func unlockWithBiometrics(reason: String = "Unlock Tula") async -> AppLockManager.Outcome {
        switch lockMode {
        case .device, .off:
            let outcome = await AppLockManager.authenticateDetailed(reason: reason)
            if outcome == .success { didUnlock() }
            return outcome
        case .pinAndBiometrics:
            guard biometricsAllowed else { return .failed }
            let ok = await AppLockManager.authenticateBiometricsOnly(reason: reason)
            if ok { didUnlock() }
            return ok ? .success : .cancelled
        case .pinOnly:
            return .failed
        }
    }

    /// Used after a successful re-authentication that replaced the PIN.
    func didResetPIN() {
        pinStore.recordPINEntry(domainState: AppLockManager.currentBiometricDomainState())
        didUnlock()
    }

    private func didUnlock() {
        hasUnlockedThisProcess = true
        sessionUnlocked = true
        isLocked = false
        lockUndecided = false
        if challenge != nil {
            challenge = nil
            challengeContinuation?.resume(returning: true)
            challengeContinuation = nil
        }
        PrivacyOverlayWindow.shared.sync()
    }

    /// Asks for App Lock credentials (or device auth when App Lock is off)
    /// unless this session is already unlocked. `fresh` always asks, even
    /// right after opening the app: revealing private items and opening
    /// the vault must never ride on the unlock that opened Tula.
    func requireUnlock(reason: String, fresh: Bool = false) async -> Bool {
        if sessionUnlocked && !fresh { return true }
        if lockMode.usesPIN {
            if biometricsAllowed, await AppLockManager.authenticateBiometricsOnly(reason: reason) {
                hasUnlockedThisProcess = true
                sessionUnlocked = true
                return true
            }
            return await withCheckedContinuation { continuation in
                challengeContinuation?.resume(returning: false)
                challengeContinuation = continuation
                challenge = UnlockChallenge(reason: reason)
                PrivacyOverlayWindow.shared.sync()
            }
        }
        switch await AppLockManager.authenticateDetailed(reason: reason) {
        case .success:
            hasUnlockedThisProcess = true
            sessionUnlocked = true
            return true
        case .unavailable:
            // No passcode on the device and no Tula PIN: there is nothing
            // to verify against, so the action proceeds.
            sessionUnlocked = true
            return true
        case .cancelled, .failed:
            return false
        }
    }

    func cancelChallenge() {
        challenge = nil
        challengeContinuation?.resume(returning: false)
        challengeContinuation = nil
        PrivacyOverlayWindow.shared.sync()
    }

    // MARK: Settings

    func setLockMode(_ mode: AppLockMode) {
        PrivacySettings.lockMode = mode
        UserDefaults.standard.set(mode == .device, forKey: AppLockManager.enabledKey)
        lockMode = mode
        if !mode.usesPIN { pinStore.removePIN() }
    }

    // MARK: Private items

    func setPrivateRevealed(_ revealed: Bool) async {
        if revealed {
            guard await requireUnlock(reason: "Unlock to show private expenses", fresh: true) else { return }
        }
        privateRevealed = revealed
    }

    /// Rebuilds the private scope from the store and mirrors it to the App
    /// Group. Call after any privacy mark changes.
    func refreshScope(using context: ModelContext) {
        let fresh = PrivacyScope.make(in: context)
        guard fresh != scope else { return }
        scope = fresh
        PrivacyScopeStore.save(fresh)
    }

    func isPrivate(_ expense: Expense) -> Bool { scope.isPrivate(expense) }

    /// Itemised in main screens: never vault items; private items only
    /// while revealed.
    func isHiddenFromMainViews(_ expense: Expense) -> Bool {
        if let account = expense.account, account.isVault { return true }
        return !privateRevealed && scope.isPrivate(expense)
    }

    /// Lists, search, calendar and detail views use this; totals keep the
    /// raw list so private spend still counts.
    func visible(_ expenses: [Expense]) -> [Expense] {
        guard !scope.isEmpty || expenses.contains(where: \.isPrivate) else { return expenses }
        return expenses.filter { !isHiddenFromMainViews($0) }
    }

    /// The "Private" line for a set of expenses: what `visible` removed.
    func privateAggregate(_ expenses: [Expense]) -> PrivateAggregate {
        guard !scope.isEmpty || expenses.contains(where: \.isPrivate) else { return .none }
        let hidden = expenses.filter { isHiddenFromMainViews($0) }
        return PrivacyFilter.aggregate(hidden, amount: \.spendAmount)
    }

    /// `visible` and `privateAggregate` of an already filtered list, in one pass.
    func split(_ expenses: some Sequence<Expense>) -> (visible: [Expense], hidden: PrivateAggregate) {
        var visible: [Expense] = []
        var hidden: [Expense] = []
        for expense in expenses {
            if isHiddenFromMainViews(expense) { hidden.append(expense) } else { visible.append(expense) }
        }
        return (visible, hidden.isEmpty ? .none : PrivacyFilter.aggregate(hidden, amount: \.spendAmount))
    }

    func visibleAccounts(_ accounts: [Account]) -> [Account] {
        accounts.filter { !$0.isVault }
    }

    func visibleCategories(_ categories: [Category]) -> [Category] {
        privateRevealed ? categories : categories.filter { !$0.isPrivate }
    }
}
