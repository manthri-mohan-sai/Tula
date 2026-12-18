import Foundation
import Testing
@testable import Tula

// MARK: - PIN

@MainActor
@Suite("Privacy · PIN")
struct PINTests {

    /// Low iteration count keeps the suite fast; the KDF is the same.
    private func hash(_ pin: String) -> PINHash? { PINHash.make(pin: pin, iterations: 1_000) }

    @Test("4–6 digits only")
    func validity() {
        #expect(PINHash.isValid("1234"))
        #expect(PINHash.isValid("123456"))
        #expect(!PINHash.isValid("123"))
        #expect(!PINHash.isValid("1234567"))
        #expect(!PINHash.isValid("12a4"))
        #expect(!PINHash.isValid("١٢٣٤"))   // non-ASCII digits
    }

    @Test("hash verifies the right PIN and rejects others")
    func verify() throws {
        let stored = try #require(hash("4821"))
        #expect(stored.verify("4821"))
        #expect(!stored.verify("4822"))
        #expect(!stored.verify("48210"))
        #expect(stored.length == 4)
        #expect(stored.salt.count == PINHash.saltLength)
        #expect(stored.hash.count == PINHash.keyLength)
    }

    @Test("same PIN, different salt, different hash; never the PIN itself")
    func salted() throws {
        let a = try #require(hash("9999"))
        let b = try #require(hash("9999"))
        #expect(a.salt != b.salt)
        #expect(a.hash != b.hash)
        #expect(a.hash != Data("9999".utf8))
    }

    @Test("production iteration count meets the spec")
    func iterationFloor() {
        #expect(PINHash.iterations >= 210_000)
    }

    @Test("PBKDF2-HMAC-SHA256 matches the RFC 7914 test vector")
    func pbkdf2Vector() throws {
        let derived = try #require(KeyDerivation.pbkdf2SHA256(password: "passwd", salt: Data("salt".utf8),
                                                              iterations: 1, keyLength: 64))
        let hex = derived.map { String(format: "%02x", $0) }.joined()
        #expect(hex.hasPrefix("55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc"))
    }

    @Test("constant-time compare")
    func constantTime() {
        #expect(PINHash.constantTimeEquals(Data([1, 2, 3]), Data([1, 2, 3])))
        #expect(!PINHash.constantTimeEquals(Data([1, 2, 3]), Data([1, 2, 4])))
        #expect(!PINHash.constantTimeEquals(Data([1, 2]), Data([1, 2, 3])))
    }
}

@Suite("Privacy · lockout")
struct PINLockoutTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("five free attempts, then 30s, 1m, 5m, 15m, 1h, 1h…")
    func schedule() {
        let expected: [Int: TimeInterval] = [1: 0, 4: 0, 5: 30, 6: 60, 7: 300, 8: 900, 9: 3600, 15: 3600]
        for (failures, duration) in expected {
            #expect(PINLockoutPolicy.lockoutDuration(afterFailures: failures) == duration)
        }
    }

    @Test("recording failures sets lockedUntil from the fifth")
    func recording() {
        var state = PINLockoutState()
        for _ in 0..<4 { state = PINLockoutPolicy.recordingFailure(state, now: now) }
        #expect(state.failedAttempts == 4)
        #expect(state.lockedUntil == nil)
        state = PINLockoutPolicy.recordingFailure(state, now: now)
        #expect(state.lockedUntil == now.addingTimeInterval(30))
        #expect(PINLockoutPolicy.remainingLockout(state, now: now.addingTimeInterval(10)) == 20)
        #expect(PINLockoutPolicy.remainingLockout(state, now: now.addingTimeInterval(31)) == 0)
    }

    @Test("lockout state round-trips through Codable (persisted across restarts)")
    func persisted() throws {
        let state = PINLockoutState(failedAttempts: 6, lockedUntil: now)
        let decoded = try JSONDecoder().decode(PINLockoutState.self, from: JSONEncoder().encode(state))
        #expect(decoded == state)
    }
}

