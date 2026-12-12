import Foundation
import Testing
@testable import Tula

/// Shared text in the share extension: bank-alert rules first, AI second,
/// and the rules' amount is never replaced by the model's.
@Suite("Share sheet text parsing")
@MainActor
struct ShareTextParsingTests {

    /// Records whether AI was asked, and answers with a fixed result.
    private final class FakeAI: @unchecked Sendable {
        private(set) var calls = 0
        let answer: SmartParseResult?
        init(_ answer: SmartParseResult?) { self.answer = answer }
        func callAsFunction(_ text: String) async -> SmartParseResult? {
            calls += 1
            return answer
        }
    }

    private func parse(_ text: String, ai: FakeAI, aiHint: String? = nil) async -> ShareSession.SharedTextOutcome {
        await ShareSession.parseSharedText(
            text, categories: [], contextBlock: "", aiHint: aiHint,
            ai: { await ai($0) }
        )
    }

    private func aiResult(amount: Double, merchant: String?, category: String?) -> SmartParseResult {
        SmartParseResult(amount: amount, merchant: merchant, item: nil,
                         category: category, account: nil, date: nil)
    }

    @Test("should fill amount, merchant and card without AI when a debit alert names the merchant")
    func debitWithMerchantSkipsAI() async {
        let ai = FakeAI(aiResult(amount: 999, merchant: "Wrong", category: "Other"))
        let outcome = await parse("Rs.450.00 debited from A/c XX1234 to SWIGGY. Avl Bal Rs.12,345.67", ai: ai)
        #expect(outcome.amount == 450)
        #expect(outcome.merchant == "Swiggy")
        #expect(outcome.cardLast4 == "1234")
        #expect(outcome.warning == nil)
        #expect(!outcome.usedAI)
        #expect(ai.calls == 0)
    }

    @Test("should keep the alert's amount when AI fills a missing merchant")
    func aiNeverOverridesRuleAmount() async {
        let ai = FakeAI(aiResult(amount: 9_999, merchant: "Big Bazaar", category: "Groceries"))
        let outcome = await parse("Rs.450 debited from A/c XX1234", ai: ai)
        #expect(outcome.amount == 450)
        #expect(outcome.merchant == "Big Bazaar")
        #expect(outcome.aiCategory == "Groceries")
        #expect(outcome.usedAI)
        #expect(ai.calls == 1)
    }

    @Test("should warn when the alert is money coming in")
    func creditIsFlagged() async {
        let outcome = await parse(
            "Your A/c XX1234 is credited with Rs.50,000.00 on 01-09-26 by SALARY",
            ai: FakeAI(nil)
        )
        #expect(outcome.amount == 50_000)
        #expect(outcome.warning?.contains("money coming in") == true)
    }

    @Test("should use AI for free text the rules can't read")
    func freeTextGoesToAI() async {
        let ai = FakeAI(aiResult(amount: 120, merchant: "Chai point", category: "Food"))
        let outcome = await parse("chai and samosa with Ravi 120", ai: ai)
        #expect(outcome.amount == 120)
        #expect(outcome.merchant == "Chai point")
        #expect(outcome.usedAI)
    }

    @Test("should ask to open Tula when neither rules nor AI find an amount")
    func nothingFoundShowsHint() async {
        let hint = "Open Tula once, then share again to read this with Tula AI."
        let outcome = await parse("see you at dinner", ai: FakeAI(nil), aiHint: hint)
        #expect(outcome.amount == 0)
        #expect(outcome.warning == hint)
    }

    @Test("should ask for the amount when no AI is on the plan")
    func nothingFoundWithoutHint() async {
        let outcome = await parse("see you at dinner", ai: FakeAI(nil))
        #expect(outcome.amount == 0)
        #expect(outcome.warning == "Couldn't find an amount. Enter it below.")
    }
}
