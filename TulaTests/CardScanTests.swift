import Foundation
import Testing
@testable import Tula

@Suite("Card scan · reading")
struct CardTextReaderTests {

    @Test("finds a grouped 16-digit number and keeps only the last 4")
    func groupedNumber() {
        let reading = CardTextReader.read(["HDFC BANK", "4111 1111 1111 1111", "VALID THRU 08/29", "MOHAN"])
        #expect(reading.last4 == "1111")
        #expect(reading.network == .visa)
        #expect(reading.issuer?.name == "HDFC Bank")
    }

    @Test("numbers split over lines, with dashes, or as Amex 4-6-5")
    func shapes() {
        #expect(CardTextReader.read(["5555 5555", "5555 4444"]).last4 == "4444")
        #expect(CardTextReader.read(["5555-5555-5555-4444"]).network == .mastercard)
        let amex = CardTextReader.read(["AMERICAN EXPRESS", "3782 822463 10005"])
        #expect(amex.last4 == "0005")
        #expect(amex.network == .amex)
        #expect(amex.issuer?.name == "American Express")
    }

    @Test("flat-printed numbers: wide gaps, odd separators, one group per line")
    func printed() {
        #expect(CardTextReader.read(["4111  1111   1111  1111"]).last4 == "1111")
        #expect(CardTextReader.read(["5555•5555•5555•4444"]).last4 == "4444")
        #expect(CardTextReader.read(["KOTAK", "5555", "5555", "5555", "4444", "MOHAN"]).last4 == "4444")
        #expect(CardTextReader.read(["55555555", "55554444"]).last4 == "4444")
    }

    @Test("a number on one line beats groups glued across lines")
    func lineFirst() {
        #expect(CardTextReader.read(["Member since 2019", "5555 5555 5555 4444"]).last4 == "4444")
    }

    @Test("a number failing the Luhn check is ignored")
    func luhn() {
        #expect(CardTextReader.read(["4111 1111 1111 1112"]).last4 == nil)
        #expect(CardTextReader.luhn("6080010000000009"))
    }

    @Test("common OCR slips inside digit groups are fixed")
    func lookalikes() {
        #expect(CardTextReader.read(["4111 11l1 1111 1111"]).last4 == "1111")
        #expect(CardTextReader.read(["5555 S555 5555 4444"]).last4 == "4444")
    }

    @Test("phone numbers and dates aren't card numbers")
    func notCards() {
        #expect(CardTextReader.read(["Customer care 1800 266 4332", "Since 2019"]).last4 == nil)
    }

    @Test("networks from the leading digits")
    func networks() {
        #expect(CardNetwork.of("6080010000000009") == .rupay)
        #expect(CardNetwork.of("6521500000000006") == .rupay)
        #expect(CardNetwork.of("5085000000000007") == .rupay)
        #expect(CardNetwork.of("2221000000000009") == .mastercard)
        #expect(CardNetwork.of("6011000000000004") == .discover)
    }

    @Test("bank names match on whole words, specific names first")
    func issuers() {
        #expect(CardTextReader.read(["State Bank of India"]).issuer?.name == "SBI")
        #expect(CardTextReader.read(["Bank of India"]).issuer?.name == "Bank of India")
        #expect(CardTextReader.read(["Taxis welcome"]).issuer == nil)
    }

    @Test("the bank from its website or card name when the logo can't be read")
    func issuerFallbacks() {
        #expect(CardTextReader.read(["Visit www.hdfcbank.com"]).issuer?.name == "HDFC Bank")
        #expect(CardTextReader.read(["sbicard.com/help"]).issuer?.name == "SBI")
        #expect(CardTextReader.read(["MAGNUS"]).issuer?.name == "Axis Bank")
        #expect(CardTextReader.read(["3782 822463 10005"]).issuer?.name == "American Express")
    }

    @Test("credit or debit from the printed words")
    func kind() {
        #expect(CardTextReader.read(["ICICI Bank", "Credit Card"]).isCredit == true)
        #expect(CardTextReader.read(["DEBIT"]).isCredit == false)
        #expect(CardTextReader.read(["Platinum"]).isCredit == nil)
    }
}

@Suite("Card scan · across frames")
struct CardScanAccumulatorTests {

    private func reading(_ lines: String...) -> CardReading { CardTextReader.read(lines) }

    @Test("the number counts after two matching frames")
    func confirmation() {
        var acc = CardScanAccumulator()
        acc.add(reading("4111 1111 1111 1111"))
        #expect(!acc.isComplete)
        acc.add(reading("4111 1111 1111 1111"))
        #expect(acc.isComplete)
        #expect(acc.result.last4 == "1111")
    }

    @Test("a different read resets the count")
    func mismatch() {
        var acc = CardScanAccumulator()
        acc.add(reading("4111 1111 1111 1111"))
        acc.add(reading("5555 5555 5555 4444"))
        #expect(!acc.isComplete)
        acc.add(reading("5555 5555 5555 4444"))
        #expect(acc.result.last4 == "4444")
    }

    @Test("flipping keeps the bank from the front and reads the number on the back")
    func flip() {
        var acc = CardScanAccumulator()
        acc.add(reading("AXIS BANK", "Credit Card"))
        acc.add(reading("4111 1111 1111 1111"))
        acc.flipped()
        #expect(acc.hasAnything && !acc.isComplete)
        acc.add(reading("5555 5555 5555 4444", "Authorised signature"))
        acc.add(reading("5555 5555 5555 4444"))
        #expect(acc.result.issuer?.name == "Axis Bank")
        #expect(acc.result.isCredit == true)
        #expect(acc.result.last4 == "4444")
    }

    @Test("suggested names")
    func names() {
        let hdfc = CardReading(last4: "1111", network: .visa, issuer: CardIssuer.known.first, isCredit: true)
        #expect(hdfc.suggestedName(isCreditAccount: true) == "HDFC Bank Credit Card")
        #expect(hdfc.suggestedName(isCreditAccount: false) == "HDFC Bank")
        let visa = CardReading(last4: "1111", network: .visa)
        #expect(visa.suggestedName(isCreditAccount: false) == "Visa Debit Card")
        #expect(CardReading().suggestedName(isCreditAccount: true) == nil)
    }
}