@Suite("Privacy · PIN vs biometrics")
struct PINRequirementTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let enrolled = Data([1, 2, 3])

    private func requires(_ mode: AppLockMode, coldStart: Bool = false, lastPIN: Date?,
                          stored: Data?, current: Data?) -> Bool {
        PINRequirementPolicy.requiresPIN(mode: mode, coldStart: coldStart, lastPINEntry: lastPIN,
                                         now: now, storedDomainState: stored, currentDomainState: current)
    }

    @Test("PIN only always needs the PIN; device and off never do")
    func modes() {
        #expect(requires(.pinOnly, lastPIN: now, stored: enrolled, current: enrolled))
        #expect(!requires(.device, lastPIN: nil, stored: nil, current: nil))
        #expect(!requires(.off, lastPIN: nil, stored: nil, current: nil))
    }

    @Test("PIN + biometrics: biometrics fine on resume within enrollment")
    func resume() {
        #expect(!requires(.pinAndBiometrics, lastPIN: now.addingTimeInterval(-3 * 86_400),
                          stored: enrolled, current: enrolled))
    }

    @Test("PIN + biometrics: cold start needs the PIN once per 24h")
    func coldStart() {
        #expect(!requires(.pinAndBiometrics, coldStart: true, lastPIN: now.addingTimeInterval(-3_600),
                          stored: enrolled, current: enrolled))
        #expect(requires(.pinAndBiometrics, coldStart: true, lastPIN: now.addingTimeInterval(-86_400),
                         stored: enrolled, current: enrolled))
        #expect(requires(.pinAndBiometrics, lastPIN: nil, stored: enrolled, current: enrolled))
    }

    @Test("PIN + biometrics: an enrollment change (or none recorded) needs the PIN")
    func enrollmentChanged() {
        #expect(requires(.pinAndBiometrics, lastPIN: now, stored: enrolled, current: Data([9])))
        #expect(requires(.pinAndBiometrics, lastPIN: now, stored: nil, current: enrolled))
        #expect(requires(.pinAndBiometrics, lastPIN: now, stored: enrolled, current: nil))
    }
}

// MARK: - Scope, filter, aggregate

@Suite("Privacy · scope")
struct PrivacyScopeTests {
    private let food = UUID()
    private let health = UUID()
    private let bank = UUID()
    private let vault = UUID()

    private var scope: PrivacyScope {
        PrivacyScope(privateCategoryIDs: [health], privateCategoryNames: ["health"],
                     vaultAccountIDs: [vault], vaultAccountNames: ["stash"],
                     privateMerchantPatterns: ["apollo", "ab"])
    }

    @Test("own mark, category, vault account or merchant makes an expense private")
    func decision() {
        #expect(scope.isPrivate(flagged: true, categoryID: food, accountID: bank, merchant: "Swiggy"))
        #expect(scope.isPrivate(flagged: false, categoryID: health, accountID: bank, merchant: nil))
        #expect(scope.isPrivate(flagged: false, categoryID: food, accountID: vault, merchant: nil))
        #expect(scope.isPrivate(flagged: false, categoryID: nil, accountID: nil, merchant: "Apollo Pharmacy"))
        #expect(!scope.isPrivate(flagged: false, categoryID: food, accountID: bank, merchant: "Swiggy"))
    }

    @Test("merchant patterns are case-insensitive and too-short patterns never match")
    func merchants() {
        #expect(scope.merchantIsPrivate("APOLLO 24|7"))
        #expect(!scope.merchantIsPrivate("Abhi's cafe"))   // "ab" is below the minimum length
        #expect(scope.mentionsPrivateMerchant("paid 450 at apollo yesterday"))
        #expect(!scope.mentionsPrivateMerchant("chai 20"))
    }

    @Test("names for prompt redaction")
    func names() {
        #expect(scope.isPrivateCategoryName("Health"))
        #expect(scope.isVaultAccountName("STASH"))
        #expect(!scope.isPrivateCategoryName("Food"))
    }

    @Test("scope round-trips through the App Group encoding")
    func codable() throws {
        let decoded = try JSONDecoder().decode(PrivacyScope.self, from: JSONEncoder().encode(scope))
        #expect(decoded == scope)
    }

    @Test("split keeps private items out of the itemised list; totals still add up")
    func splitAndAggregate() {
        let amounts: [(Double, Bool)] = [(100, false), (250, true), (50, false), (600, true)]
        let split = PrivacyFilter.split(amounts, revealed: false) { $0.1 }
        #expect(split.visible.map(\.0) == [100, 50])
        let aggregate = PrivacyFilter.aggregate(split.hidden) { $0.0 }
        #expect(aggregate == PrivateAggregate(total: 850, count: 2))
        let total = split.visible.reduce(0) { $0 + $1.0 } + aggregate.total
        #expect(total == 1_000)
    }

