import Foundation
import Testing
@testable import Tula

/// The real alerts behind the review-queue redesign: IndusInd card UPI
/// spends whose payee is a PhonePe-style QR code, a named shop, and
/// person-to-person transfers from SBI and HDFC.
@Suite("Review payees")
@MainActor
struct ReviewCounterpartyTests {

    // MARK: - Parser

    @Test("drops the UPI rail and keeps QR merchant codes as codes")
    func indusIndQRCode() {
        let sms = """
        INR 74.00 spent on IndusInd Card XX5930 on 14-12-2026 08:43:14 pm at UPI \
        MLCH5O22Q. Avl Lmt: INR 48,481.82. To dispute, call 18602677777/SMS BLOCK 5930 to 5676757
        """
        #expect(BankMessageParser.parse(sms)?.merchant == "MLCH5O22Q")
    }

    @Test("drops the UPI rail before a named shop")
    func indusIndNamedShop() {
        let sms = """
        INR 80.00 spent on IndusInd Card XX5930 on 14-12-2026 08:23:13 pm at UPI N R \
        MEDICALS. Avl Lmt: INR 48,555.82. To dispute, call 18602677777/SMS BLOCK 5930 to 5676757
        """
        #expect(BankMessageParser.parse(sms)?.merchant == "N R Medicals")
    }

    @Test("recognises payment-app merchant codes", arguments: [
        "MLDVOGGQA", "MLCH5O22Q", "M22hpljckvuy0", "Mhdrfzqiq", "M22z1vjk5qkn1",
    ])
    func opaqueCodes(_ code: String) {
        #expect(BankMessageParser.isOpaqueMerchantCode(code))
    }

    @Test("leaves real brand names alone", arguments: [
        "Swiggy", "Starbucks", "Instamart", "Myntra", "Bookmyshow", "Flipkart",
        "Lenskart", "Zepto", "Dmart", "Uber", "N R Medicals",
    ])
    func brandNames(_ name: String) {
        #expect(!BankMessageParser.isOpaqueMerchantCode(name))
    }

    // MARK: - Payee kinds

    @Test("reads a QR code payee, including rows stored as 'Upi …'")
    func codePayee() {
        let stored = ReviewCounterparty(merchant: "Upi Mldvoggqa")
        let fresh = ReviewCounterparty(merchant: "MLDVOGGQA")
        #expect(stored?.kind == .code)
        #expect(stored?.title == "UPI merchant")
        #expect(stored?.detail == "MLDVOGGQA")
        #expect(stored?.key == fresh?.key)
        #expect(stored?.canLearnRule == true)
    }

    @Test("reads people as people and never learns rules for them", arguments: [
        "Upi Kaavuri Gopi", "MADHUPADA SATYANARAYANA",
    ])
    func personPayee(_ merchant: String) {
        let payee = ReviewCounterparty(merchant: merchant)
        #expect(payee?.kind == .person)
        #expect(payee?.canLearnRule == false)
    }

    @Test("does not mistake shops for people", arguments: [
        "N R Medicals", "Vikram Super Mar", "Sri Sai Stores", "Swiggy", "Apollo Pharmacy",
    ])
    func shopPayee(_ merchant: String) {
        #expect(ReviewCounterparty(merchant: merchant)?.kind != .person)
    }

    @Test("has no payee without a merchant")
    func noMerchant() {
        #expect(ReviewCounterparty(merchant: nil) == nil)
        #expect(ReviewCounterparty(merchant: "   ") == nil)
    }

    // MARK: - Review window

    @Test("asks for review only while uncategorised, unaccepted and under a week old")
    func reviewPolicy() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        #expect(ExpenseReviewPolicy.needsReview(hasCategory: false, reviewedAt: nil,
                                                createdAt: now - day, now: now))
        #expect(!ExpenseReviewPolicy.needsReview(hasCategory: true, reviewedAt: nil,
                                                 createdAt: now - day, now: now))
        #expect(!ExpenseReviewPolicy.needsReview(hasCategory: false, reviewedAt: now,
                                                 createdAt: now - day, now: now))
        #expect(!ExpenseReviewPolicy.needsReview(hasCategory: false, reviewedAt: nil,
                                                 createdAt: now - 8 * day, now: now))
    }
}
