import Foundation
import Testing
@testable import Tula

@Suite("AmountLimits")
struct AmountLimitsTests {

    @Test("accepts everyday and very large amounts, rejects zero, negatives and runaway values")
    func acceptance() {
        #expect(AmountLimits.isAcceptable(0.01))
        #expect(AmountLimits.isAcceptable(9_999_999_999.99))
        #expect(!AmountLimits.isAcceptable(0))
        #expect(!AmountLimits.isAcceptable(-5))
        #expect(!AmountLimits.isAcceptable(10_000_000_000))
        #expect(!AmountLimits.isAcceptable(.infinity))
        #expect(!AmountLimits.isAcceptable(.nan))
    }

    @Test("the limit stays exact to the paisa")
    func exactAtTheCap() {
        let cents = (AmountLimits.maximum * 100).rounded()
        #expect(cents / 100 == AmountLimits.maximum)
    }

    @Test("yen has no decimals")
    func fractionDigits() {
        #expect(Currency.fractionDigits(for: "INR") == 2)
        #expect(Currency.fractionDigits(for: "JPY") == 0)
    }

    @Test("hero amounts keep the design size until they would overflow, then shrink")
    func heroSizing() {
        #expect(AmountHeroSize.fontSize(for: 2_500, currencyCode: "INR", base: 64) == 64)
        let largest = AmountHeroSize.fontSize(for: 9_999_999_999, currencyCode: "INR", base: 64)
        #expect(largest < 64)
        #expect(largest >= 64 * 0.45)
        // The widest amount still fits the space it was sized for.
        let shown = Currency.plainFormat(9_999_999_999, code: "INR")
        #expect(CGFloat(shown.count) * 0.6 * largest <= 330.5)
    }
}
