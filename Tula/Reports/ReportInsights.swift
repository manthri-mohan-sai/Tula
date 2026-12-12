//
//  ReportInsights.swift
//  Tula
//
//  The monthly report as a short story (CONTRACT.md v1.4): a verdict, wins,
//  things worth a look, and one next step. Rule-based and pure — the same
//  copy goes to the app and to the email payload.
//

import Foundation

// MARK: - Story model (wire format, all optional on MonthlyReport)

nonisolated struct ReportVerdict: Codable, Equatable, Sendable {
    nonisolated enum Tone: String, Codable, Sendable {
        case great, good, steady, watch
    }

    var tone: Tone
    var headline: String
    var sub: String
}

nonisolated struct ReportInsight: Codable, Equatable, Sendable {
    var kind: String
    var title: String
    var detail: String
    /// Rupee impact in paise, when there is one. Ranks the list.
    var amount: Int?
}

nonisolated struct ReportNextStep: Codable, Equatable, Sendable {
    /// `budget` (set a cap), `budgetReview` (raise or keep), `keepGoing`.
    var kind: String
    var title: String
    var category: String?
    /// Suggested monthly amount in paise.
    var amount: Int?
}

nonisolated struct ReportSetAside: Codable, Equatable, Sendable {
    nonisolated struct Line: Codable, Equatable, Sendable {
        var name: String
        var amount: Int
    }

    var total: Int
    var categories: [Line]
}

// MARK: - Recap (local only, never sent)

/// The numbers behind an insight, for the in-app recap. Kept on the device:
/// the server rejects unknown report fields, so this never joins the payload
/// (see `MonthlyReport.wirePayload`).
nonisolated struct RecapHighlight: Codable, Equatable, Sendable {
    nonisolated struct Bar: Codable, Equatable, Sendable {
        var current: Int
        var baseline: Int
        var currentLabel: String
        var baselineLabel: String
        /// The baseline is a limit that was crossed (a budget), not last month.
        var isLimit: Bool
    }

    var kind: String
    /// Large numeral, e.g. "34%" or "₹1,240".
    var figure: String
    /// Words beside the figure, e.g. "less on Shopping".
    var caption: String
    var detail: String
    var bar: Bar?
}

nonisolated struct MonthlyRecap: Codable, Equatable, Sendable {
    var wins: [RecapHighlight]
    var watch: [RecapHighlight]
}

// MARK: - Rules table

nonisolated enum ReportRules {
    static let maxWins = 4
    static let maxWatch = 3
    static let maxTitle = 48
    static let maxHeadline = 80
    static let maxSetAsideCategories = 10
    static let maxDetail = 90

    static let greatDropPct = 10.0
    static let watchRisePct = 10.0
    static let steadyBandPct = 5.0
    static let watchBudgetsOver = 2

    static let categoryDownPct = 15.0
    static let categoryUpPct = 20.0
    /// ₹1,000 in paise.
    static let minCategoryMove = 100_000
    static let topMerchantShareOfIncrease = 0.40
    static let bigExpenseShare = 0.15
    static let weekendShare = 0.45
    static let minExpensesForWeekend = 5
    static let streakWinDays = 7
    static let noSpendWinDays = 3
    /// Budget suggestions round to ₹500.
    static let budgetRounding = 50_000
    static let fewerPurchasesMin = 5
    static let fewerPurchasesPct = 10.0
    static let bigDayShare = 0.20
    static let frequentVisits = 8

    /// Investment / savings categories: reported as "set aside", celebrated,
    /// and excluded from spend comparisons.
    static let setAsideTokens: Set<String> = [
        "investment", "investments", "invest", "investing", "savings", "saving",
        "sip", "sips", "fd", "rd", "ppf", "nps", "stocks", "equity",
    ]
    static let setAsidePhrases = ["mutual fund", "insurance premium", "fixed deposit", "recurring deposit"]

    /// Loan / EMI repayments stay in spend but are never flagged.
    static let loanTokens: Set<String> = ["loan", "loans", "emi", "emis", "repayment", "repayments", "mortgage"]

    nonisolated enum CategoryKind: Equatable, Sendable {
        case spend, setAside, loan
    }

    static func kind(ofCategory name: String) -> CategoryKind {
        let lower = name.lowercased()
        let tokens = Set(lower.split { !$0.isLetter }.map(String.init))
        if !tokens.isDisjoint(with: setAsideTokens)
            || setAsidePhrases.contains(where: { lower.contains($0) }) {
            return .setAside
        }
        if !tokens.isDisjoint(with: loanTokens) { return .loan }
        return .spend
    }
}

