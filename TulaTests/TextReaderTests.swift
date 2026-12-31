import Foundation
import Testing
@testable import Tula

/// Messages of every kind people share. The rule that matters most: an amount is right, or it is asked about.
struct SharedMessage: Sendable, CustomTestStringConvertible {
    enum Expected: Sendable, Equatable {
        case amounts([Double])
        /// Known to be hard: anything but a confident wrong answer.
        case asks
        case nothing
    }
    let kind: String, expected: Expected, text: String
    var testDescription: String { String(text.prefix(60)) }
    enum Kind: String { case payment, document, words, notSpending }
    init(_ kind: Kind, _ expected: Expected, _ text: String) { self.kind = kind.rawValue; self.expected = expected; self.text = text }

    static let all: [SharedMessage] = [
        .init(.document, .amounts([499]), "Order #7781\nMRP: ₹599\nDiscount: ₹100\nDelivery: ₹0\nAmount paid: ₹499"),
        .init(.document, .amounts([602]), "Your Swiggy order #198273645 from Paradise Biryani has been delivered. Item total ₹540, delivery fee ₹35, GST ₹27. Bill total: ₹602. Rate your order!"),
        .init(.document, .amounts([1199]), "Hi Mohan, your Amazon.in order of \"boAt Rockerz 255 Neckband\" has shipped. Order #408-2231187-5518730. Order Total: Rs. 1,199.00. Arriving Friday, 2 January."),
        .init(.document, .asks, "Flipkart: Order placed! Your order for Prestige Rice Cooker 1.8 L (OD331298765432109000) worth Rs.1899 will be delivered by Jan 3. You saved Rs.901 on this order."),
        .init(.document, .amounts([536.25]), "Zomato order summary\nChicken Dum Biryani x 2 ₹580\nCoke 750ml x 1 ₹45\nTaxes ₹31.25\nPromo -(₹120)\nGrand total ₹536.25"),
        .init(.document, .amounts([432]), "Blinkit: Your order is on its way! 7 items, Rs 432. Paid using UPI. Delivery in 9 mins."),
        .init(.document, .amounts([1130]), "BigBasket order BBO-90887123 confirmed for tomorrow 7am-9am. Basket value ₹1,340. Savings ₹210. To pay on delivery: ₹1,130"),
        .init(.document, .amounts([1859]), "Thank you for shopping with Myntra! 2 items | Total MRP ₹4,598 | Discount on MRP -₹2,759 | Platform fee ₹20 | Total Amount ₹1,859"),
        .init(.document, .amounts([559]), "Your BookMyShow booking is confirmed. Booking ID WKR8J2P. Pushpa 3, INOX GVK One, 4 Jan 9:30 PM, Seats H12, H13. Ticket amount 500.00, convenience fee 59.00, total 559.00"),
        .init(.document, .amounts([84]), "Rapido ride completed. Trip fare ₹84, 5.2 km, 17 min. Collected in cash by captain Srinivas."),
        .init(.document, .amounts([1163.6]), "IRCTC: PNR 4512345678, Train 12727 GODAVARI EXP, 05-01-2027, SC-HYB, 3A, S5 32. Fare 1140 + Conv fee 23.60. Total charged Rs 1163.60"),
        .init(.document, .amounts([349]), "Meesho order confirmed\nCotton kurti (L)\nPrice 389\nCoupon MEE50 applied -50\nCash on delivery charge 10\nOrder total 349"),
        .init(.document, .amounts([1284]), "TGSPDCL: Bill for USC 101234567 dated 28-12-2026. Units 212. Current charges Rs 1,284. Arrears Rs 0. Net amount payable Rs 1,284. Due date 11-01-2027."),
        .init(.document, .amounts([588.82]), "Airtel bill for 9876543210: Previous balance ₹589, Payment received ₹589, Current charges ₹499, GST ₹89.82, Amount due ₹588.82 by 12 Jan."),
        .init(.document, .amounts([2419]), "INVOICE 2026/1187\nSri Sai Auto Works\nBrake pads 1,450\nLabour 600\nSubtotal 2,050\nCGST 9% 184.50\nSGST 9% 184.50\nTotal 2,419.00\nPAID"),
        .init(.document, .amounts([1178.82]), "ACT Fibernet: We have received your payment of Rs.1,178.82 towards invoice HYD-8876512. Thank you!"),
        .init(.document, .amounts([1000]), "Apollo Diagnostics receipt no 55812. Lipid profile 650, HbA1c 480, home collection 100, discount 230. Net paid Rs 1000."),
        .init(.document, .amounts([855]), "Gas booking confirmed. Booking no 700123. HP Gas 14.2 kg refill price Rs.855.00. Pay on delivery."),
        .init(.document, .amounts([24500]), "School fee receipt: Term 3, Class 4B. Tuition fee 18,000; transport 6,500; late fee 0; Total received 24,500. Receipt 4471."),
        .init(.document, .amounts([3465]), "Society maintenance for Jan 2027: Flat 402, 1,250 sq ft @ 2.5 = 3,125. Water 340. Previous due 0. Total payable 3,465. Pay by 10th."),
        .init(.words, .asks, "Forwarded: bro lunch was 1240 total, we were 4, so 310 each. Send me yours"),
        .init(.words, .amounts([800, 350]), "paid the plumber 800 and bought a tap for 350 from sri lakshmi hardware"),
        .init(.words, .asks, "Ravi: the cab was 640\nKiran: I paid 640, you owe me 320\nRavi: ok sending"),
        .init(.words, .amounts([1940]), "anna 2 kg mutton tesa 1700 ayyindi, chicken 1 kg 240"),
        .init(.words, .amounts([1460]), "Amma medicines from Apollo 1,460. She said tablets are for 30 days"),
        .init(.words, .asks, "got the shoes finally! 2499 down from 3999 at Metro"),
        .init(.words, .asks, "Meeting at 5, then dinner at Barbeque Nation, booked for 6 people at 899 per head"),
        .init(.words, .amounts([450]), "450 at Swiggy"),
        .init(.payment, .amounts([250]), "Paid ₹250 to Lakshmi Tiffins\nUPI Ref No 436512347788\n30 Dec 2026, 8:42 am"),
        .init(.payment, .amounts([1500]), "You paid Rs 1,500 to K RAMESH via PhonePe. Transaction ID T2612301842551234567890. Debited from XXXXXX4471"),
        .init(.payment, .amounts([85]), "Google Pay\n₹85.00\nTo: Sai Ram Kirana\nCompleted · 29 Dec, 7:15 pm\nUPI transaction ID 612398745511\nFrom: SBI 2231"),
        .init(.payment, .amounts([64]), "Paytm: Payment of Rs.64 to Hyderabad Metro Rail successful. Wallet balance Rs.436. Order ID 22998811"),
        .init(.payment, .amounts([2000]), "Money sent successfully! ₹2,000 to Suresh Kumar (suresh.k@okaxis). Ref 998812736455. You have won a cashback of ₹12"),
        .init(.notSpending, .nothing, "Payment of ₹349 to Netflix FAILED. Any amount debited will be refunded in 3-5 days. Ref 77120034"),
        .init(.notSpending, .nothing, "MEGA SALE! Flat 60% off on 1,000+ styles. Shirts from ₹399. Use code NEW200 to get ₹200 off on orders above ₹1,499. Shop now!"),
        .init(.notSpending, .nothing, "Your Amazon order #405-8812 for Rs. 2,349 has been cancelled. Refund of Rs. 2,349 will be credited in 5-7 business days."),
        .init(.notSpending, .nothing, "Quotation: Modular kitchen, 10x8 ft, plywood carcass: 1,85,000. With acrylic finish 2,20,000. Valid till 15 Jan. Advance 50%"),
        .init(.notSpending, .nothing, "Refund of ₹799 for your Myntra return has been processed to your bank account ending 4471."),
        .init(.notSpending, .nothing, "Congratulations! You are pre-approved for a personal loan of Rs 5,00,000 at 10.99%. EMI starts at Rs 2,149/lakh. Apply now"),
        .init(.document, .amounts([6240]), "Reminder: your LIC premium of Rs 6,240 for policy 654321987 is due on 15/01/2027. Ignore if already paid."),
        .init(.document, .amounts([347]), "Dunzo Daily | Order DZ-5521 delivered\nSubtotal 318\nHandling 9\nTip 20\nYou paid 347"),
        .init(.document, .amounts([876]), "Hi, your Nykaa order NYK-3345120 is packed. Items: Kajal, Sunscreen SPF50. Payable: Rs.876 (COD)"),
        .init(.document, .amounts([606.9]), "Domino's: Thanks for ordering! Farmhouse Medium 459, Garlic Bread 119, CGST+SGST 28.90, Total Payable Rs 606.90"),
        .init(.document, .amounts([4054]), "MakeMyTrip e-ticket\nHYD to BLR, 6E 512, 09 Jan\nBase fare 3,210\nTaxes 844\nTotal paid 4,054"),
        .init(.document, .amounts([24990]), "Croma tax invoice CRHY0098812: LG 260L refrigerator 27,990.00 less exchange 3,000.00. Invoice value 24,990.00"),
        .init(.document, .amounts([213.47]), "Uber receipt: Your Monday trip with Uber. Total ₹213.47. Trip fare ₹198.20, Booking fee ₹15.27"),
        .init(.document, .amounts([471.41]), "Vi postpaid bill generated for 90XXXXXX12. Bill amount Rs. 471.41, pay by 20-Jan-27."),
        .init(.document, .amounts([612]), "Your water bill (HMWSSB) CAN 612345678: Demand Rs.612, Arrears Rs.0, Net payable Rs.612"),
        .init(.document, .amounts([482]), "Ratnadeep Super Market\nBill No 88123\nAashirvaad Atta 5kg 289\nTomato 1.2kg 48\nSurf Excel 1kg 145\nNet Amt 482"),
        .init(.document, .amounts([431]), "Tata 1mg: Order PO612-887 confirmed. Telma 40 (30 tabs) and Shelcal 500. MRP 512, you pay 431."),
        .init(.document, .amounts([500]), "FASTag recharge receipt - Vehicle TS09EX1234 - Recharge Rs 500 - Convenience fee Rs 0 - Total Rs 500"),
        .init(.document, .amounts([1448]), "Urban Company booking completed: AC service (2 units) 1,098 + parts 350. Amount collected 1,448"),
        .init(.payment, .amounts([2150]), "Dear Customer, Rs.2,150.00 debited from A/c XX4471 on 29-12-26 to VPA ratnadeep@ybl. UPI Ref 636512998712. Not you? Call 18002586161 -HDFC Bank"),
        .init(.payment, .amounts([780]), "ICICI Bank Acct XX902 debited for Rs 780.00 on 30-Dec-26; SRI BALAJI PETROL credited. UPI:636599812234."),
        .init(.payment, .amounts([3499]), "Alert: You've spent INR 3,499.00 on your SBI Card ending 8812 at DECATHLON on 28/12/26."),
        .init(.payment, .amounts([120]), "Paid Rs.120 to Chai Kings via UPI. Ref: 636500012398. Bal: Rs.8,220.10"),
        .init(.payment, .amounts([940]), "PhonePe: ₹940 paid to Vijaya Medicals. Txn ID T261230991245. Debited from HDFC XX4471"),
        .init(.payment, .amounts([60]), "Kotak: Sent Rs.60.00 from Kotak Bank AC X3321 to q88123@ybl on 30-12-26. UPI Ref 636577123498"),
        .init(.payment, .amounts([15240]), "CRED: payment of ₹15,240 towards your HDFC credit card ending 1120 was successful. Ref CR8812"),
        .init(.payment, .amounts([35]), "Your UPI transaction of Rs 35.00 to METRO CASH KIRANA is successful. UTR 636512340099"),
        .init(.words, .amounts([2000]), "diesel 2000 at hp bunk near kompally"),
        .init(.words, .amounts([560]), "Mohan I spent 560 on Ravi's gift, wrapped it also"),
        .init(.words, .amounts([560]), "veggies 340 fruits 220 from rythu bazar"),
        .init(.words, .amounts([500]), "kiran took 500 for the match tickets yesterday"),
        .init(.words, .amounts([250]), "haircut and beard 250 at naturals"),
        .init(.words, .amounts([90]), "bhai auto wale ko 90 diye"),
        .init(.words, .amounts([780]), "ordered biryani from bawarchi, came to 780 with delivery"),
        .init(.words, .amounts([885]), "Dad's eye checkup cost 700 plus drops for 185"),
        .init(.words, .amounts([260]), "we split the pizza, my share was 260"),
        .init(.words, .amounts([1598]), "bought 2 shirts for 1598 in westside sale"),
        .init(.notSpending, .nothing, "Hurry! Your Swiggy coupon worth ₹125 expires tonight. Order above ₹349 to use it."),
        .init(.notSpending, .nothing, "Your Zomato order #7712 was cancelled by the restaurant. ₹412 will be refunded to your original payment method."),
        .init(.notSpending, .nothing, "Transaction of Rs.1,999 at AMAZON declined on your card XX8812 due to insufficient funds."),
        .init(.notSpending, .nothing, "Dear Customer, your A/c XX4471 is credited with Rs 62,000.00 on 31-12-26 by NEFT from AGRIDENCE."),
        .init(.notSpending, .nothing, "482913 is your OTP for a payment of Rs 2,340 at MYNTRA. Do not share it with anyone."),
        .init(.notSpending, .nothing, "Estimate for painting 2BHK: labour 18,000, material 22,500, total 40,500. Work starts after confirmation."),
        .init(.notSpending, .nothing, "Suresh has requested ₹300 from you on Google Pay. Open the app to pay."),
        .init(.notSpending, .nothing, "Cashback of ₹50 credited to your Paytm wallet for your last recharge."),
        .init(.notSpending, .nothing, "Get a Pixel 9 at just Rs 49,999 with bank offers. Limited stock!"),
        .init(.words, .asks, "see you at dinner, table for 4 at 8:30"),
    ]
}

