import Foundation
import Testing
@testable import Tula

/// Forty messages written by someone who hadn't seen the parser, with the answers fixed before it read them.
/// A question is always allowed; a wrong amount without one never is.
struct IndependentMessage: Sendable, CustomTestStringConvertible {
    enum Source: Sendable { case shared, words }
    enum Expected: Sendable { case total(Double), asks, nothing }
    let source: Source, expected: Expected, text: String
    var testDescription: String { String(text.prefix(60)) }
    init(_ source: Source, _ expected: Expected, _ text: String) { self.source = source; self.expected = expected; self.text = text }

    static let all: [IndependentMessage] = [
        .init(.shared, .total(2748), "Flipkart Tax Invoice FN-826194. Product MRP Rs 3,499.00, seller discount Rs 650, bank offer Rs 150, shipping Rs 49. Final amount paid Rs 2,748. Order contact 98XXXXXX12. Delivery completed."),
        .init(.shared, .total(1048), "bigbasket order BB782610. Items total 1,126.00. Instant savings -90.00, handling 12.00, delivery charge NIL. Grand total paid: INR 1,048.00. Customer 98765XXXXX."),
        .init(.shared, .total(2219.4), "IRCTC e-ticket PNR 4618293751. Chennai Central to Bengaluru. Fare Rs. 2184.00 + convenience fee 35.40. Total amount debited: Rs. 2219.40. Passenger contact 9845012345."),
        .init(.shared, .asks, "TSSPDCL bill no 763920184. Current cycle charges Rs 1,736.50, arrears Rs 250.00, total demand Rs 1,986.50. Payment received today Rs 1,000.00. Balance payable Rs 986.50. Service connection 1002387465."),
        .init(.shared, .total(770), "Zepto invoice ZP-619284. Cart value Rs 863. Coupon savings Rs 100. Handling fee Rs 7. Delivery free. Amount charged to your card Rs 770."),
        .init(.shared, .asks, "APOLLO PHARMACY TAX INVOICE AP-492018. Total invoice value INR 1,284.00. Paid at counter INR 800.00. Amount pending INR 484.00. Please retain this invoice for insurance claims."),
        .init(.shared, .total(1260), "BookMyShow booking M7KQ42. 3 seats x Rs 385 = Rs 1,155. Internet handling fee Rs 105. Total paid Rs 1,260. Contact 9123456789. Enjoy the show!"),
        .init(.shared, .total(824.82), "JioFiber account 700184629. Monthly plan Rs 699.00, GST Rs 125.82. Payment successful. Total paid INR 824.82 via UPI."),
        .init(.shared, .total(5664), "MakeMyTrip hotel invoice MMT-H-839201. Room tariff for 2 nights Rs 4,800.00. Taxes Rs 864.00. Grand total Rs 5,664.00. Payment status: PAID IN FULL. Guest contact 9876543210."),
        .init(.shared, .total(16990), "Croma invoice CR-2026-78142. MRP Rs 19,990. Store discount Rs 2,000. Exchange benefit Rs 1,000. GST included. Final amount collected from customer Rs 16,990. Installation included."),
        .init(.shared, .total(2649), "HDFC Bank: INR 2,649.00 spent on your Millennia Credit Card ending 4412 at RELIANCE DIGITAL, HYDERABAD on 31-12-26. Available credit limit Rs 48,300.00. For queries call 18002026161."),
        .init(.shared, .total(68), "SBI UPI: Rs.68.00 debited from A/c XX9021 to BMRCL SMART CARD. Date 31DEC26. UPI Ref No 638492710284. Avl Bal Rs 18,425.61."),
        .init(.shared, .total(1749), "ICICI Bank: Rs 1,749.00 spent on ICICI Credit Card XX9010 at NYKAA FASHION. Transaction date 31/12/2026. Avl credit limit Rs 78,500.00. Txn approved."),
        .init(.shared, .total(3000), "Axis Bank: INR 3,000.00 debited from A/c XX4918 through UPI to ananya.r@okaxis. UTR 636571928401. Available balance INR 26,813.70."),
        .init(.shared, .total(1268.5), "Kotak Mahindra Bank Debit Card ending 7802 used for Rs. 1,268.50 at MORE RETAIL LIMITED on 31-12-2026. Auth code 829104. Txn successful."),
        .init(.shared, .total(1250), "PNB: A/c XX6038 UPI DR Rs 1,250.00. VPA rahul1987@okhdfcbank. UPI Ref 636599183472. Current available balance Rs 9,480.20."),
        .init(.shared, .total(899), "Dear Customer, your IDFC FIRST Bank FIRST Credit Card ending 2207 transaction of INR 899.00 at PVR INOX was approved on 31 Dec 2026. Reward points balance 1,840."),
        .init(.shared, .total(1840), "CANARA BANK Acct XX7812 debited by Rs.1840.00 towards BESCOM via BBPS. Biller ref 827361905482. Transaction successful. Bal Rs.11,290.35."),
        .init(.words, .total(1280), "I got two school uniforms from Uniform Junction, six hundred and forty rupees each. Paid by card."),
        .init(.words, .total(326), "Kal office se ghar aate waqt cab ke 286 diye aur parking mein 40 cash gaya."),
        .init(.words, .total(590), "Ninna bus pass ki aidu vandala iravai rupayalu kattanu, canteen lo rendu meals muppai aidu each."),
        .init(.words, .total(600), "Innaiku tailoring-ku arunooru rupa kuduthen."),
        .init(.words, .total(555), "Three reams of A4 paper from OfficeMart, one hundred and eighty-five each. Put it on my personal card."),
        .init(.words, .total(470), "Salon mein haircut ke 350 diye, beard trim 120 extra tha."),
        .init(.words, .asks, "I paid the electrician 900 first; now he says the wiring job is 3,500. He hasn't said whether that includes the advance."),
        .init(.words, .total(385), "At Nilgiris I picked up 750 grams of grapes for 96 rupees and a jar of peanut butter for 289."),
        .init(.words, .total(249), "Maine 2 kilo atta 42 rupaye kilo aur 1 litre cooking oil 165 ka liya."),
        .init(.words, .total(1500), "I paid 1,200 to my landlord for the water tanker and another 300 to the watchman for the lift repair collection."),
        .init(.words, .total(775), "Airport cab came to six hundred and eighty, toll on the way was another ninety-five."),
        .init(.words, .total(510), "En phone recharge 310, amma SIM-ku 200 potten."),
        .init(.words, .total(680), "Bought 2.5 metres of curtain fabric at 240 rupees a metre and paid 80 for stitching."),
        .init(.words, .asks, "BrightPath tuition centre got five thousand from me. They said five hundred is a refundable security deposit and four thousand five hundred is this term's fee. Receipt not generated yet."),
        .init(.shared, .nothing, "Tata CLiQ BIG SALE: Extra 15% off on selected styles. Use code STYLE15. Maximum discount Rs 1,500. Offer ends tonight. Shop now!"),
        .init(.shared, .nothing, "Myntra refund update: Rs 1,299.00 refunded successfully to your original payment method for returned order MYN-728401. Amount will reflect in your account as per bank timelines."),
        .init(.shared, .nothing, "Your payment of Rs 2,785.00 to Air India could not be completed. Transaction failed. No amount has been debited. Please retry after some time."),
        .init(.shared, .nothing, "HDFC Bank OTP for card verification is 472918. Do not share this OTP with anyone. Valid for 5 minutes."),
        .init(.shared, .nothing, "Estimate from Suresh Interiors: modular kitchen material Rs 48,000, labour Rs 12,000, transport Rs 2,000. Grand quotation Rs 62,000. Valid for 15 days. Work not approved."),
        .init(.shared, .nothing, "Reminder: Cult.fit annual membership renewal Rs 8,999 due next month. Renew now to continue enjoying your benefits. No payment received yet."),
        .init(.shared, .nothing, "NEXA SYSTEMS: INR 15,000.00 credited to your salary account towards business travel reimbursement. UTR 638492701826. Thank you."),
        .init(.shared, .nothing, "Transferred Rs 5,000 to my cousin as a temporary personal loan. He will return the full amount on Friday. UPI reference 638491027361."),
    ]
}

