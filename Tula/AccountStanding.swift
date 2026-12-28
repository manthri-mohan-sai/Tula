import Foundation

/// What Tula can truthfully say an account holds or owes, beside what was spent from it.
///
/// Income isn't tracked, so a bank's running balance only ever falls. A bank therefore shows the
/// last balance the user gave, with its date, and never a calculated one. Cash and wallets are
/// topped up inside Tula, so what's left can be worked out, roughly. A card's dues can too, but
/// only from a known starting point: payments Tula wasn't told about would otherwise pile up.
struct AccountStanding: Equatable {
    enum Kind: Equatable {
        case leftToPay
        case paidExtra
        case had(Date)
        case left
        /// More was spent than the user has recorded adding.
        case moreThanNoted
    }

    let kind: Kind
    /// Never negative; `kind` says which way it goes.
    let amount: Double

    /// Nil until the user has given an amount (`check`).
    static func make(account kind: AccountKind, balance: Double, check: (amount: Double, date: Date)?) -> AccountStanding? {
        guard let check else { return nil }
        // Under half a rupee is rounding, not money.
        let settled = abs(balance) < 0.5 ? 0 : balance
        switch kind {
        case .creditCard:
            return AccountStanding(kind: settled < 0 ? .paidExtra : .leftToPay, amount: abs(settled))
        case .bank:
            return AccountStanding(kind: .had(check.date), amount: check.amount)
        case .cash, .wallet:
            return AccountStanding(kind: settled < 0 ? .moreThanNoted : .left, amount: abs(settled))
        }
    }

    var label: String {
        switch kind {
        case .leftToPay: "Left to pay"
        case .paidExtra: "Paid extra"
        case .had(let date): "Had on \(Self.day(date))"
        case .left: "Left"
        case .moreThanNoted: "Not added yet"
        }
    }

    func amountText(code: String) -> String {
        let money = Currency.whole(amount, code: code)
        return kind == .left ? "About \(money)" : money
    }

    /// "Had ₹24,000 on 12 Dec", "About ₹2,400 left".
    func sentence(code: String) -> String {
        let money = Currency.whole(amount, code: code)
        return switch kind {
        case .leftToPay: "\(money) left to pay"
        case .paidExtra: "Paid \(money) extra"
        case .had(let date): "Had \(money) on \(Self.day(date))"
        case .left: "About \(money) left"
        case .moreThanNoted: "\(money) not added yet"
        }
    }

    /// The year only when it isn't this one.
    private static func day(_ date: Date) -> String {
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        let isThisYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(isThisYear ? style : style.year())
    }
}

extension Account {
    /// The last amount the user gave for this account, and when.
    private var lastCheck: (amount: Double, date: Date)? {
        if let latest = adjustments.max(by: { ($0.date, $0.createdAt) < ($1.date, $1.createdAt) }) {
            return (latest.resultingBalance, latest.date)
        }
        return kind != .creditCard && openingBalance != 0 ? (openingBalance, createdAt) : nil
    }

    /// `balance` is `derivedBalance`, passed in where a screen already has it.
    func standing(balance: Double) -> AccountStanding? {
        AccountStanding.make(account: kind, balance: balance, check: lastCheck)
    }

    var standing: AccountStanding? { standing(balance: derivedBalance) }
}

extension Currency {
    /// Whole units, for summary figures; rows keep their exact amounts.
    static func whole(_ amount: Double, code: String) -> String {
        format(amount.rounded(), code: code)
    }
}
