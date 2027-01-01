//
//  Entitlements.swift
//  Tula
//
//  Plan model shared by the main app and the TulaShare extension. Pure value
//  types: no Firebase, no RevenueCat, no SwiftUI. The server computes the
//  effective plan (CONTRACT.md "Effective entitlement"); this file decodes it,
//  answers gating questions, and applies the offline cache rules.
//
//  XCODE TARGET MEMBERSHIP: Tula + TulaShare (SmartExpenseParser, which the
//  share extension compiles, routes AI calls by plan).
//

import Foundation

// MARK: - Plan tier

/// Plans in ascending order. `pro` implies everything in `plus`.
nonisolated enum PlanTier: String, Codable, CaseIterable, Comparable, Sendable {
    case free, plus, pro

    private var rank: Int {
        switch self {
        case .free: return 0
        case .plus: return 1
        case .pro: return 2
        }
    }

    static func < (lhs: PlanTier, rhs: PlanTier) -> Bool { lhs.rank < rhs.rank }

    var displayName: String {
        switch self {
        case .free: return "Free"
        case .plus: return "Plus"
        case .pro: return "Pro"
        }
    }
}

/// Server feature flags (`getEntitlements.features`). Only enabled features
/// are listed by the server.
nonisolated enum PlanFeature: String, Codable, CaseIterable, Sendable {
    case byok
    case pdfExport
    case themes
    case onDeviceScanFallback
    case scanCloud
    case receiptItems
    case tulaAi
    case aiReview
    /// Mark expenses, categories and merchants private; "include private
    /// items" options for export and the monthly report.
    case privateExpenses
    case privateVault
    /// Lend & borrow ledgers: recording new money lent or borrowed. Existing
    /// ledgers stay readable and repayable on every plan.
    case lendBorrow
    /// New cloud backups (contract v2.7). Restoring and deleting existing
    /// ones stay open on every plan.
    case cloudBackup
    /// Encrypted sync across devices (contract v2.8, beta).
    case cloudSync
    /// Warranties and more than `RenewalRules.freeActive` active renewals.
    /// App-side only, derived from the plan (Android `Feature.RENEWALS`).
    case renewals

    /// Cheapest plan that unlocks the feature — drives upsell copy.
    var minimumPlan: PlanTier {
        switch self {
        case .byok, .pdfExport, .themes, .onDeviceScanFallback, .scanCloud, .receiptItems, .tulaAi,
             .lendBorrow, .cloudBackup, .renewals:
            return .plus
        case .aiReview, .privateExpenses, .privateVault, .cloudSync:
            return .pro
        }
    }

    /// Device-only features the plan implies even when the server's feature
    /// list predates them (nothing server-side depends on them).
    var isImpliedByPlan: Bool {
        switch self {
        case .privateExpenses, .privateVault, .lendBorrow, .renewals: return true
        default: return false
        }
    }
}

nonisolated enum EntitlementSource: String, Codable, Sendable {
    case store, override, trial, promo, free
}

/// Countable resources with a Free cap.
nonisolated enum LimitedResource: String, CaseIterable, Sendable {
    case accounts, budgets, recurring
}

// MARK: - Limits / usage / trial

