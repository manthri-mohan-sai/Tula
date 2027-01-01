//
//  EntitlementsStore.swift
//  Tula
//
//  Single source of truth for "what may the user do?" in the app. Views ask
//  `access(_:)`, `limit(_:current:)`, `statsAccess(...)` — never the plan.
//
//  Sources, in order of authority:
//   1. The server (`getEntitlements`), cached in the Keychain with the
//      fetch time and resolved with the contract's offline rules.
//   2. RevenueCat's local CustomerInfo, which may *upgrade* the cached
//      answer instantly after a purchase until the server catches up.
//   3. Free.
//  Every change is mirrored to the App Group for the share extension.
//

import Foundation
import Observation

@MainActor
@Observable
final class EntitlementsStore {
    static let shared = EntitlementsStore()

    /// Last server answer (or Free before the first one).
    private(set) var server: Entitlements = .free
    private(set) var lastServerRefresh: Date?
    private(set) var storePlan: PlanTier?
    private(set) var isRefreshing = false
    private(set) var lastError: BackendError?
    /// Developer tool (Settings › Plan, DEBUG builds only).
    private(set) var debugPlanOverride: PlanTier?

    @ObservationIgnored private var backend: TulaBackend?
    @ObservationIgnored private let keychain: KeychainStore
    private static let cacheAccount = "entitlements.v1"

    private init(keychain: KeychainStore = .plans) {
        self.keychain = keychain
        loadCache()
        publish()
    }

    func attach(backend: TulaBackend) {
        self.backend = backend
    }

    // MARK: Effective entitlements

    /// What the app gates on right now.
    var current: Entitlements {
        var effective: Entitlements
        if let fetched = lastServerRefresh {
            effective = server.resolvedOffline(cachedAt: fetched) ?? Self.freeKeepingIdentity(server)
        } else {
            effective = server
        }
        effective = effective.merged(withStorePlan: storePlan)
        if let override = debugPlanOverride {
            var simulated = Entitlements.local(plan: override, source: .override)
            simulated.tulaId = effective.tulaId
            simulated.trial = effective.trial
            simulated.usage = effective.usage
            effective = simulated
        }
        return effective
    }

    /// True once any server answer has been received (now or cached).
    var hasServerData: Bool { lastServerRefresh != nil }

    func access(_ feature: PlanFeature) -> PlanAccess {
        current.access(feature)
    }

    func limit(_ resource: LimitedResource, current count: Int) -> PlanAccess {
        current.limit(resource, current: count)
    }

    func statsAccess(periodStart: Date) -> PlanAccess {
        current.statsAccess(periodStart: periodStart)
    }

    func themeAccess(presetID: String, defaultPresetID: String) -> PlanAccess {
        current.themeAccess(presetID: presetID, defaultPresetID: defaultPresetID)
    }

    var insightCardLimit: Int? { current.insightCardLimit }

    /// Items beyond the Free cap after a downgrade (read-only, never deleted).
    func pausedIDs(_ resource: LimitedResource, items: [(id: UUID, createdAt: Date)]) -> Set<UUID> {
        PlanLimitPolicy.pausedIDs(items, limit: current.limits.value(for: resource))
    }

    // MARK: Updates

    /// - Parameter force: asks the server to re-read RevenueCat (after a
    ///   purchase or restore).
    func refresh(force: Bool = false) async {
        guard let backend, backend.isConfigured, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let fresh = try await backend.getEntitlements(refresh: force)
            accept(fresh)
            // Missing means the server couldn't read them this time, not that there are none.
            if let messages = fresh.messages { AppMessageCenter.shared.update(messages) }
            PushCenter.shared.accountLoaded()
            AppMessageCenter.shared.sendEvents()
            UsageCounter.send()
        } catch let error as BackendError {
            lastError = error
            publish()
        } catch {
            lastError = .other(error.localizedDescription)
            publish()
        }
        AppMessageCenter.shared.refreshed()
    }

    /// Server answers from `getEntitlements`, `startTrial` and `redeemCode`.
    func accept(_ entitlements: Entitlements, fetchedAt: Date = .now) {
        server = entitlements
        lastServerRefresh = fetchedAt
        lastError = nil
        saveCache()
        publish()
        if let reportEmail = entitlements.reportEmail {
            MonthlyReportCenter.shared.applyServerEmailSetting(reportEmail)
        }
    }

    func applyStorePlan(_ plan: PlanTier?) {
        storePlan = plan
        publish()
    }

    func applyUsage(_ usage: PlanUsage) {
        server.usage = server.usage.merging(usage)
        saveCache()
        publish()
    }

    func setDebugPlanOverride(_ plan: PlanTier?) {
        debugPlanOverride = plan
        publish()
    }

    /// Account deletion: forget everything.
    func reset() {
        server = .free
        lastServerRefresh = nil
        storePlan = nil
        debugPlanOverride = nil
        lastError = nil
        keychain.remove(Self.cacheAccount)
        EntitlementsMirror.clear()
        AppMessageCenter.shared.reset()
        publish()
    }

    // MARK: Persistence

    private struct CacheRecord: Codable {
        var entitlements: Entitlements
        var fetchedAt: Date
    }

    private func loadCache() {
        guard let data = keychain.data(for: Self.cacheAccount),
              let record = try? Entitlements.makeDecoder().decode(CacheRecord.self, from: data)
        else { return }
        server = record.entitlements
        lastServerRefresh = record.fetchedAt
    }

    private func saveCache() {
        guard let fetchedAt = lastServerRefresh else { return }
        let record = CacheRecord(entitlements: server, fetchedAt: fetchedAt)
        guard let data = try? Entitlements.makeEncoder().encode(record) else { return }
        keychain.set(data, for: Self.cacheAccount)
    }

    private func publish() {
        // A locally seen store plan is "fresh" by definition; otherwise the
        // mirror ages with the server answer it was derived from.
        let savedAt = (storePlan != nil || debugPlanOverride != nil) ? Date.now : (lastServerRefresh ?? .now)
        EntitlementsMirror.save(current, at: savedAt)
    }

    private static func freeKeepingIdentity(_ stale: Entitlements) -> Entitlements {
        var free = Entitlements.free
        free.tulaId = stale.tulaId
        return free
    }
}