@MainActor
@Suite("Reading shared text")
struct TextReaderTests {
    private let now = Date(timeIntervalSince1970: 1_798_696_800)       // 31 Dec 2026, 06:00 UTC
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }
    private let account = Account(name: "HDFC Bank", kind: .bank)

    private func read(_ text: String) -> TextReading {
        let named = Dictionary(uniqueKeysWithValues: categories.map { ($0.name, $0) })
        let rules = SeedData.defaultMerchantRules.map { MerchantRule(pattern: $0.pattern, category: named[$0.categoryName]) }
        return TextReader(interpreter: ExpenseInterpreter(accounts: [account], categories: categories, merchantRules: rules,
                                                         defaultAccount: account, referenceDate: now)).read(text)
    }

    @Test("sorted right, and never a wrong amount without a question", arguments: SharedMessage.all)
    func messages(message: SharedMessage) {
        let reading = read(message.text)
        #expect(reading.kind.rawValue == message.kind)
        let found = reading.drafts.map(\.amount), isAsked = reading.drafts.contains { $0.question != nil }
        switch message.expected {
        case .nothing: #expect(found.isEmpty && reading.notice != nil)
        case .asks: #expect(isAsked)
        case .amounts(let amounts): #expect(found == amounts || found.reduce(0, +) == amounts.reduce(0, +))
        }
    }

    @Test("no figure with a clear role: nothing is chosen, and the likely ones are offered")
    func noEvidence() throws {
        let draft = try #require(read("Flipkart: your order for a rice cooker (OD33129876) worth Rs.1899 is confirmed. You saved Rs.901").drafts.first)
        #expect(draft.amount == 0 && !draft.isValid)
        #expect(draft.amountEvidence == nil)
        #expect(draft.amountChoices == [1899])
        #expect(draft.question != nil)
    }

    @Test("two totals that disagree are asked about")
    func twoTotals() {
        let amount = DocumentAmount("Order 55121\nTotal 540\nAmount paid 500")
        #expect(amount.value == nil)
        #expect(amount.choices == [500, 540])
    }

    @Test("each figure gets its part from the label beside it")
    func roles() {
        let text = "Order #7781 on 28-12-2026 for 98765 43210\nMRP: ₹599\nDiscount: ₹100\nGST 18% ₹20\nDelivery in 9 mins\nSubtotal ₹499\nTotal ₹519\nUPI Ref 436512347788"
        let figures = MoneyFigure.all(in: text).filter(\.isMarked)
        #expect(figures.map(\.role) == [.mrp, .discount, .tax, .subtotal, .total])
        #expect(DocumentAmount(text).evidence == AmountEvidence(role: .total, excerpt: "Total ₹519"))
    }

    @Test("a bank message that can't be read isn't handed to another reader")
    func noFallThrough() {
        let reading = read("Your a/c XX4471 was debited. Ref 636512998712. Call us if this wasn't you")
        #expect(reading.kind == .payment)
        #expect(reading.drafts.isEmpty && reading.notice != nil)
    }

    @Test("anything shaped like a bank alert stays with the bank parser", arguments: [
        ("Dear SBI UPI User, ur A/cX1234 credited by Rs500 on 10Dec26 by (Ref no 434512345678)", []),
        ("Your A/C X1234 has a new mandate. Ref 434512345678", []), ("OTP: 445566 for INR 1,250.00 on HDFC Bank Card x1234", []),
        ("Rs.649 will be debited on 12-12-26 from A/c XX1234 for Netflix mandate", []), ("Rs.450 debited from your account for the transaction", [450]),
    ] as [(String, [Double])])
    func alerts(text: String, amounts: [Double]) {
        let reading = read(text)
        #expect([.payment, .notSpending].contains(reading.kind))
        #expect(reading.drafts.map(\.amount) == amounts)
    }

    @Test("a card bill payment is questioned, and money coming in is not an expense")
    func notSpends() {
        #expect(read("CRED: payment of ₹15,240 towards your HDFC credit card ending 1120 was successful. Ref CR8812").drafts.first?.question != nil)
        #expect(read("Dear Customer, your A/c XX4471 is credited with Rs 62,000.00 on 31-12-26 by NEFT").drafts.isEmpty)
    }

    @Test("a delivery or due date is not the day it was spent")
    func futureDate() { #expect(read("Order 55121 total Rs 400. Arriving 01-01-2027").drafts.first?.date == now) }

    @Test("the shop is a brand or the heading, never an ordinary word", arguments: [
        ("INVOICE\nSri Sai Auto Works\nLabour 600\nTotal 600", "Sri Sai Auto Works"), ("Thank you for shopping with Myntra! Order total 400", "Myntra"),
        ("School fee receipt 44712. Total received 24,500", nil),
    ] as [(String, String?)])
    func shops(text: String, shop: String?) { #expect(read(text).drafts.first?.merchant == shop) }

    @Test("a coupon someone paid for is a purchase", arguments: [
        ("55 for dinner parcel and 650 for new year meals coupon of which 350 for non veg and 300 for veg and 220 for lunch at Mayur club", 925),
        ("650 for meals coupon", 650), ("spent 300 before the offer expires", 300), ("paid 450 for limited time pizza offer", 450),
    ] as [(String, Double)])
    func paidCoupon(text: String, total: Double) {
        let reading = read(text)
        #expect(reading.kind == .words)
        #expect(reading.drafts.reduce(0) { $0 + $1.amount } == total)
    }

    @Test("a coupon being offered is not", arguments: [
        "Use coupon SAVE50 and get Rs 50 off", "Your coupon worth Rs 100 is waiting", "Coupon code NEW20 for 20% off above Rs 499",
        "Got a craving? Pizza at just Rs 99. Hurry!", "Redeem your birthday coupon: flat Rs 200 on orders above Rs 999",
    ])
    func offeredCoupon(text: String) { #expect(read(text).drafts.isEmpty) }
}