// MARK: - Builder input

nonisolated struct ReportInsightsInput: Equatable, Sendable {
    nonisolated struct CategoryDelta: Equatable, Sendable {
        var name: String
        var amount: Int
        var previous: Int
        var isLoan: Bool
        /// Merchant with the largest month-on-month increase in this category.
        var topMerchant: String?
        var topMerchantIncrease: Int
    }

    nonisolated struct OverBudget: Equatable, Sendable {
        var name: String
        var overBy: Int
        var limit: Int
    }

    nonisolated struct Expense: Equatable, Sendable {
        var amount: Int
        var merchant: String?
        var category: String?
        var date: Date
    }

    /// One merchant's spend this month against the month before.
    nonisolated struct MerchantMove: Equatable, Sendable {
        var name: String
        var amount: Int
        var previous: Int
    }

    nonisolated struct DaySpend: Equatable, Sendable {
        var date: Date
        var amount: Int
    }

    nonisolated struct MerchantVisits: Equatable, Sendable {
        var name: String
        var visits: Int
        var amount: Int
    }

    var currency: String
    var monthName: String
    var previousMonthName: String
    var nextMonthName: String
    var hasPrevious: Bool
    /// Spend excludes set-aside categories.
    var spend: Int
    var previousSpend: Int
    var transactions: Int
    var categories: [CategoryDelta]
    var setAside: ReportSetAside?
    var budgetsTotal: Int
    var budgetsOver: [OverBudget]
    /// Biggest non-loan spend expense.
    var biggest: Expense?
    var weekendSpend: Int
    var streakDays: Int
    var noSpendDays: Int
    var billsPaid: Int
    var billsDue: Int

    // Defaults keep older call sites valid; a nil or zero disables the rule.
    var previousTransactions: Int = 0
    /// Merchant with the largest month-on-month decrease.
    var merchantDrop: MerchantMove? = nil
    var biggestDay: DaySpend? = nil
    var frequentMerchant: MerchantVisits? = nil
    /// Picks the wording variant (the month key). Empty = canonical copy.
    var phraseKey: String = ""
}

nonisolated struct ReportStory: Equatable, Sendable {
    var verdict: ReportVerdict
    var wins: [ReportInsight]
    var watch: [ReportInsight]
    var nextStep: ReportNextStep
    var recap: MonthlyRecap
}

// MARK: - Builder

