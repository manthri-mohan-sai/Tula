import Foundation
import Testing
@testable import Tula

@Suite("Account standing")
@MainActor
struct AccountStandingTests {
    private let day = TestCalendar.day(2026, 12, 12)

    @Test("should say nothing until the user has given an amount", arguments: AccountKind.allCases)
    func unknown(kind: AccountKind) {
        #expect(AccountStanding.make(account: kind, balance: -5000, check: nil) == nil)
    }

    @Test("should show a bank's last given amount, not the one spending has eaten into")
    func bank() {
        let standing = AccountStanding.make(account: .bank, balance: -80_000, check: (24_000, day))
        #expect(standing == AccountStanding(kind: .had(day), amount: 24_000))
    }

    @Test("should show what's left to pay on a card, and overpayment as extra")
    func card() {
        #expect(AccountStanding.make(account: .creditCard, balance: 2387, check: (2387, day))
                == AccountStanding(kind: .leftToPay, amount: 2387))
        #expect(AccountStanding.make(account: .creditCard, balance: -500, check: (0, day))
                == AccountStanding(kind: .paidExtra, amount: 500))
        #expect(AccountStanding.make(account: .creditCard, balance: -0.2, check: (0, day))
                == AccountStanding(kind: .leftToPay, amount: 0))
    }

    @Test("should never show cash or a wallet below zero", arguments: [AccountKind.cash, .wallet])
    func cash(kind: AccountKind) {
        #expect(AccountStanding.make(account: kind, balance: 2400, check: (3000, day))
                == AccountStanding(kind: .left, amount: 2400))
        #expect(AccountStanding.make(account: kind, balance: -300, check: (3000, day))
                == AccountStanding(kind: .moreThanNoted, amount: 300))
    }
}
