import Foundation
import Testing
@testable import Tula

@Suite("Entitlements")
struct EntitlementsTests {

    private let calendar = TestCalendar.utc
    private let now = TestCalendar.day(2027, 1, 15)

    // MARK: - Decoding (CONTRACT.md getEntitlements sample)

    @Test("decodes the contract payload with epoch-millisecond dates")
    func decodesContractPayload() throws {
        let json: [String: Any] = [
            "plan": "pro", "source": "trial",
            "expiresAt": 1_767_225_600_000,
            "trial": ["eligible": false, "endsAt": 1_767_225_600_000, "used": true, "promoEndsAt": NSNull()],
            "limits": ["accounts": -1, "budgets": -1, "recurring": -1, "statsMonths": -1,
                       "scanPerMonth": -1, "aiCreditsPerMonth": 300],
            "usage": ["month": "2027-01", "scans": 2, "aiCredits": 41],
            "features": ["byok", "pdfExport", "themes", "onDeviceScanFallback", "scanCloud",
                         "receiptItems", "tulaAi", "askTula", "aiReview",
                         "privateExpenses", "privateVault"],
            "tulaId": "AB12-CD34", "serverTime": 1_767_225_600_000,
        ]
        let entitlements = try Entitlements.decode(jsonObject: json)

        #expect(entitlements.plan == .pro)
        #expect(entitlements.source == .trial)
        #expect(entitlements.expiresAt == Date(timeIntervalSince1970: 1_767_225_600))
        #expect(entitlements.trial.used)
        #expect(entitlements.trial.promoEndsAt == nil)
        #expect(entitlements.limits.aiCreditsPerMonth == 300)
        #expect(entitlements.usage.aiCredits == 41)
        #expect(entitlements.features == Set(PlanFeature.allCases))
        #expect(entitlements.tulaId == "AB12-CD34")
    }

    @Test("unknown plan, source and feature strings degrade safely")
    func lenientDecoding() throws {
        let json: [String: Any] = ["plan": "platinum", "source": "gift", "features": ["teleport", "byok"]]
        let entitlements = try Entitlements.decode(jsonObject: json)

        #expect(entitlements.plan == .free)
        #expect(entitlements.source == .free)
        #expect(entitlements.features == [.byok])
        #expect(entitlements.limits == .free)
    }

    @Test("promo source and promoEndsAt decode (contract v1.1)")
    func promoDecoding() throws {
        let json: [String: Any] = [
            "plan": "pro", "source": "promo",
            "trial": ["eligible": false, "used": true, "promoEndsAt": 1_770_000_000_000],
        ]
        let entitlements = try Entitlements.decode(jsonObject: json)

        #expect(entitlements.source == .promo)
        #expect(entitlements.timeBoxedGrantEnd == Date(timeIntervalSince1970: 1_770_000_000))
    }

    @Test("reportEmail decodes from getEntitlements (contract v1.3)")
    func reportEmailDecoding() throws {
        let json: [String: Any] = ["plan": "free", "reportEmail": ["enabled": true, "email": "a@b.c"]]
        let entitlements = try Entitlements.decode(jsonObject: json)
        #expect(entitlements.reportEmail == ReportEmailStatus(enabled: true, email: "a@b.c"))
        #expect(try Entitlements.decode(jsonObject: ["plan": "free"]).reportEmail == nil)
    }

        @Test("round-trips through the cache encoder")
    func roundTrip() throws {
        var original = Entitlements.local(plan: .plus, source: .store, expiresAt: now)
        original.tulaId = "AAAA-BBBB"
        let data = try Entitlements.makeEncoder().encode(original)
        let decoded = try Entitlements.makeDecoder().decode(Entitlements.self, from: data)
        #expect(decoded == original)
    }

    // MARK: - Feature access

