import Foundation
import Testing
@testable import Tula

@Suite("Currency format cache")
struct CurrencyFormatCacheTests {

    /// The formatter the code used to build on every call. The cache must match it exactly.
    private func reference(_ amount: Double, code: String, decimals: Bool) -> String? {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        f.locale = Currency.locale(for: code)
        f.maximumFractionDigits = decimals ? 2 : 0
        f.minimumFractionDigits = decimals ? 2 : 0
        return f.string(from: NSNumber(value: amount))
    }

    @Test("cached output matches a freshly built formatter", arguments: ["INR", "USD", "JPY", "EUR"])
    func matchesFreshFormatter(code: String) {
        for amount in [0, 1, 250.5, 1_234_567, -42.25, 99.999] {
            let hasFraction = abs(amount.truncatingRemainder(dividingBy: 1)) > 0.005
            #expect(Currency.plainFormat(amount, code: code) == reference(amount, code: code, decimals: hasFraction))
            #expect(Currency.plainFormat(amount, code: code, showDecimals: true) == reference(amount, code: code, decimals: true))
        }
    }

    @Test("a whole amount after a fractional one keeps no decimals")
    func decimalSettingsDoNotLeak() {
        _ = Currency.plainFormat(10.5, code: "INR")
        #expect(Currency.plainFormat(10, code: "INR") == reference(10, code: "INR", decimals: false))
    }

    @Test("concurrent formatting gives the same results")
    func concurrentUse() async {
        let expected = Currency.plainFormat(1_234.5, code: "INR")
        let results = await withTaskGroup(of: String.self) { group in
            for _ in 0..<200 {
                group.addTask { Currency.plainFormat(1_234.5, code: "INR") }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(results.allSatisfy { $0 == expected })
    }
}
