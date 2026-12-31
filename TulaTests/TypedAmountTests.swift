import Foundation
import Testing
@testable import Tula

@Suite("Amounts typed on the number pad")
struct TypedAmountTests {
    @Test("the comma is a decimal point only where the phone says so", arguments: [
        ("12,50", "de_DE", 12.5), ("12.50", "de_DE", 12.5), ("1.234,50", "de_DE", 1234.5),
        ("1,25,000", "en_IN", 125_000), ("12.50", "en_IN", 12.5), (" 60 ", "en_IN", 60),
    ])
    func reads(text: String, locale: String, amount: Double) {
        #expect(typedAmount(text, locale: Locale(identifier: locale)) == amount)
    }

    @Test("nothing typed is no amount")
    func empty() { #expect(typedAmount("") == nil) }
}