@MainActor
@Suite("Independently written messages")
struct IndependentMessagesTests {
    private let account = Account(name: "HDFC Bank", kind: .bank)
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }

    private var reader: TextReader {
        let named = Dictionary(uniqueKeysWithValues: categories.map { ($0.name, $0) })
        let rules = SeedData.defaultMerchantRules.map { MerchantRule(pattern: $0.pattern, category: named[$0.categoryName]) }
        return TextReader(interpreter: ExpenseInterpreter(accounts: [account], categories: categories, merchantRules: rules, defaultAccount: account,
                                                         referenceDate: Date(timeIntervalSince1970: 1_798_720_200)))      // 31 Dec 2026, 12:30 UTC
    }

    private func total(_ drafts: [ExpenseDraft]) -> Double { (drafts.reduce(0) { $0 + $1.amount } * 100).rounded() / 100 }

    @Test("the right total, or a question", arguments: IndependentMessage.all)
    func messages(message: IndependentMessage) {
        let drafts = (message.source == .words ? reader.readOwnWords(message.text) : reader.read(message.text)).drafts
        let isAsked = drafts.contains { $0.question != nil }
        switch message.expected {
        case .total(let amount): #expect(isAsked || total(drafts) == amount)
        case .asks: #expect(isAsked)
        case .nothing: #expect(isAsked || drafts.isEmpty)
        }
    }

    @Test("rates, metres and hyphenated numbers are worked out, not asked about", arguments: [
        ("Airport cab came to six hundred and eighty, toll on the way was another ninety-five.", [680, 95]), ("tea twenty-five", [25]),
        ("2 kilo atta 42 rupaye kilo", [84]), ("2 metres cloth at 240 rupees a metre", [480]),
    ] as [(String, [Double])])
    func workedOut(text: String, amounts: [Double]) {
        let drafts = reader.readOwnWords(text).drafts
        #expect(drafts.map(\.amount) == amounts)
        #expect(drafts.allSatisfy { $0.question == nil })
    }

    @Test("a ticket that says debited offers its total first")
    func ticket() throws {
        let draft = try #require(reader.read("IRCTC e-ticket PNR 4618293751. Fare Rs. 2184.00 + convenience fee 35.40. Total amount debited: Rs. 2219.40.").drafts.first)
        #expect(draft.amount == 0 && draft.amountChoices == [2219.4, 2184])
    }

    @Test("a paid bill that mentions a due date isn't questioned as unpaid")
    func paid() {
        #expect(reader.read("Order 55121. Total paid Rs 400. The next one is due next month.").drafts.first?.question == nil)
    }
}
