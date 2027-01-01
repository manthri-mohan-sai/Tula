import Foundation

/// Everything still to be paid for deliveries: what is settled up in one go, and what stands on a Pay Later account that
/// each day was put on. Being on that account is not being paid.
@MainActor
struct DeliveryDues {
    struct Tab: Identifiable {
        let account: Account
        let owed: Double
        /// All there is to pay on the account, which is more than `owed` when other things are bought on it too.
        let left: Double
        var id: UUID { account.id }
    }

    let unsettled: [(supplier: Supplier, owed: Double)]
    let tabs: [Tab]

    var total: Double { unsettled.reduce(0) { $0 + $1.owed } + tabs.reduce(0) { $0 + $1.owed } }

    init(_ suppliers: [Supplier], accounts: [Account], today: Date = .now) {
        unsettled = suppliers.filter { $0.loggedFrom == nil }.compactMap { supplier in
            let due = supplier.tally(through: today).due
            return due > 0 ? (supplier, due) : nil
        }
        let logged = Dictionary(grouping: suppliers.filter { $0.loggedFrom != nil && $0.accountID != nil }) { $0.accountID! }
        tabs = accounts.compactMap { account in
            guard let onTab = logged[account.id] else { return nil }
            let left = max(0, account.derivedBalance), owed = Self.owed(onTab, of: left, on: account, today: today)
            return owed >= 0.5 ? Tab(account: account, owed: owed, left: left) : nil
        }
    }

    /// What's left to pay on the account. When other things are bought on it too, no more of it than these deliveries came to.
    ///
    /// On a Pay Later account only what was bought since its deliveries began counts as other things: before that the same
    /// milk was often added by hand under another name, and what was still owed for it is part of what the person pays.
    private static func owed(_ suppliers: [Supplier], of left: Double, on account: Account, today: Date) -> Double {
        let names = Set(suppliers.map { key($0.name) })
        let since: Date = account.isPayLater ? suppliers.compactMap { $0.loggedFrom.flatMap { DayKey.date(from: $0) } }.min() ?? .distantPast : .distantPast
        guard account.expenses.contains(where: { $0.date >= since && !names.contains(key($0.merchant ?? "")) }) else { return left }
        let came = suppliers.reduce(0.0) { total, supplier in
            let since = supplier.loggedFrom.flatMap { DayKey.date(from: $0) }.map { supplier.count(from: $0, through: today).due } ?? 0
            return total + max(since, supplier.loggedThisMonth(through: today).due)
        }
        return min(left, came)
    }

    private static func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Under a delivery's amount for the month: "Settle", "Not paid yet", "₹200 left to pay", "Paid".
    func label(for supplier: Supplier, month: Double, code: String) -> String {
        guard supplier.loggedFrom != nil else { return "Settle" }
        guard let owed = tabs.first(where: { $0.id == supplier.accountID })?.owed else { return "Paid" }
        return owed + 0.5 >= month ? "Not paid yet" : "\(Currency.format(owed, code: code)) left to pay"
    }
}