    @Test("revealed keeps everything visible")
    func revealed() {
        let split = PrivacyFilter.split([1, 2, 3], revealed: true) { $0 == 2 }
        #expect(split.visible == [1, 2, 3])
        #expect(split.hidden.isEmpty)
    }

    @Test("auto-lock options normalise down (legacy 30 min → 15 min)")
    func autoLock() {
        #expect(PrivacySettings.normalizedAutoLock(0) == 0)
        #expect(PrivacySettings.normalizedAutoLock(300) == 300)
        #expect(PrivacySettings.normalizedAutoLock(1_800) == 900)
        #expect(PrivacySettings.normalizedAutoLock(-5) == 0)
    }
}

// MARK: - Report

@MainActor
@Suite("Privacy · monthly report")
struct PrivateReportTests {
    private let calendar = TestCalendar.utc
    private let food = UUID()
    private let health = UUID()

    private func expense(_ amount: Double, day: Int, category: UUID?, name: String?, merchant: String?,
                         isPrivate: Bool = false) -> ReportExpense {
        ReportExpense(amount: amount, date: TestCalendar.day(2026, 12, day), merchant: merchant,
                      categoryID: category, categoryName: name, isBill: false, isPrivate: isPrivate)
    }

    private var expenses: [ReportExpense] {
        [
            expense(1_000, day: 3, category: food, name: "Food", merchant: "Swiggy"),
            expense(5_000, day: 4, category: health, name: "Health", merchant: "Apollo", isPrivate: true),
            expense(2_000, day: 5, category: food, name: "Food", merchant: "Zomato"),
        ]
    }

    private func build(_ mode: ReportPrivacyMode, budgets: [ReportBudget] = []) -> MonthlyReport {
        MonthlyReportBuilder.build(month: TestCalendar.day(2026, 12, 15), expenses: expenses, budgets: budgets,
                                   noSpendKeys: [], streakDays: 0, currency: "INR", calendar: calendar,
                                   privacy: mode)
    }

    private func mentions(_ report: MonthlyReport, _ text: String) -> Bool {
        let data = (try? JSONEncoder().encode(report.wirePayload)) ?? Data()
        return String(decoding: data, as: UTF8.self).contains(text)
    }

    @Test("default: private items are left out of the report and the email payload")
    func excluded() {
        let report = build(.exclude)
        #expect(report.total == 300_000)
        #expect(report.transactions == 2)
        #expect(!mentions(report, "Apollo"))
        #expect(!mentions(report, "Health"))
        #expect(report.biggestExpense?.merchant == "Zomato")
    }

    @Test("one total: counted as a single Private line, never itemised")
    func oneTotal() {
        let report = build(.oneTotal)
        #expect(report.total == 800_000)
        #expect(report.topCategories.contains { $0.name == PrivateAggregate.label && $0.amount == 500_000 })
        #expect(!mentions(report, "Apollo"))
        #expect(!mentions(report, "Health"))
        // The private expense is the largest but is never "the biggest expense".
        #expect(report.biggestExpense?.merchant == "Zomato")
    }

    @Test("budgets on private categories are never named")
    func privateBudgets() {
        let budgets = [ReportBudget(name: "Health", amount: 100, categoryID: health, isPrivate: true),
                       ReportBudget(name: "Food", amount: 100_000, categoryID: food)]
        let report = build(.oneTotal, budgets: budgets)
        #expect(report.budgets.total == 1)
        #expect(!mentions(report, "Health"))
    }
}

// MARK: - AI

@Suite("Privacy · AI routing")
struct PrivateAIRoutingTests {
    private func context(onDevice: Bool, onDeviceOnly: Bool) -> AIRoutingContext {
        var context = AIRoutingContext(
            plan: .pro, features: Entitlements.defaultFeatures(for: .pro), tulaAIReachable: true,
            tulaAIConsented: true, quotaExhausted: false, byokProvider: .gemini,
            byokOverridesTulaAI: false, onDeviceModelAvailable: onDevice)
        context.onDeviceOnly = onDeviceOnly
        return context
    }

    @Test("private items never route to Tula AI or an own key")
    func onDeviceOnly() {
        for task in TulaAITask.allCases {
            #expect(AIRouter.routes(for: task, context: context(onDevice: true, onDeviceOnly: true)) == [.onDeviceModel])
            #expect(AIRouter.routes(for: task, context: context(onDevice: false, onDeviceOnly: true)).isEmpty)
        }
        #expect(AIRouter.routes(for: .parseText, context: context(onDevice: true, onDeviceOnly: false)).first == .tulaAI)
    }

