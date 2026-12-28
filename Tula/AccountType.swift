import Foundation

/// The choices people see for an account.
///
/// Pay Later works exactly like a credit card (spend now, owe it, pay it off), so it's stored as
/// one with a flag. A new `AccountKind` would turn into a bank on any app that doesn't know it yet.
enum AccountType: CaseIterable, Identifiable {
    case bank, creditCard, payLater, wallet, cash

    var id: Self { self }

    var kind: AccountKind {
        switch self {
        case .bank: .bank
        case .creditCard, .payLater: .creditCard
        case .wallet: .wallet
        case .cash: .cash
        }
    }

    /// Money is owed on it, rather than held in it.
    var owes: Bool { kind == .creditCard }

    var title: String { self == .payLater ? "Pay Later" : kind.displayName }

    var explanation: String {
        switch self {
        case .bank: "Your bank account, including UPI"
        case .creditCard: "You pay the bill every month"
        case .payLater: "You pay the club or shop later"
        case .wallet: "You add money before you spend"
        case .cash: "Cash you have with you"
        }
    }

    var icon: String { self == .payLater ? "clock" : kind.defaultIcon }
}

extension Account {
    var type: AccountType {
        get {
            switch kind {
            case .bank: .bank
            case .creditCard: isPayLater ? .payLater : .creditCard
            case .wallet: .wallet
            case .cash: .cash
            }
        }
        set {
            kind = newValue.kind
            isPayLater = newValue == .payLater
        }
    }
}