nonisolated enum ReportInsights {

    static func rupees(_ paise: Int, currency: String) -> String {
        Currency.plainFormat((Double(paise) / 100).rounded(), code: currency)
    }

    static func wholePct(_ value: Double) -> Int {
        Int(abs(value).rounded())
    }

    static func clip(_ text: String, _ max: Int) -> String {
        guard text.count > max else { return text }
        return String(text.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func insight(_ kind: String, _ title: String, _ detail: String, _ amount: Int?) -> ReportInsight {
        ReportInsight(kind: kind, title: clip(title, ReportRules.maxTitle),
                      detail: clip(detail, ReportRules.maxDetail), amount: amount)
    }

    /// One rule's result in both shapes: the wire insight and its recap numbers.
    private nonisolated struct Finding {
        var insight: ReportInsight
        var highlight: RecapHighlight
    }

    private static func finding(_ kind: String, _ title: String, _ detail: String, _ amount: Int?,
                                figure: String, caption: String,
                                bar: RecapHighlight.Bar? = nil) -> Finding {
        let insight = insight(kind, title, detail, amount)
        return Finding(insight: insight,
                       highlight: RecapHighlight(kind: kind, figure: figure, caption: caption,
                                                 detail: insight.detail, bar: bar))
    }

    /// Rupee impact first; non-rupee items keep their rule order after.
    private static func ranked(_ items: [Finding], limit: Int) -> [Finding] {
        let indexed = items.enumerated().map { ($0.offset, $0.element) }
        let sorted = indexed.sorted { lhs, rhs in
            let l = lhs.1.insight.amount ?? -1
            let r = rhs.1.insight.amount ?? -1
            return l != r ? l > r : lhs.0 < rhs.0
        }
        return Array(sorted.map(\.1).prefix(limit))
    }

    /// Stable across launches and platforms (FNV-1a), unlike `Hasher`.
    /// An empty key always picks the first, canonical wording.
    static func phraseVariant(key: String, kind: String, count: Int) -> Int {
        guard !key.isEmpty, count > 1 else { return 0 }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in (key + "|" + kind).utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return Int(hash % UInt64(count))
    }

    static func changePct(_ current: Int, _ previous: Int) -> Double? {
        previous > 0 ? Double(current - previous) / Double(previous) * 100 : nil
    }

    static func build(_ input: ReportInsightsInput) -> ReportStory {
        let money = { (paise: Int) in rupees(paise, currency: input.currency) }
        let pick = { (kind: String, options: [String]) -> String in
            options[phraseVariant(key: input.phraseKey, kind: kind, count: options.count)]
        }
        let monthBar = { (current: Int, previous: Int) -> RecapHighlight.Bar in
            RecapHighlight.Bar(current: current, baseline: previous,
                               currentLabel: "\(input.monthName) \(money(current))",
                               baselineLabel: "\(input.previousMonthName) \(money(previous))",
                               isLimit: false)
        }
        let change = input.hasPrevious ? changePct(input.spend, input.previousSpend) : nil
        let overCount = input.budgetsOver.count

        // Verdict
        let tone: ReportVerdict.Tone
        if let change, change <= -ReportRules.greatDropPct, overCount == 0 {
            tone = .great
        } else if (change ?? 0) >= ReportRules.watchRisePct || overCount >= ReportRules.watchBudgetsOver {
            tone = .watch
        } else if (change.map { $0 <= 0 } ?? false) || (input.budgetsTotal > 0 && overCount == 0) {
            tone = .good
        } else {
            tone = .steady
        }

        let headline: String
        let sub: String
        if let change {
            let diff = abs(input.spend - input.previousSpend)
            let pct = wholePct(change)
            let last = input.previousMonthName
            if pct == 0 {
                headline = pick("verdictSame", ["About the same as \(last)", "Almost level with \(last)",
                                                "Steady against \(last)"])
                sub = "\(money(input.spend)) spent in \(input.monthName)"
            } else if change < 0 {
                headline = pick("verdictLess", ["You spent \(pct)% less than \(last)",
                                                "A lighter month than \(last)", "\(pct)% under \(last)"])
                sub = "\(money(diff)) less than \(last)"
            } else {
                headline = pick("verdictMore", ["You spent \(pct)% more than \(last)",
                                                "A heavier month than \(last)", "\(pct)% over \(last)"])
                sub = "\(money(diff)) more than \(last)"
            }
        } else {
            headline = "You spent \(money(input.spend)) in \(input.monthName)"
            sub = "\(input.transactions) expenses logged"
        }
        let verdict = ReportVerdict(tone: tone, headline: clip(headline, ReportRules.maxHeadline),
                                    sub: clip(sub, ReportRules.maxDetail))

        // Wins
        let before = input.previousMonthName
        var wins: [Finding] = []
        if let change, change < 0 {
            let diff = input.previousSpend - input.spend
            let pct = wholePct(change)
            wins.append(finding(
                "spendDown", "Spending down \(pct)%",
                pick("spendDown", ["\(money(diff)) less than \(before)", "\(money(diff)) stayed in your pocket",
                                   "\(money(diff)) under \(before)'s total"]),
                diff, figure: "\(pct)%", caption: "less than \(before)",
                bar: monthBar(input.spend, input.previousSpend)))
        }
        for category in input.categories where category.previous > 0 {
            let drop = category.previous - category.amount
            guard let pct = changePct(category.amount, category.previous),
                  -pct >= ReportRules.categoryDownPct, drop >= ReportRules.minCategoryMove else { continue }
            wins.append(finding(
                "categoryDown", "\(category.name) down \(wholePct(pct))%",
                pick("categoryDown", ["\(money(drop)) less than \(before)", "\(money(drop)) saved against \(before)",
                                      "\(money(drop)) lighter than \(before)"]),
                drop, figure: "\(wholePct(pct))%", caption: "less on \(category.name)",
                bar: monthBar(category.amount, category.previous)))
        }
        if let drop = input.merchantDrop, drop.previous - drop.amount >= ReportRules.minCategoryMove {
            let less = drop.previous - drop.amount
            wins.append(finding(
                "merchantDown", "\(drop.name) down \(money(less))", "Less there than in \(before)", less,
                figure: money(less), caption: "less at \(drop.name)",
                bar: monthBar(drop.amount, drop.previous)))
        }
        if input.budgetsTotal > 0 {
            let total = input.budgetsTotal
            if overCount == 0 {
                wins.append(finding(
                    "budgetsKept", "Every budget kept",
                    pick("budgetsKeptAll", ["All \(total) budgets stayed within limit",
                                            "Not one of your \(total) budgets went over",
                                            "\(total) budgets, \(total) kept"]),
                    nil, figure: "\(total)", caption: "budgets kept"))
            } else if total - overCount > 0 {
                let kept = total - overCount
                wins.append(finding(
                    "budgetsKept", "\(kept) of \(total) budgets kept",
                    pick("budgetsKeptSome", ["Those stayed within limit all month", "They held all month",
                                             "Each of those finished under its limit"]),
                    nil, figure: "\(kept) of \(total)", caption: "budgets kept"))
            }
        }
        if let setAside = input.setAside, setAside.total > 0 {
            let invested = setAside.categories.contains {
                ReportRules.kind(ofCategory: $0.name) == .setAside && $0.name.lowercased().contains("invest")
            }
            let verb = invested ? "invested" : "set aside"
            wins.append(finding(
                "setAside", "\(money(setAside.total)) \(verb)",
                pick("setAside", ["That's paying your future self", "Money working for later",
                                  "Future you says thanks"]),
                setAside.total, figure: money(setAside.total), caption: verb))
        }
        if input.streakDays >= ReportRules.streakWinDays {
            wins.append(finding(
                "streak", "\(input.streakDays)-day logging streak",
                pick("streak", ["You kept Tula up to date every day", "Not a single day missed",
                                "Every day accounted for"]),
                nil, figure: "\(input.streakDays)", caption: "day logging streak"))
        }
        if input.noSpendDays >= ReportRules.noSpendWinDays {
            wins.append(finding(
                "noSpend", "\(input.noSpendDays) no-spend days",
                pick("noSpend", ["Days you spent nothing at all", "Days your wallet stayed shut",
                                 "Days with zero spending"]),
                nil, figure: "\(input.noSpendDays)", caption: "no-spend days"))
        }
        if input.billsDue > 0, input.billsPaid >= input.billsDue {
            wins.append(finding(
                "billsPaid", "All \(input.billsDue) bills paid",
                pick("billsPaid", ["Every bill was logged this month", "Nothing left hanging",
                                   "All paid, none missed"]),
                nil, figure: "\(input.billsDue)", caption: "bills paid"))
        }
        let fewer = input.previousTransactions - input.transactions
        if input.previousTransactions > 0, fewer >= ReportRules.fewerPurchasesMin,
           Double(fewer) >= Double(input.previousTransactions) * ReportRules.fewerPurchasesPct / 100 {
            wins.append(finding(
                "fewerPurchases", "\(fewer) fewer purchases",
                "\(input.transactions) this month, \(input.previousTransactions) in \(before)", nil,
                figure: "\(fewer)", caption: "fewer purchases",
                bar: RecapHighlight.Bar(current: input.transactions, baseline: input.previousTransactions,
                                        currentLabel: "\(input.monthName) \(input.transactions)",
                                        baselineLabel: "\(before) \(input.previousTransactions)",
                                        isLimit: false)))
        }

        // Worth a look
        var watch: [Finding] = []
        var categoryUps: [(name: String, increase: Int, previous: Int)] = []
        for category in input.categories where category.previous > 0 && !category.isLoan {
            let increase = category.amount - category.previous
            guard let pct = changePct(category.amount, category.previous),
                  pct >= ReportRules.categoryUpPct, increase >= ReportRules.minCategoryMove else { continue }
            var detail = "\(money(increase)) more than \(before)"
            if let merchant = category.topMerchant,
               Double(category.topMerchantIncrease) >= Double(increase) * ReportRules.topMerchantShareOfIncrease {
                detail += " — mostly \(merchant)"
            }
            watch.append(finding(
                "categoryUp", "\(category.name) up \(wholePct(pct))%", detail, increase,
                figure: "\(wholePct(pct))%", caption: "more on \(category.name)",
                bar: monthBar(category.amount, category.previous)))
            categoryUps.append((category.name, increase, category.previous))
        }
        for over in input.budgetsOver where ReportRules.kind(ofCategory: over.name) != .loan {
            let spent = over.limit + over.overBy
            watch.append(finding(
                "budgetOver", "\(over.name) budget over by \(money(over.overBy))",
                "Spent \(money(spent)) of \(money(over.limit))", over.overBy,
                figure: money(over.overBy), caption: "over on \(over.name)",
                bar: RecapHighlight.Bar(current: spent, baseline: over.limit,
                                        currentLabel: "Spent \(money(spent))",
                                        baselineLabel: "Budget \(money(over.limit))", isLimit: true)))
        }
        var bigExpenseDay: Date?
        if let biggest = input.biggest, input.spend > 0, input.transactions > 1,
           Double(biggest.amount) >= Double(input.spend) * ReportRules.bigExpenseShare {
            let share = Int((Double(biggest.amount) / Double(input.spend) * 100).rounded())
            let place = biggest.merchant ?? biggest.category ?? "one purchase"
            let day = biggest.date.formatted(.dateTime.day().month(.abbreviated))
            watch.append(finding(
                "bigExpense", "One expense was \(share)% of the month",
                "\(money(biggest.amount)) at \(place) on \(day)", biggest.amount,
                figure: "\(share)%", caption: "of the month in one expense"))
            bigExpenseDay = biggest.date
        }
        // Skipped when the big expense already explains that day.
        if let day = input.biggestDay, input.spend > 0, input.transactions > 1,
           Double(day.amount) >= Double(input.spend) * ReportRules.bigDayShare,
           bigExpenseDay.map({ !Calendar.current.isDate($0, inSameDayAs: day.date) }) ?? true {
            let share = Int((Double(day.amount) / Double(input.spend) * 100).rounded())
            let label = day.date.formatted(.dateTime.day().month(.abbreviated))
            watch.append(finding(
                "bigDay", "One day took \(share)% of the month", "\(money(day.amount)) on \(label)", day.amount,
                figure: "\(share)%", caption: "of the month in one day"))
        }
        if input.transactions >= ReportRules.minExpensesForWeekend, input.spend > 0,
           Double(input.weekendSpend) >= Double(input.spend) * ReportRules.weekendShare {
            let share = Int((Double(input.weekendSpend) / Double(input.spend) * 100).rounded())
            watch.append(finding(
                "weekends", "Weekends took \(share)% of spending",
                "\(money(input.weekendSpend)) on Saturdays and Sundays", input.weekendSpend,
                figure: "\(share)%", caption: "spent on weekends"))
        }
        if let merchant = input.frequentMerchant, merchant.visits >= ReportRules.frequentVisits {
            watch.append(finding(
                "frequentMerchant", "\(merchant.visits) visits to \(merchant.name)",
                "\(money(merchant.amount)) there this month", merchant.amount,
                figure: "\(merchant.visits)", caption: "visits to \(merchant.name)"))
        }
        if input.noSpendDays == 0, input.transactions > 0 {
            watch.append(finding(
                "noSpendTip", "Try a no-spend day", "One day a week with nothing spent adds up quickly", nil,
                figure: "0", caption: "no-spend days"))
        }

        let winFindings = ranked(wins, limit: ReportRules.maxWins)
        let watchFindings = ranked(watch, limit: ReportRules.maxWatch)
        let rankedWins = winFindings.map(\.insight)
        let rankedWatch = watchFindings.map(\.insight)

        // Next step from the biggest worth-a-look item.
        let nextStep: ReportNextStep
        let top = rankedWatch.first
        if top?.kind == "categoryUp",
           let up = categoryUps.first(where: { top?.amount == $0.increase && top?.title.hasPrefix($0.name + " up") == true }) {
            let rounding = ReportRules.budgetRounding
            let suggested = Swift.max(rounding, Int((Double(up.previous) / Double(rounding)).rounded()) * rounding)
            nextStep = ReportNextStep(
                kind: "budget",
                title: clip("Cap \(up.name) at \(money(suggested)) in \(input.nextMonthName)", ReportRules.maxTitle),
                category: up.name, amount: suggested)
        } else if top?.kind == "budgetOver",
                  let over = input.budgetsOver.first(where: { top?.amount == $0.overBy && top?.title.hasPrefix($0.name + " budget") == true }) {
            let rounding = ReportRules.budgetRounding
            let raised = Int((Double(over.limit + over.overBy) / Double(rounding)).rounded(.up)) * rounding
            nextStep = ReportNextStep(
                kind: "budgetReview",
                title: clip("Raise or keep your \(over.name) budget", ReportRules.maxTitle),
                category: over.name, amount: raised)
        } else {
            let goal = Swift.max(ReportRules.streakWinDays, input.streakDays + 7)
            nextStep = ReportNextStep(kind: "keepGoing",
                                      title: clip("Keep it going — aim for a \(goal)-day streak", ReportRules.maxTitle),
                                      category: nil, amount: nil)
        }

        return ReportStory(verdict: verdict, wins: rankedWins, watch: rankedWatch, nextStep: nextStep,
                           recap: MonthlyRecap(wins: winFindings.map(\.highlight),
                                               watch: watchFindings.map(\.highlight)))
    }
}