    @Test("text naming a private merchant, or an open private form, stays on device")
    func guardDecision() {
        let scope = PrivacyScope(privateMerchantPatterns: ["apollo"])
        #expect(PrivateAIGuard.requiresOnDevice(for: "450 apollo pharmacy", scope: scope))
        #expect(!PrivateAIGuard.requiresOnDevice(for: "chai 20", scope: scope))
        PrivateAIGuard.begin()
        #expect(PrivateAIGuard.requiresOnDevice(for: "chai 20", scope: scope))
        PrivateAIGuard.end()
        #expect(!PrivateAIGuard.isActive)
    }
}

// MARK: - Export

@MainActor
@Suite("Privacy · export")
struct PrivateExportTests {
    private let food = UUID()
    private let health = UUID()
    private let bank = UUID()
    private let vault = UUID()
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    private var scope: PrivacyScope {
        PrivacyScope(privateCategoryIDs: [health], privateCategoryNames: ["health"],
                     vaultAccountIDs: [vault], vaultAccountNames: ["stash"],
                     privateMerchantPatterns: ["apollo"])
    }

    private func expenseDTO(category: UUID?, account: UUID?, merchant: String?, isPrivate: Bool = false) -> ExpenseDTO {
        ExpenseDTO(id: UUID(), amount: 100, date: date, merchant: merchant, note: nil, rawInput: nil,
                   source: "manual", createdAt: date, categoryID: category, accountID: account,
                   recurringRuleID: nil, receiptImageData: nil, isPrivate: isPrivate)
    }

    private var bundle: BackupBundle {
        BackupBundle(
            accounts: [
                AccountDTO(id: bank, name: "HDFC", kind: "bank", currencyCode: "INR", iconKey: "", colorHex: "",
                           isArchived: false, sortOrder: 0, createdAt: date, creditLimit: nil,
                           openingBalance: 0, last4Digits: nil),
                AccountDTO(id: vault, name: "Stash", kind: "cash", currencyCode: "INR", iconKey: "", colorHex: "",
                           isArchived: false, sortOrder: 1, createdAt: date, creditLimit: nil,
                           openingBalance: 0, last4Digits: nil, isVault: true),
            ],
            categories: [
                CategoryDTO(id: food, name: "Food", iconKey: "", colorHex: "", isArchived: false, sortOrder: 0, createdAt: date),
                CategoryDTO(id: health, name: "Health", iconKey: "", colorHex: "", isArchived: false, sortOrder: 1,
                            createdAt: date, isPrivate: true),
            ],
            expenses: [
                expenseDTO(category: food, account: bank, merchant: "Swiggy"),
                expenseDTO(category: food, account: bank, merchant: "Swiggy", isPrivate: true),
                expenseDTO(category: health, account: bank, merchant: "Clinic"),
                expenseDTO(category: food, account: vault, merchant: "Cafe"),
                expenseDTO(category: food, account: bank, merchant: "Apollo 24|7"),
            ],
            transfers: [
                TransferDTO(id: UUID(), amount: 10, date: date, note: nil, kind: "generic", createdAt: date,
                            fromAccountID: bank, toAccountID: vault, recurringRuleID: nil),
            ],
            recurringRules: [],
            merchantRules: [
                MerchantRuleDTO(id: UUID(), pattern: "apollo", isUserDefined: true, createdAt: date,
                                categoryID: nil, accountID: nil, isPrivate: true),
            ],
            budgets: [
                BudgetDTO(id: UUID(), amount: 1, periodRaw: "monthly", startDate: date, isActive: true,
                          createdAt: date, categoryID: health),
                BudgetDTO(id: UUID(), amount: 1, periodRaw: "monthly", startDate: date, isActive: true,
                          createdAt: date, categoryID: nil, isVault: true),
                BudgetDTO(id: UUID(), amount: 1, periodRaw: "monthly", startDate: date, isActive: true,
                          createdAt: date, categoryID: food),
            ]
        )
    }

    @Test("account export without private items drops every private trace")
    func bundleFilter() {
        let filtered = bundle.excludingPrivate(scope)
        #expect(filtered.expenses.count == 1)
        #expect(filtered.expenses.first?.merchant == "Swiggy")
        #expect(filtered.accounts.map(\.name) == ["HDFC"])
        #expect(filtered.categories.map(\.name) == ["Food"])
        #expect(filtered.merchantRules.isEmpty)
        #expect(filtered.transfers.isEmpty)
        #expect(filtered.budgets?.count == 1)
    }