nonisolated struct PlanLimits: Codable, Equatable, Sendable {
    static let unlimited = -1

    var accounts: Int
    var budgets: Int
    var recurring: Int
    var statsMonths: Int
    /// Monthly scans; the daily cap and a hidden monthly budget bound them too.
    var scanPerMonth: Int
    var scanPerDay: Int
    /// AI actions: text and voice entries.
    var aiCreditsPerMonth: Int
    var aiPerDay: Int

    static let free = PlanLimits(accounts: 3, budgets: 3, recurring: 5, statsMonths: 3,
                                 scanPerMonth: 0, scanPerDay: 0, aiCreditsPerMonth: 0, aiPerDay: 0)
    static let plus = PlanLimits(accounts: -1, budgets: -1, recurring: -1, statsMonths: -1,
                                 scanPerMonth: 30, scanPerDay: 3, aiCreditsPerMonth: 40, aiPerDay: 5)
    static let pro = PlanLimits(accounts: -1, budgets: -1, recurring: -1, statsMonths: -1,
                                scanPerMonth: 100, scanPerDay: 5, aiCreditsPerMonth: 100, aiPerDay: 15)
    /// Pro while it comes from the free trial.
    static let trial = PlanLimits(accounts: -1, budgets: -1, recurring: -1, statsMonths: -1,
                                  scanPerMonth: 10, scanPerDay: 5, aiCreditsPerMonth: 30, aiPerDay: 15)

    static func defaults(for plan: PlanTier) -> PlanLimits {
        switch plan {
        case .free: return .free
        case .plus: return .plus
        case .pro: return .pro
        }
    }

    init(accounts: Int, budgets: Int, recurring: Int, statsMonths: Int,
         scanPerMonth: Int, scanPerDay: Int, aiCreditsPerMonth: Int, aiPerDay: Int) {
        self.accounts = accounts
        self.budgets = budgets
        self.recurring = recurring
        self.statsMonths = statsMonths
        self.scanPerMonth = scanPerMonth
        self.scanPerDay = scanPerDay
        self.aiCreditsPerMonth = aiCreditsPerMonth
        self.aiPerDay = aiPerDay
    }

    /// Missing keys fall back to the Free value so a partial payload can
    /// never grant more than Free.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let free = PlanLimits.free
        accounts = try c.decodeIfPresent(Int.self, forKey: .accounts) ?? free.accounts
        budgets = try c.decodeIfPresent(Int.self, forKey: .budgets) ?? free.budgets
        recurring = try c.decodeIfPresent(Int.self, forKey: .recurring) ?? free.recurring
        statsMonths = try c.decodeIfPresent(Int.self, forKey: .statsMonths) ?? free.statsMonths
        scanPerMonth = try c.decodeIfPresent(Int.self, forKey: .scanPerMonth) ?? free.scanPerMonth
        aiCreditsPerMonth = try c.decodeIfPresent(Int.self, forKey: .aiCreditsPerMonth) ?? free.aiCreditsPerMonth
        // Servers before contract v2.2 sent no daily caps: treat as uncapped per day.
        scanPerDay = try c.decodeIfPresent(Int.self, forKey: .scanPerDay) ?? (scanPerMonth == 0 ? 0 : -1)
        aiPerDay = try c.decodeIfPresent(Int.self, forKey: .aiPerDay) ?? (aiCreditsPerMonth == 0 ? 0 : -1)
    }

    func value(for resource: LimitedResource) -> Int {
        switch resource {
        case .accounts: return accounts
        case .budgets: return budgets
        case .recurring: return recurring
        }
    }
}

nonisolated struct PlanUsage: Codable, Equatable, Sendable {
    nonisolated struct Today: Codable, Equatable, Sendable {
        var scans: Int
        var aiCredits: Int

        static let zero = Today(scans: 0, aiCredits: 0)
    }

    var month: String
    var scans: Int
    var aiCredits: Int
    /// Current UTC day (the server's daily caps reset at 00:00 UTC).
    var today: Today
    /// Share of the hidden monthly AI allowance used, 0-100.
    var fairUsePct: Int

    static let empty = PlanUsage(month: "", scans: 0, aiCredits: 0)
    /// Meters for the hidden allowance appear from this percentage.
    static let fairUseMeterFrom = 70

    init(month: String, scans: Int, aiCredits: Int, today: Today = .zero, fairUsePct: Int = 0) {
        self.month = month
        self.scans = scans
        self.aiCredits = aiCredits
        self.today = today
        self.fairUsePct = fairUsePct
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        month = try c.decodeIfPresent(String.self, forKey: .month) ?? ""
        scans = try c.decodeIfPresent(Int.self, forKey: .scans) ?? 0
        aiCredits = try c.decodeIfPresent(Int.self, forKey: .aiCredits) ?? 0
        today = try c.decodeIfPresent(Today.self, forKey: .today) ?? .zero
        fairUsePct = try c.decodeIfPresent(Int.self, forKey: .fairUsePct) ?? 0
    }

    /// Folds in the month totals an `ai` reply carries. Today's counts move
    /// by the same amount; the next `getEntitlements` corrects any drift.
    func merging(_ reply: PlanUsage) -> PlanUsage {
        guard reply.month.isEmpty || reply.month == month || month.isEmpty else { return reply }
        var merged = self
        merged.today.scans += max(0, reply.scans - scans)
        merged.today.aiCredits += max(0, reply.aiCredits - aiCredits)
        merged.scans = reply.scans
        merged.aiCredits = reply.aiCredits
        if !reply.month.isEmpty { merged.month = reply.month }
        return merged
    }

    var showsFairUseMeter: Bool { fairUsePct >= Self.fairUseMeterFrom }
}

