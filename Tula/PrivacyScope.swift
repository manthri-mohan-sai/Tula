//
//  PrivacyScope.swift
//  Tula
//
//  Private expenses and the vault: the single decision "is this item
//  private?" plus the settings the share extension and widget refresh need.
//
//  An expense is private when any of these holds:
//    - it was marked private itself (`Expense.isPrivate`),
//    - its category is private (`Category.isPrivate`),
//    - its account is in the vault (`Account.isVault`),
//    - its merchant matches a private merchant rule (`MerchantRule.isPrivate`).
//  Category / merchant / vault privacy therefore covers current and future
//  expenses without copying flags onto each one.
//
//  XCODE TARGET MEMBERSHIP: Tula + TulaShare (WidgetRefresh, FMContextBuilder
//  and CloudAIParser, which the share extension compiles, filter with it).
//

import Foundation
import SwiftData

// MARK: - Settings

nonisolated enum AppLockMode: String, CaseIterable, Codable, Sendable {
    case off
    /// Face ID / Touch ID with the device passcode as fallback.
    case device
    /// Tula's own PIN; device biometrics are never accepted.
    case pinOnly
    /// Biometrics for convenience; the PIN after a cold start once per 24h
    /// and whenever biometric enrollment changed.
    case pinAndBiometrics

    var usesPIN: Bool { self == .pinOnly || self == .pinAndBiometrics }
    var isOn: Bool { self != .off }
}

/// Privacy preferences, stored in the App Group so the share extension and
/// widget follow them. Hide numbers lives in `PrivacyDisplay`.
/// How much a notification may say. Private items stay generic whatever this is.
nonisolated enum NotificationDetail: String, CaseIterable, Sendable {
    /// Amounts, merchants and bill names.
    case show
    /// Same text, but iOS keeps it off the Lock Screen until Face ID
    /// ("Show Previews: When Unlocked"). Tula can't set that for the user,
    /// so Settings checks it and links there.
    case lockScreen
    /// Only what kind of thing happened.
    case hide

    var title: String {
        switch self {
        case .show: "Show"
        case .lockScreen: "Hide on Lock Screen"
        case .hide: "Always hide"
        }
    }
}

nonisolated enum PrivacySettings {
    nonisolated enum Keys {
        static let lockMode = "privacy.lockMode"
        static let autoLockSeconds = "privacy.autoLockSeconds"
        static let shakeToHide = "privacy.shakeToHide"
        static let reportIncludesPrivate = "privacy.reportIncludesPrivate"
        static let migratedLegacyLock = "privacy.migratedLegacyLock"
        static let notificationDetail = "privacy.notificationDetail"
    }

    /// Immediately / 1 min / 5 min / 15 min after backgrounding.
    static let autoLockOptions: [Int] = [0, 60, 300, 900]

    static var defaults: UserDefaults {
        UserDefaults(suiteName: WidgetStorage.appGroupID) ?? .standard
    }

    static var lockMode: AppLockMode {
        get { AppLockMode(rawValue: defaults.string(forKey: Keys.lockMode) ?? "") ?? .off }
        set { defaults.set(newValue.rawValue, forKey: Keys.lockMode) }
    }

    static var autoLockSeconds: Int {
        get { normalizedAutoLock(defaults.integer(forKey: Keys.autoLockSeconds)) }
        set { defaults.set(normalizedAutoLock(newValue), forKey: Keys.autoLockSeconds) }
    }

    static var shakeToHide: Bool {
        get { defaults.bool(forKey: Keys.shakeToHide) }
        set { defaults.set(newValue, forKey: Keys.shakeToHide) }
    }

    /// Pro: the monthly report (screen and email) carries private items as
    /// one "Private" total. Off = excluded.
    static var reportIncludesPrivate: Bool {
        get { defaults.bool(forKey: Keys.reportIncludesPrivate) }
        set { defaults.set(newValue, forKey: Keys.reportIncludesPrivate) }
    }

    static var notificationDetail: NotificationDetail {
        get { NotificationDetail(rawValue: defaults.string(forKey: Keys.notificationDetail) ?? "") ?? .show }
        set { defaults.set(newValue.rawValue, forKey: Keys.notificationDetail) }
    }

    /// Largest allowed option not above `seconds` (legacy 30 min → 15 min).
    static func normalizedAutoLock(_ seconds: Int) -> Int {
        autoLockOptions.last { $0 <= seconds } ?? 0
    }

    /// The old Face ID toggle (`appLockEnabled` / `appLockDelay` in standard
    /// defaults) becomes `.device` with the same delay. Runs once.
    static func migrateLegacyLockIfNeeded(legacy: UserDefaults = .standard) {
        guard !defaults.bool(forKey: Keys.migratedLegacyLock) else { return }
        defaults.set(true, forKey: Keys.migratedLegacyLock)
        guard defaults.string(forKey: Keys.lockMode) == nil else { return }
        if legacy.bool(forKey: "appLockEnabled") {
            lockMode = .device
            autoLockSeconds = legacy.integer(forKey: "appLockDelay")
        }
    }
}

// MARK: - Scope

