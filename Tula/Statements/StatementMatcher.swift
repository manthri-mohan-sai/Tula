import Foundation

/// Finds the payments of a statement that are already in Tula, from a bank alert or added by hand. The shop's name can't
/// decide: a bank writes "UPI-MSW*RAVI ST", a person "Vegetables". The amount and the day can, one expense for one payment,
/// so two teas for ₹20 on a day are two again.
nonisolated enum StatementMatcher {
    struct Known: Sendable {
        let id: UUID, date: Date, amount: Double, merchant: String?, account: UUID?
        /// What the entry was read from. A bank alert holds the same reference as the statement.
        let source: String?
        /// The bank's own 12-digit number for it, when `source` has one.
        var number: String?
        /// From another statement, so its day and amount are the bank's own.
        var isImported = false
        /// A transfer or a loan, and not an expense.
        var isMove = false
    }

    struct Payment: Sendable {
        let date: Date, amount: Double, merchant: String?, reference: String?
    }

    /// Cards post a payment a day or more after it was made.
    private static let mostDays = 3
    /// A monthly mandate can keep one number for years.
    private static let mostDaysWithReference = 7

    /// For each payment the known entry that it is, if any.
    static func matches(_ payments: [Payment], in known: [Known], account: UUID?, calendar: Calendar = .current) -> [Known?] {
        var found = [Known?](repeating: nil, count: payments.count), used = Set<UUID>()
        let byAmount = Dictionary(grouping: known) { paise($0.amount) }
        func take(_ expense: Known, for payment: Int) {
            found[payment] = expense
            used.insert(expense.id)
        }
        func days(_ a: Date, _ b: Date) -> Int { Self.days(a, b, calendar) }

        for (i, payment) in payments.enumerated() {
            guard let reference = payment.reference else { continue }
            let same = (byAmount[paise(payment.amount)] ?? []).filter { !used.contains($0.id) && $0.source?.contains(reference) == true && days($0.date, payment.date) <= mostDaysWithReference }
            if let nearest = same.min(by: { days($0.date, payment.date) < days($1.date, payment.date) }) { take(nearest, for: i) }
        }
        // An expense can be changed to one's own share of the bill. The number still tells which payment it was.
        let byNumber = Dictionary(grouping: known.filter { $0.number != nil }) { $0.number! }
        for (i, payment) in payments.enumerated() where found[i] == nil {
            guard let number = bankNumber(payment.reference) else { continue }
            if let changed = byNumber[number]?.first(where: { !used.contains($0.id) && days($0.date, payment.date) <= mostDaysWithReference }) { take(changed, for: i) }
        }
        // The closest first, over the whole statement: otherwise Monday's tea could take Tuesday's.
        var pairs: [(payment: Int, known: Known, distance: Int)] = []
        for (i, payment) in payments.enumerated() where found[i] == nil {
            for expense in byAmount[paise(payment.amount)] ?? [] where !used.contains(expense.id) && !contradicts(expense, payment) {
                let apart = days(payment.date, expense.date), named = isSameName(payment.merchant, expense.merchant)
                let isElsewhere = account != nil && expense.account != nil && expense.account != account
                guard apart <= (expense.isImported ? 0 : named ? mostDays : 1), named || !isElsewhere else { continue }
                pairs.append((i, expense, apart * 8 + (named ? 0 : 4) + (isElsewhere ? 2 : 0) + (expense.isMove ? 1 : 0)))
            }
        }
        for pair in pairs.sorted(by: { ($0.distance, $0.payment) < ($1.distance, $1.payment) }) where found[pair.payment] == nil && !used.contains(pair.known.id) {
            take(pair.known, for: pair.payment)
        }
        return found
    }

    /// What a payment without a match may still be: rounded, posted days later under another name, or added in parts. Too
    /// unsure to leave the payment out, so it is only mentioned.
    static func maybes(_ payments: [Payment], matched: [Known?], in known: [Known], calendar: Calendar = .current) -> [[Known]] {
        var used = Set(matched.compactMap { $0?.id })
        let byDay = Dictionary(grouping: known.filter { !$0.isImported }) { calendar.startOfDay(for: $0.date) }
        return payments.enumerated().map { i, payment in
            guard matched[i] == nil else { return [] }
            let near = (-mostDays...mostDays).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: payment.date)) }.flatMap { byDay[$0] ?? [] }
                .filter { !used.contains($0.id) && !contradicts($0, payment) }
            func named(_ expense: Known) -> Bool { isSameName(payment.merchant, expense.merchant) }
            func gap(_ expense: Known) -> Double { abs(expense.amount - payment.amount) }
            let alike = near.filter { gap($0) < 0.005 || days($0.date, payment.date, calendar) <= 1 && (gap($0) < 1 || named($0) && gap($0) <= payment.amount * 0.05) }
            var maybe = alike.min { (gap($0), days($0.date, payment.date, calendar)) < (gap($1), days($1.date, payment.date, calendar)) }.map { [$0] } ?? []
            if maybe.isEmpty {
                let parts = near.filter { named($0) && days($0.date, payment.date, calendar) <= 1 }
                if parts.count > 1, paise(parts.reduce(0) { $0 + $1.amount }) == paise(payment.amount) { maybe = parts }
            }
            used.formUnion(maybe.map(\.id))
            return maybe
        }
    }

    /// The bank gives every payment its own number, so two numbers are two payments, whatever else is the same.
    private static func contradicts(_ known: Known, _ payment: Payment) -> Bool {
        guard let number = known.number, let other = bankNumber(payment.reference) else { return false }
        return number != other
    }

    static func bankNumber(_ reference: String?) -> String? {
        guard let reference, reference.count == 12, reference.allSatisfy(\.isNumber) else { return nil }
        return reference
    }

    private static func days(_ a: Date, _ b: Date, _ calendar: Calendar) -> Int {
        abs(calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? .max)
    }

    static func paise(_ amount: Double) -> Int { Int((amount * 100).rounded()) }

    static func isSameName(_ a: String?, _ b: String?) -> Bool {
        guard let a = a?.lowercased().filter(\.isLetter), let b = b?.lowercased().filter(\.isLetter), a.count >= 3, b.count >= 3 else { return false }
        return a.contains(b) || b.contains(a)
    }
}