nonisolated struct TrialStatus: Codable, Equatable, Sendable {
    var eligible: Bool
    var endsAt: Date?
    var used: Bool
    /// Contract v1.1: end of a redeemed launch promo, if any.
    var promoEndsAt: Date?

    static let unknown = TrialStatus(eligible: false, endsAt: nil, used: false, promoEndsAt: nil)

    init(eligible: Bool, endsAt: Date?, used: Bool, promoEndsAt: Date?) {
        self.eligible = eligible
        self.endsAt = endsAt
        self.used = used
        self.promoEndsAt = promoEndsAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        eligible = try c.decodeIfPresent(Bool.self, forKey: .eligible) ?? false
        endsAt = try c.decodeIfPresent(Date.self, forKey: .endsAt)
        used = try c.decodeIfPresent(Bool.self, forKey: .used) ?? false
        promoEndsAt = try c.decodeIfPresent(Date.self, forKey: .promoEndsAt)
    }
}

/// `getEntitlements.reportEmail` (CONTRACT.md v1.3).
nonisolated struct ReportEmailStatus: Codable, Equatable, Sendable {
    var enabled: Bool
    var email: String?
    /// The locked PDF goes with it. Nil from servers that don't know about it.
    var statement: Bool?
    /// A month the server wants again, whatever this iPhone sent before.
    var resend: String?

    init(enabled: Bool, email: String?, statement: Bool? = nil) {
        self.enabled = enabled
        self.email = email
        self.statement = statement
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        email = try c.decodeIfPresent(String.self, forKey: .email)
        statement = try c.decodeIfPresent(Bool.self, forKey: .statement)
        resend = try c.decodeIfPresent(String.self, forKey: .resend)
    }
}

// MARK: - Access result

/// Answer to "may the user do X right now?". Views switch on this; they never
/// look at the plan themselves.
nonisolated enum PlanAccess: Equatable, Sendable {
    case granted
    /// At (or past) a countable Free cap. Existing items keep working.
    case softLimit(used: Int, max: Int)
    /// Not available on the current plan.
    case locked(requires: PlanTier)
    /// Visible but blurred/teased (e.g. stats older than the Free window).
    case preview(requires: PlanTier)

    var isGranted: Bool { self == .granted }

    var requiredPlan: PlanTier? {
        switch self {
        case .granted, .softLimit: return nil
        case .locked(let plan), .preview(let plan): return plan
        }
    }
}

// MARK: - Entitlements

