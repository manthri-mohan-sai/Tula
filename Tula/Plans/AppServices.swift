//
//  AppServices.swift
//  Tula
//
//  Launch orchestration for identity, purchases, entitlements and trial.
//  Nothing here blocks the UI: logging works from the first frame on Free
//  while sign-in and the entitlement refresh happen in the background.
//
//  Started from `TulaAppDelegate.application(_:didFinishLaunchingWithOptions:)`
//  right after `FirebaseBootstrap.configureIfPossible()`.
//

import Foundation
import Observation

@MainActor
@Observable
final class AppServices {
    static let shared = AppServices()

    let backend: TulaBackend
    let entitlements = EntitlementsStore.shared
    let purchases = PurchasesService.shared
    private let trial = TrialManager.shared

    private(set) var account: AccountSummary = .signedOut
    /// Trial / promo ending sheet waiting to be shown by `RootTabView`.
    private(set) var pendingGrantEnding: GrantEnding?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var lastForegroundRefresh: Date?
    private static let foregroundRefreshInterval: TimeInterval = 5 * 60

    private init() {
        backend = TulaBackendFactory.make()
        entitlements.attach(backend: backend)
        purchases.onStorePlanChange = { plan in
            EntitlementsStore.shared.applyStorePlan(plan)
            // Ask the server to re-read RevenueCat now rather than waiting
            // for the webhook (CONTRACT.md v1.2 `refresh: true`).
            Task { @MainActor in
                await AppServices.shared.refreshEntitlements(force: true)
            }
        }
        installAIBridge()
    }

    var isOnlineServicesAvailable: Bool { backend.isConfigured }

    /// Tula ID for Settings › Account. Prefers the server's value.
    var tulaID: String? {
        entitlements.current.tulaId ?? account.uid.flatMap(TulaID.format(uid:))
    }

    // MARK: Launch / foreground

    func start() {
        guard !started else { return }
        started = true
        PushCenter.shared.start()
        Task { await bootstrap() }
    }

    private func bootstrap() async {
        var uid: String?
        if backend.isConfigured {
            uid = try? await backend.ensureSignedIn()
            await relayAppCheckToken()
        }
        account = backend.accountSummary
        await syncName()
        purchases.configureIfPossible(appUserID: uid)
        if let uid {
            await purchases.logIn(uid)
        }
        await entitlements.refresh()
        await trial.startIfNeeded(backend: backend, store: entitlements)
        lastForegroundRefresh = .now
        entitlementsDidChange()
        await syncName(refresh: true)
    }

    func handleBecameActive() {
        guard started else { return }
        // Every foreground, not throttled: the share extension can use
        // Tula AI only while the token copied here is still valid.
        if backend.isConfigured {
            Task { await relayAppCheckToken() }
        }
        if let last = lastForegroundRefresh,
           Date.now.timeIntervalSince(last) < Self.foregroundRefreshInterval {
            entitlementsDidChange()
            return
        }
        lastForegroundRefresh = .now
        Task {
            if backend.isConfigured, account.uid == nil {
                _ = try? await backend.ensureSignedIn()
                account = backend.accountSummary
            }
            await entitlements.refresh()
            if !trial.hasResolvedStart {
                await trial.startIfNeeded(backend: backend, store: entitlements)
            }
            entitlementsDidChange()
            await syncName(refresh: true)
        }
    }

    func refreshEntitlements(force: Bool = false) async {
        await entitlements.refresh(force: force)
        entitlementsDidChange()
    }

    /// Re-evaluates reminder notification and the last-day sheet.
    func entitlementsDidChange() {
        let hasStorePlan = purchases.storePlan != nil
        trial.track(entitlements.current, hasStorePlan: hasStorePlan, upgradePrice: Self.proYearlyPriceLine())
        if pendingGrantEnding == nil {
            pendingGrantEnding = trial.pendingSheet(hasStorePlan: hasStorePlan)
        }
        // Sign-in, sign-out and plan changes all land here.
        CloudSyncCenter.shared.accountOrPlanChanged()
    }

    func dismissGrantEnding() {
        if let ending = pendingGrantEnding {
            trial.markSheetShown(ending)
        }
        pendingGrantEnding = nil
    }

    /// "₹1,299/yr", or the intro price "for the first year" when an offer applies.
    static func proYearlyPriceLine() -> String {
        guard let pro = PurchasesService.shared.package(.proYearly) else { return "₹1,299/yr" }
        if let intro = pro.intro {
            return "\(intro.localizedPrice) for the first year"
        }
        return "\(pro.localizedPrice)/yr"
    }

    // MARK: Identity

    func signInWithApple(idToken: String, rawNonce: String,
                         fullName: PersonNameComponents?) async throws -> SignInOutcome {
        // Apple shares the name on the first sign-in only.
        UserName.adopt(fullName?.givenName)
        UserName.adoptLast(fullName?.familyName)
        return try await completeSignIn(backend.signInWithApple(idToken: idToken, rawNonce: rawNonce, fullName: fullName))
    }