nonisolated extension Statement {
    /// The rows whose money came back: a payment that failed and was reversed, a refund, or a purchase that the card turned
    /// into instalments, which are listed on their own.
    var returned: Set<Int> {
        let goingOut = Dictionary(grouping: rows.indices.filter { !rows[$0].isIncoming }) { StatementMatcher.paise(rows[$0].amount) }
        var found = Set<Int>()
        func days(_ from: Int, _ to: Int) -> Int { Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: rows[from].date), to: Calendar.current.startOfDay(for: rows[to].date)).day ?? .max }
        let incoming = rows.indices.filter { rows[$0].isIncoming }
        func pair(_ fits: (_ paid: Int, _ back: Int) -> Bool, among backs: [Int]) -> [Int] {
            backs.filter { back in
                let candidates = (goingOut[StatementMatcher.paise(rows[back].amount)] ?? []).filter { !found.contains($0) && fits($0, back) }
                guard let paid = candidates.min(by: { abs(days($0, back)) < abs(days($1, back)) }) else { return true }
                found.insert(paid)
                return false
            }
        }
        let rest = pair({ paid, back in narrations[back].reference != nil && narrations[paid].reference == narrations[back].reference && abs(days(paid, back)) <= 30 }, among: incoming)
        _ = pair({ paid, back in
            guard (0...60).contains(days(paid, back)), let shop = narrations[paid].merchant?.lowercased().filter(\.isLetter), shop.count >= 4 else { return false }
            let text = rows[back].text
            guard text.lowercased().filter(\.isLetter).contains(shop) else { return false }
            // On a card nothing else comes in from a shop. In a bank account, a friend can send the same amount back.
            return isCard || StatementReader.has(#"\b(REV|RVSL|REVERS(AL|ED)|REFUND(ED)?|RFND|RETURN(ED)?|RTN|FAILED|CHARGEBACK|CANCEL\w*)\b"#, text)
        }, among: rest)
        return found
    }
}