    @Test("export filter: excluded by default, everything when included")
    func listFilter() {
        let items = [1, 2, 3, 4]
        #expect(ExportPrivacy.filter(items, includePrivate: false) { $0.isMultiple(of: 2) } == [1, 3])
        #expect(ExportPrivacy.filter(items, includePrivate: true) { $0.isMultiple(of: 2) } == items)
    }

    @Test("encrypted export round-trips and refuses the wrong password")
    func encryption() throws {
        let plaintext = Data("date,amount\n2026-12-01,450\n".utf8)
        let sealed = try EncryptedExport.seal(plaintext, password: "correct horse", iterations: 1_000)
        #expect(sealed.prefix(8) == EncryptedExport.magic)
        #expect(sealed.range(of: plaintext) == nil)
        #expect(try EncryptedExport.open(sealed, password: "correct horse") == plaintext)
        #expect(throws: EncryptedExport.Failure.wrongPassword) {
            try EncryptedExport.open(sealed, password: "wrong horse")
        }
        #expect(throws: EncryptedExport.Failure.weakPassword) {
            try EncryptedExport.seal(plaintext, password: "short")
        }
        #expect(throws: EncryptedExport.Failure.malformed) {
            try EncryptedExport.open(Data("nope".utf8), password: "correct horse")
        }
    }
}

// MARK: - Display, notifications, plans

@Suite("Privacy · display and notifications")
struct PrivacyDisplayTests {

    @Test("pre-built text has every amount masked")
    func redaction() {
        let text = "₹1,200 less on Shopping; biggest day ₹45,230 (₹1.3L this year, ₹12K on Food)"
        let redacted = PrivacyDisplay.redactAmounts(in: text, code: "INR")
        #expect(!redacted.contains("1,200"))
        #expect(!redacted.contains("45,230"))
        #expect(!redacted.contains("1.3L"))
        #expect(!redacted.contains("12K"))
        #expect(redacted.contains("less on Shopping"))
        #expect(redacted.contains(PrivacyDisplay.maskGlyphs))
    }

    @Test("notifications go generic for private items, Hide numbers or App lock")
    func notifications() {
        let detailed = (title: "Swiggy · ₹450", body: "Food")
        for detail in [NotificationDetail.show, .lockScreen] {
            let shown = NotificationPrivacy.resolve(title: detailed.title, body: detailed.body, kind: .expense,
                                                    containsPrivate: false, detail: detail)
            #expect(shown.title == detailed.title)
        }
        for (isPrivate, detail) in [(true, NotificationDetail.show), (true, .lockScreen), (false, .hide)] {
            let generic = NotificationPrivacy.resolve(title: detailed.title, body: detailed.body, kind: .expense,
                                                      containsPrivate: isPrivate, detail: detail)
            #expect(generic.body == "New expense added")
            #expect(!generic.title.contains("450"))
        }
        #expect(NotificationPrivacy.genericText(for: .budget).body == "Budget update")
    }
}

@Suite("Privacy · plans")
struct PrivacyPlanTests {

    @Test("private expenses and vault are Pro")
    func gating() {
        let free = Entitlements.free
        #expect(free.access(.privateExpenses) == .locked(requires: .pro))
        #expect(free.access(.privateVault) == .locked(requires: .pro))
        let plus = Entitlements.local(plan: .plus, source: .store)
        #expect(plus.access(.privateExpenses) == .locked(requires: .pro))
        let pro = Entitlements.local(plan: .pro, source: .store)
        #expect(pro.access(.privateExpenses) == .granted)
        #expect(pro.access(.privateVault) == .granted)
    }

    @Test("Pro keeps privacy features even if the server's list predates them")
    func impliedForPro() {
        let server = Entitlements(plan: .pro, source: .store, expiresAt: nil, trial: .unknown,
                                  limits: .pro, usage: .empty, features: [.tulaAi],
                                  tulaId: nil, serverTime: nil)
        #expect(server.access(.privateExpenses) == .granted)
        #expect(server.access(.aiReview) == .locked(requires: .pro))
    }

    @Test("App lock modes")
    func lockModes() {
        #expect(!AppLockMode.off.isOn)
        #expect(AppLockMode.device.isOn && !AppLockMode.device.usesPIN)
        #expect(AppLockMode.pinOnly.usesPIN && AppLockMode.pinAndBiometrics.usesPIN)
    }
}