    func signInWithGoogle(idToken: String, accessToken: String) async throws -> SignInOutcome {
        try await completeSignIn(backend.signInWithGoogle(idToken: idToken, accessToken: accessToken))
    }

    func reauthenticateApple(idToken: String, rawNonce: String) async -> Bool {
        await backend.reauthenticateApple(idToken: idToken, rawNonce: rawNonce)
    }

    func reauthenticateGoogle(idToken: String, accessToken: String) async -> Bool {
        await backend.reauthenticateGoogle(idToken: idToken, accessToken: accessToken)
    }

    private func completeSignIn(_ outcome: SignInOutcome) async -> SignInOutcome {
        account = backend.accountSummary
        await syncName()
        switch outcome {
        case .linked(let uid), .switchedToExisting(let uid):
            await purchases.logIn(uid)
        }
        if case .switchedToExisting = outcome {
            // Different uid: the cached plan belonged to the old one.
            entitlements.reset()
        }
        await refreshEntitlements()
        return outcome
    }

    /// Keeps the profile name the same on every phone signed in to the
    /// account (see `UserName.reconcile`). `refresh` asks the server for the
    /// account first; without it only the cached account is compared.
    /// Best effort: the name always stays on this phone.
    func syncName(refresh: Bool = false) async {
        guard account.isSignedIn, let uid = account.uid else { return }
        if refresh {
            await backend.reloadAccount()
            account = backend.accountSummary
        }
        let defaults = UserDefaults.standard
        let syncedKey = UserName.syncedKeyPrefix + uid
        let local = UserName.fullName(first: defaults.string(forKey: UserName.key) ?? "",
                                      last: defaults.string(forKey: UserName.lastKey) ?? "")
        let trimmed = account.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let accountName = trimmed.isEmpty ? nil : trimmed
        switch UserName.reconcile(local: local, account: accountName,
                                  lastSynced: defaults.string(forKey: syncedKey)) {
        case .inSync:
            defaults.set(local, forKey: syncedKey)
        case .adopt(let name):
            UserName.replace(with: name)
            defaults.set(name, forKey: syncedKey)
        case .push(let name):
            try? await backend.setDisplayName(name)
            account = backend.accountSummary
            // Only once the account really has it; a failed save is retried on the next sync.
            if account.displayName == name { defaults.set(name, forKey: syncedKey) }
        }
    }

    /// Signs out of the linked account and continues as a fresh anonymous
    /// user. Local data on this device is untouched.
    func signOut() async throws {
        await PushCenter.shared.unregister()
        try backend.signOut()
        GoogleSignInFlow.signOut()
        await purchases.logOut()
        entitlements.reset()
        account = .signedOut
        if backend.isConfigured, let uid = try? await backend.ensureSignedIn() {
            account = backend.accountSummary
            await purchases.logIn(uid)
        }
        await refreshEntitlements()
    }

    // MARK: Promo codes (CONTRACT.md v1.1)

    func redeem(code: String) async throws -> Entitlements {
        guard backend.isConfigured else { throw BackendError.notConfigured }
        guard let token = await DeviceIdentity.deviceCheckToken() else {
            throw BackendError.permissionDenied(reason: "device")
        }
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let result = try await backend.redeemCode(normalized, deviceToken: token, installId: DeviceIdentity.installId)
        entitlements.accept(result)
        entitlementsDidChange()
        return result
    }

    // MARK: Account deletion

    /// After a local wipe: forget in-memory state and start over as a new
    /// anonymous user (the server keeps the trial device marker).
    func restartAfterDeletion() async {
        entitlements.reset()
        pendingGrantEnding = nil
        account = .signedOut
        started = false
        lastForegroundRefresh = nil
        installAIBridge()
        MonthlyReportCenter.shared.reload()
        start()
    }

    // MARK: AI bridge

    private func relayAppCheckToken() async {
        #if canImport(FirebaseAppCheck) && canImport(FirebaseCore)
        await RelayedAppCheckToken.publish()
        #endif
    }

    private func installAIBridge() {
        if backend.isConfigured {
            let backend = self.backend
            TulaAIBridge.transport = TulaAITransport { request in
                try await backend.ai(request)
            }
        } else {
            TulaAIBridge.transport = nil
        }
        TulaAIBridge.onUsage = { usage in
            Task { @MainActor in
                EntitlementsStore.shared.applyUsage(usage)
            }
        }
        TulaAIBridge.onQuotaExhausted = { task, error in
            Task { @MainActor in
                let message = AILimitCopy.notice(task: task, error: error, limits: EntitlementsStore.shared.current.limits)
                AppNoticeCenter.shared.post(message, systemImage: "gauge.with.needle")
            }
        }
    }
}