nonisolated struct Entitlements: Codable, Equatable, Sendable {
    var plan: PlanTier
    var source: EntitlementSource
    var expiresAt: Date?
    var trial: TrialStatus
    var limits: PlanLimits
    var usage: PlanUsage
    var features: Set<PlanFeature>
    var tulaId: String?
    var serverTime: Date?
    /// Monthly report email opt-in; nil when the server didn't say.
    var reportEmail: ReportEmailStatus?
    /// Tells support which account wrote, without the Tula ID: that opens the emailed statements.
    var helpCode: String?
    /// Banners for Home; nil when the server didn't say. Not saved with the plan: they're asked for at every launch.
    var messages: [AppMessage]?

    /// Cached server answers older than this are not trusted offline
    /// (CONTRACT.md: "cache older than 7 days falls back to ... free").
    static let cacheMaxAge: TimeInterval = 7 * 24 * 60 * 60

    /// Insights shown on Free (CONTRACT.md "Insights carousel: 2 cards").
    static let freeInsightCards = 2

    static let free = Entitlements.local(plan: .free, source: .free)

    init(plan: PlanTier, source: EntitlementSource, expiresAt: Date?, trial: TrialStatus,
         limits: PlanLimits, usage: PlanUsage, features: Set<PlanFeature>,
         tulaId: String?, serverTime: Date?) {
        self.plan = plan
        self.source = source
        self.expiresAt = expiresAt
        self.trial = trial
        self.limits = limits
        self.usage = usage
        self.features = features
        self.tulaId = tulaId
        self.serverTime = serverTime
        self.reportEmail = nil
        self.helpCode = nil
        self.messages = nil
    }

    /// Entitlements synthesised on device (RevenueCat-only or fallback),
    /// using the contract's per-plan defaults.
    static func local(plan: PlanTier, source: EntitlementSource, expiresAt: Date? = nil) -> Entitlements {
        Entitlements(plan: plan, source: source, expiresAt: expiresAt, trial: .unknown,
                     limits: plan == .pro && source == .trial ? .trial : .defaults(for: plan), usage: .empty,
                     features: defaultFeatures(for: plan), tulaId: nil, serverTime: nil)
    }

    static func defaultFeatures(for plan: PlanTier) -> Set<PlanFeature> {
        switch plan {
        case .free: return []
        case .plus: return [.byok, .pdfExport, .scanCloud, .receiptItems, .tulaAi, .cloudBackup]
        case .pro: return [.byok, .pdfExport, .scanCloud, .receiptItems, .tulaAi, .cloudBackup,
                           .aiReview, .privateExpenses, .privateVault, .cloudSync]
        }
    }

    // MARK: Codable (lenient)

    private enum CodingKeys: String, CodingKey {
        case plan, source, expiresAt, trial, limits, usage, features, tulaId, serverTime, reportEmail, helpCode, messages
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let planRaw = try c.decodeIfPresent(String.self, forKey: .plan) ?? PlanTier.free.rawValue
        plan = PlanTier(rawValue: planRaw) ?? .free
        let sourceRaw = try c.decodeIfPresent(String.self, forKey: .source) ?? EntitlementSource.free.rawValue
        source = EntitlementSource(rawValue: sourceRaw) ?? .free
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
        trial = try c.decodeIfPresent(TrialStatus.self, forKey: .trial) ?? .unknown
        limits = try c.decodeIfPresent(PlanLimits.self, forKey: .limits) ?? .defaults(for: plan)
        usage = try c.decodeIfPresent(PlanUsage.self, forKey: .usage) ?? .empty
        // Unknown feature strings (added server-side later) are ignored.
        let rawFeatures = try c.decodeIfPresent([String].self, forKey: .features) ?? []
        features = Set(rawFeatures.compactMap(PlanFeature.init(rawValue:)))
        tulaId = try c.decodeIfPresent(String.self, forKey: .tulaId)
        serverTime = try c.decodeIfPresent(Date.self, forKey: .serverTime)
        reportEmail = try c.decodeIfPresent(ReportEmailStatus.self, forKey: .reportEmail)
        helpCode = try? c.decodeIfPresent(String.self, forKey: .helpCode)
        messages = (try? c.decodeIfPresent([AppMessage.Entry].self, forKey: .messages))?.compactMap(\.message)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(plan.rawValue, forKey: .plan)
        try c.encode(source.rawValue, forKey: .source)
        try c.encodeIfPresent(expiresAt, forKey: .expiresAt)
        try c.encode(trial, forKey: .trial)
        try c.encode(limits, forKey: .limits)
        try c.encode(usage, forKey: .usage)
        try c.encode(features.map(\.rawValue).sorted(), forKey: .features)
        try c.encodeIfPresent(tulaId, forKey: .tulaId)
        try c.encodeIfPresent(serverTime, forKey: .serverTime)
        try c.encodeIfPresent(reportEmail, forKey: .reportEmail)
        try c.encodeIfPresent(helpCode, forKey: .helpCode)
    }

    /// The contract encodes timestamps as epoch milliseconds.
    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }

    /// Decodes the Firebase callable result (`HTTPSCallableResult.data`, an
    /// `NSDictionary` of Foundation values).
    static func decode(jsonObject: Any) throws -> Entitlements {
        let data = try JSONSerialization.data(withJSONObject: jsonObject)
        return try makeDecoder().decode(Entitlements.self, from: data)
    }

    // MARK: Gating

    func access(_ feature: PlanFeature) -> PlanAccess {
        if features.contains(feature) { return .granted }
        if feature.isImpliedByPlan && plan >= feature.minimumPlan { return .granted }
        return .locked(requires: feature.minimumPlan)
    }

    /// Whether one more item of `resource` may be created. `current` is the
    /// number the user already has.
    func limit(_ resource: LimitedResource, current: Int) -> PlanAccess {
        let max = limits.value(for: resource)
        if max < 0 || current < max { return .granted }
        return .softLimit(used: current, max: max)
    }

    /// Free keeps the current month plus the previous `statsMonths - 1`
    /// months; anything that starts earlier is a blurred preview.
    func statsAccess(periodStart: Date, now: Date = .now, calendar: Calendar = .current) -> PlanAccess {
        guard limits.statsMonths >= 0 else { return .granted }
        guard let cutoff = Self.statsCutoff(months: limits.statsMonths, now: now, calendar: calendar)
        else { return .granted }
        return periodStart < cutoff ? .preview(requires: .plus) : .granted
    }

    static func statsCutoff(months: Int, now: Date, calendar: Calendar) -> Date? {
        guard let thisMonth = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
        return calendar.date(byAdding: .month, value: -max(months - 1, 0), to: thisMonth)
    }

    /// Number of insight cards to show, or nil for all.
    var insightCardLimit: Int? {
        plan >= .plus ? nil : Self.freeInsightCards
    }

    /// Themes and alternate icons: only the default preset on Free.
    func themeAccess(presetID: String, defaultPresetID: String) -> PlanAccess {
        presetID == defaultPresetID ? .granted : access(.themes)
    }

    /// End of the active time-boxed grant (trial or promo), if the user is
    /// currently on one. Drives the trial-ending notification and sheet.
    var timeBoxedGrantEnd: Date? {
        guard source == .trial || source == .promo else { return nil }
        let ends = [trial.endsAt, trial.promoEndsAt, expiresAt].compactMap { $0 }
        return ends.max()
    }

    // MARK: Offline rules

    /// Applies the contract's offline rules to a cached server answer.
    /// Returns nil when the cache is too old to trust (caller falls back to
    /// the RevenueCat SDK's local CustomerInfo, else Free).
    func resolvedOffline(cachedAt: Date, now: Date = .now) -> Entitlements? {
        guard now.timeIntervalSince(cachedAt) <= Self.cacheMaxAge else { return nil }
        if plan != .free, let expiresAt, now >= expiresAt {
            var lapsed = Entitlements.local(plan: .free, source: .free)
            lapsed.trial = trial
            lapsed.usage = usage
            lapsed.tulaId = tulaId
            return lapsed
        }
        return self
    }

    /// Instant post-purchase UI: a store plan seen locally (RevenueCat
    /// CustomerInfo) upgrades the cached answer until the server catches up.
    /// Never downgrades — the server value wins on the next refresh.
    func merged(withStorePlan storePlan: PlanTier?) -> Entitlements {
        guard let storePlan, storePlan > plan else { return self }
        var upgraded = Entitlements.local(plan: storePlan, source: .store)
        upgraded.trial = trial
        upgraded.usage = usage
        upgraded.tulaId = tulaId
        return upgraded
    }
}