/// Which categories, accounts and merchants are private. Built from the
/// store by the main app and mirrored to the App Group for processes that
/// shouldn't scan the store (share extension AI prompts).
nonisolated struct PrivacyScope: Codable, Equatable, Sendable {
    var privateCategoryIDs: Set<UUID> = []
    /// Lower-cased names, for redacting cloud-AI prompts that only carry names.
    var privateCategoryNames: Set<String> = []
    var vaultAccountIDs: Set<UUID> = []
    var vaultAccountNames: Set<String> = []
    /// Lower-cased merchant-rule patterns.
    var privateMerchantPatterns: [String] = []

    static let empty = PrivacyScope()

    /// Patterns shorter than this never match (avoids "a" hiding everything).
    static let minimumPatternLength = 3

    var isEmpty: Bool {
        privateCategoryIDs.isEmpty && vaultAccountIDs.isEmpty && privateMerchantPatterns.isEmpty
    }

    /// The one privacy decision. `flagged` is the expense's own mark.
    func isPrivate(flagged: Bool, categoryID: UUID?, accountID: UUID?, merchant: String?) -> Bool {
        if flagged { return true }
        if let categoryID, privateCategoryIDs.contains(categoryID) { return true }
        if let accountID, vaultAccountIDs.contains(accountID) { return true }
        return merchantIsPrivate(merchant)
    }

    func merchantIsPrivate(_ merchant: String?) -> Bool {
        guard let merchant else { return false }
        let lowered = merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lowered.isEmpty else { return false }
        return privateMerchantPatterns.contains { pattern in
            pattern.count >= Self.minimumPatternLength && lowered.contains(pattern)
        }
    }

    /// Free text (a typed or dictated expense) that names a private
    /// merchant: such input is parsed on device only.
    func mentionsPrivateMerchant(_ text: String) -> Bool {
        merchantIsPrivate(text)
    }

    func isPrivateCategoryName(_ name: String) -> Bool {
        privateCategoryNames.contains(name.lowercased())
    }

    func isVaultAccountName(_ name: String) -> Bool {
        vaultAccountNames.contains(name.lowercased())
    }
}

// MARK: - Filter and aggregate

/// Everything private that isn't itemised: one "Private" line or slice.
nonisolated struct PrivateAggregate: Equatable, Sendable {
    static let label = "Private"
    static let iconKey = "lock.fill"
    static let colorHex = "#6B7280"
    /// Stable id for the "Private" slice in charts and widget breakdowns.
    static let sliceID = UUID(uuidString: "00000000-0000-0000-0000-00000000A11D") ?? UUID()

    var total: Double = 0
    var count: Int = 0

    static let none = PrivateAggregate()

    var isEmpty: Bool { count == 0 }
}

nonisolated enum PrivacyFilter {
    /// Splits items into what may be itemised and what is private.
    /// `revealed` (an unlocked session that chose to show private items)
    /// keeps everything visible.
    static func split<T>(_ items: [T], revealed: Bool,
                         isPrivate: (T) -> Bool) -> (visible: [T], hidden: [T]) {
        guard !revealed else { return (items, []) }
        var visible: [T] = []
        var hidden: [T] = []
        visible.reserveCapacity(items.count)
        for item in items {
            if isPrivate(item) { hidden.append(item) } else { visible.append(item) }
        }
        return (visible, hidden)
    }

    static func aggregate<T>(_ hidden: [T], amount: (T) -> Double) -> PrivateAggregate {
        PrivateAggregate(total: hidden.reduce(0) { $0 + amount($1) }, count: hidden.count)
    }
}

// MARK: - App Group mirror

nonisolated enum PrivacyScopeStore {
    private static let key = "privacy.scope.v1"

    static func save(_ scope: PrivacyScope) {
        guard let data = try? JSONEncoder().encode(scope) else { return }
        PrivacySettings.defaults.set(data, forKey: key)
    }

    static func load() -> PrivacyScope {
        guard let data = PrivacySettings.defaults.data(forKey: key),
              let scope = try? JSONDecoder().decode(PrivacyScope.self, from: data) else { return .empty }
        return scope
    }
}

// MARK: - SwiftData adapters

extension PrivacyScope {
    /// Builds the scope from model objects (archived ones included: an
    /// archived private category still hides its history).
    nonisolated static func make(categories: [Category], accounts: [Account], merchantRules: [MerchantRule]) -> PrivacyScope {
        var scope = PrivacyScope()
        for category in categories where category.isPrivate {
            scope.privateCategoryIDs.insert(category.id)
            scope.privateCategoryNames.insert(category.name.lowercased())
        }
        for account in accounts where account.isVault {
            scope.vaultAccountIDs.insert(account.id)
            scope.vaultAccountNames.insert(account.name.lowercased())
        }
        scope.privateMerchantPatterns = merchantRules
            .filter(\.isPrivate)
            .map { $0.pattern.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= minimumPatternLength }
        return scope
    }

    nonisolated static func make(in context: ModelContext) -> PrivacyScope {
        make(categories: (try? context.fetch(FetchDescriptor<Category>())) ?? [],
             accounts: (try? context.fetch(FetchDescriptor<Account>())) ?? [],
             merchantRules: (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? [])
    }

    nonisolated func isPrivate(_ expense: Expense) -> Bool {
        isPrivate(flagged: expense.isPrivate,
                  categoryID: expense.category?.id,
                  accountID: expense.account?.id,
                  merchant: expense.merchant)
    }

    /// Recurring rules feed upcoming-bill lists (widget, Home). A rule is
    /// private when its category, account or merchant is.
    nonisolated func isPrivate(_ rule: RecurringRule) -> Bool {
        isPrivate(flagged: false,
                  categoryID: rule.category?.id,
                  accountID: (rule.account ?? rule.fromAccount)?.id,
                  merchant: rule.merchant ?? rule.name)
    }

    nonisolated func isVaultRule(_ rule: RecurringRule) -> Bool {
        [rule.account?.id, rule.fromAccount?.id, rule.toAccount?.id]
            .contains { id in id.map { vaultAccountIDs.contains($0) } ?? false }
    }

    nonisolated func isPrivate(_ budget: Budget) -> Bool {
        if budget.isVault { return true }
        guard let id = budget.category?.id else { return false }
        return privateCategoryIDs.contains(id)
    }
}