    @Test("Free has no features; each locked feature names its cheapest plan")
    func freeAccess() {
        let free = Entitlements.free
        #expect(free.access(.pdfExport) == .locked(requires: .plus))
        #expect(free.access(.scanCloud) == .locked(requires: .plus))
        #expect(free.access(.tulaAi) == .locked(requires: .pro))
        #expect(free.access(.receiptItems) == .locked(requires: .pro))
    }

    @Test("Plus unlocks BYOK, PDF, themes and receipt scans but not Tula AI")
    func plusAccess() {
        let plus = Entitlements.local(plan: .plus, source: .store)
        #expect(plus.access(.byok) == .granted)
        #expect(plus.access(.pdfExport) == .granted)
        #expect(plus.access(.themes) == .granted)
        #expect(plus.access(.scanCloud) == .granted)
        #expect(plus.access(.onDeviceScanFallback) == .granted)
        #expect(plus.access(.tulaAi) == .locked(requires: .pro))
        #expect(plus.access(.receiptItems) == .locked(requires: .pro))
    }

    @Test("Pro unlocks everything")
    func proAccess() {
        let pro = Entitlements.local(plan: .pro, source: .store)
        for feature in PlanFeature.allCases {
            #expect(pro.access(feature) == .granted)
        }
    }

    // MARK: - Limits

    @Test("Free caps: 3 accounts, 3 budgets, 5 recurring")
    func freeLimits() {
        let free = Entitlements.free
        #expect(free.limit(.accounts, current: 2) == .granted)
        #expect(free.limit(.accounts, current: 3) == .softLimit(used: 3, max: 3))
        #expect(free.limit(.budgets, current: 4) == .softLimit(used: 4, max: 3))
        #expect(free.limit(.recurring, current: 4) == .granted)
        #expect(free.limit(.recurring, current: 5) == .softLimit(used: 5, max: 5))
    }

    @Test("paid plans are unlimited")
    func paidLimits() {
        for plan in [PlanTier.plus, .pro] {
            let entitlements = Entitlements.local(plan: plan, source: .store)
            for resource in LimitedResource.allCases {
                #expect(entitlements.limit(resource, current: 500) == .granted)
            }
        }
    }

    @Test("downgrade pauses the newest items beyond the cap, never the oldest")
    func pausedItems() {
        let ids = (0..<5).map { _ in UUID() }
        let items = ids.enumerated().map { index, id in
            (id: id, createdAt: now.addingTimeInterval(Double(index) * 60))
        }
        // Shuffled input: order must come from createdAt.
        let paused = PlanLimitPolicy.pausedIDs(Array(items.reversed()), limit: 3)
        #expect(paused == [ids[3], ids[4]])
        #expect(PlanLimitPolicy.pausedIDs(items, limit: -1).isEmpty)
        #expect(PlanLimitPolicy.pausedIDs(items, limit: 5).isEmpty)
    }

    // MARK: - Stats, insights, themes

    @Test("Free stats keep the current and previous two months")
    func statsWindow() {
        let free = Entitlements.free
        let thisMonth = TestCalendar.day(2027, 1, 1, hour: 0)
        let twoBack = TestCalendar.day(2026, 11, 1, hour: 0)
        let threeBack = TestCalendar.day(2026, 10, 1, hour: 0)

        #expect(free.statsAccess(periodStart: thisMonth, now: now, calendar: calendar) == .granted)
        #expect(free.statsAccess(periodStart: twoBack, now: now, calendar: calendar) == .granted)
        #expect(free.statsAccess(periodStart: threeBack, now: now, calendar: calendar) == .preview(requires: .plus))

        let plus = Entitlements.local(plan: .plus, source: .store)
        #expect(plus.statsAccess(periodStart: threeBack, now: now, calendar: calendar) == .granted)
    }

    @Test("Free shows two insight cards; paid shows all")
    func insights() {
        #expect(Entitlements.free.insightCardLimit == 2)
        #expect(Entitlements.local(plan: .plus, source: .store).insightCardLimit == nil)
    }