// MARK: - Downgrade policy

nonisolated enum PlanLimitPolicy {
    /// Items beyond a Free cap after a downgrade: the oldest `limit` items stay
    /// editable, newer ones become read-only ("Paused · Plus"). Nothing is
    /// ever deleted. A negative limit means unlimited.
    static func pausedIDs<ID: Hashable>(_ items: [(id: ID, createdAt: Date)], limit: Int) -> Set<ID> {
        guard limit >= 0, items.count > limit else { return [] }
        let ordered = items.sorted { lhs, rhs in lhs.createdAt < rhs.createdAt }
        return Set(ordered.dropFirst(limit).map(\.id))
    }
}

// MARK: - Shared mirror (App Group)

/// A non-secret copy of the effective entitlements in the App Group so the
/// share extension routes AI calls by the same plan. The authoritative cache
/// lives in the main app's Keychain (`EntitlementsStore`).
nonisolated enum EntitlementsMirror {
    private static let appGroupID = WidgetStorage.appGroupID
    private static let dataKey = "plans.entitlementsMirror"
    private static let savedAtKey = "plans.entitlementsMirrorSavedAt"

    static func save(_ entitlements: Entitlements, at date: Date = .now) {
        guard let defaults = UserDefaults(suiteName: appGroupID),
              let data = try? Entitlements.makeEncoder().encode(entitlements) else { return }
        defaults.set(data, forKey: dataKey)
        defaults.set(date.timeIntervalSince1970, forKey: savedAtKey)
    }

    /// Effective entitlements as last written by the main app, with the
    /// offline rules applied. Free when nothing usable is stored.
    static func current(now: Date = .now) -> Entitlements {
        guard let defaults = UserDefaults(suiteName: appGroupID),
              let data = defaults.data(forKey: dataKey),
              let stored = try? Entitlements.makeDecoder().decode(Entitlements.self, from: data)
        else { return .free }
        let savedAt = Date(timeIntervalSince1970: defaults.double(forKey: savedAtKey))
        return stored.resolvedOffline(cachedAt: savedAt, now: now) ?? .free
    }

    static func clear() {
        let defaults = UserDefaults(suiteName: appGroupID)
        defaults?.removeObject(forKey: dataKey)
        defaults?.removeObject(forKey: savedAtKey)
    }
}

// MARK: - Tula ID

/// Short support id: first 8 characters of the Firebase uid, upper-cased,
/// grouped `XXXX-XXXX` (CONTRACT.md "Identity"). Used to grant overrides.
nonisolated enum TulaID {
    static func format(uid: String) -> String? {
        let head = String(uid.prefix(8)).uppercased()
        guard head.count == 8 else { return nil }
        return "\(head.prefix(4))-\(head.suffix(4))"
    }
}