    @Test("only the default theme is free")
    func themes() {
        let free = Entitlements.free
        #expect(free.themeAccess(presetID: "saffron", defaultPresetID: "saffron") == .granted)
        #expect(free.themeAccess(presetID: "ocean", defaultPresetID: "saffron") == .locked(requires: .plus))
        let plus = Entitlements.local(plan: .plus, source: .store)
        #expect(plus.themeAccess(presetID: "ocean", defaultPresetID: "saffron") == .granted)
    }

    // MARK: - Offline rules

    @Test("cache older than 7 days is not trusted")
    func staleCache() {
        let pro = Entitlements.local(plan: .pro, source: .override)
        let fetched = now.addingTimeInterval(-8 * 24 * 3600)
        #expect(pro.resolvedOffline(cachedAt: fetched, now: now) == nil)
        #expect(pro.resolvedOffline(cachedAt: now.addingTimeInterval(-6 * 24 * 3600), now: now) == pro)
    }

    @Test("an expired grant drops to Free offline, keeping identity")
    func expiredGrant() {
        var trial = Entitlements.local(plan: .pro, source: .trial, expiresAt: now.addingTimeInterval(-60))
        trial.tulaId = "AAAA-BBBB"
        let resolved = trial.resolvedOffline(cachedAt: now.addingTimeInterval(-3600), now: now)
        #expect(resolved?.plan == .free)
        #expect(resolved?.tulaId == "AAAA-BBBB")
    }

    @Test("a local store plan upgrades but never downgrades")
    func storeMerge() {
        let free = Entitlements.free
        #expect(free.merged(withStorePlan: .pro).plan == .pro)
        #expect(free.merged(withStorePlan: .pro).source == .store)
        let pro = Entitlements.local(plan: .pro, source: .override)
        #expect(pro.merged(withStorePlan: .plus) == pro)
        #expect(pro.merged(withStorePlan: nil) == pro)
    }

    // MARK: - Tula ID

    @Test("Tula ID is the first 8 uid characters, upper-cased, grouped")
    func tulaID() {
        #expect(TulaID.format(uid: "ab12cd34efgh5678") == "AB12-CD34")
        #expect(TulaID.format(uid: "short") == nil)
    }
}

@Suite("Trial ending")
struct TrialEndingPolicyTests {
    private let end = TestCalendar.day(2027, 2, 12)

    @Test("sheet shows on the last day and just after, once")
    func window() {
        let dayBefore = end.addingTimeInterval(-2 * 3600)
        #expect(TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: dayBefore, alreadyShownFor: nil, hasStorePlan: false))
        #expect(TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: end.addingTimeInterval(3600), alreadyShownFor: nil, hasStorePlan: false))
        #expect(!TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: end.addingTimeInterval(-3 * 24 * 3600), alreadyShownFor: nil, hasStorePlan: false))
        #expect(!TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: end.addingTimeInterval(3 * 24 * 3600), alreadyShownFor: nil, hasStorePlan: false))
        #expect(!TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: dayBefore, alreadyShownFor: end, hasStorePlan: false))
        #expect(!TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: dayBefore, alreadyShownFor: nil, hasStorePlan: true))
    }

    @Test("reminder fires two days before the end")
    func reminder() {
        #expect(TrialEndingPolicy.reminderDate(endsAt: end) == end.addingTimeInterval(-2 * 24 * 3600))
    }
}

@Suite("Per-day framing")
struct PerDayFramingTests {
    @Test("contract copy: Plus yearly, Pro intro, Pro renewal")
    func contractCopy() {
        #expect(PerDayFraming.about(yearlyPrice: 499, currencyCode: "INR") == "about ₹1.4/day")
        #expect(PerDayFraming.under(yearlyPrice: 899, currencyCode: "INR") == "under ₹2.5/day")
        #expect(PerDayFraming.under(yearlyPrice: 1299, currencyCode: "INR") == "under ₹3.6/day")
    }
}
