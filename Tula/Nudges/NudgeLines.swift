//
//  NudgeLines.swift
//  Tula
//
//  The words of every nudge, written and reviewed by hand. Nothing here is
//  generated on the phone, so a line can never state a number the app didn't
//  work out. Rules for new lines: tease the spending, never the person; no
//  guilt, no money advice, and every claim must hold for logged expenses.
//
//  Placeholders: {merchant} {count} {amount} {name}
//

import Foundation

nonisolated struct NudgeLine: Sendable {
    /// Kept in the send history: never reuse or renumber.
    let id: String
    let title: String
    let body: String

    func filled(with candidate: NudgeCandidate, money: (Int) -> String) -> (title: String, body: String) {
        func fill(_ text: String) -> String {
            // {amount} first: user-entered names go in last, so text in them is never expanded.
            text.replacingOccurrences(of: "{amount}", with: candidate.paise.map(money) ?? "")
                .replacingOccurrences(of: "{count}", with: candidate.count.map(String.init) ?? "")
                .replacingOccurrences(of: "{merchant}", with: candidate.merchant ?? "")
                .replacingOccurrences(of: "{name}", with: candidate.name ?? "")
        }
        return (fill(title), fill(body))
    }
}

nonisolated enum NudgeLines {
    /// The line used longest ago, unused ones first. The same facts always
    /// give the same line, so rescheduling never reshuffles the wording.
    static func pick(for candidate: NudgeCandidate, tone: NudgeTone, history: [NudgeState.Sent]) -> NudgeLine? {
        let lastUsed = Dictionary(history.map { ($0.lineID, $0.at) }, uniquingKeysWith: max)
        return lines(kind: candidate.kind, isFood: candidate.isFood, tone: tone).enumerated().min { a, b in
            let (x, y) = (lastUsed[a.element.id] ?? .distantPast, lastUsed[b.element.id] ?? .distantPast)
            return x != y ? x < y : a.offset < b.offset
        }?.element
    }

    static func lines(kind: NudgeKind, isFood: Bool, tone: NudgeTone) -> [NudgeLine] {
        switch (tone, kind) {
        case (.essentials, _): []
        case (.playful, .frequent): isFood ? playfulFood : playfulShop
        case (.playful, .weekend): playfulWeekend
        case (.playful, .goodNews): playfulGoodNews
        case (.playful, .priceRise): playfulPrice
        case (.simple, .frequent): simpleFrequent
        case (.simple, .weekend): simpleWeekend
        case (.simple, .goodNews): simpleGoodNews
        case (.simple, .priceRise): simplePrice
        }
    }

    // MARK: Playful

    private static let playfulFood = [
        NudgeLine(id: "pf1", title: "{merchant}, {count} times in 7 days", body: "Your kitchen is asking about you."),
        NudgeLine(id: "pf2", title: "You and {merchant}", body: "{count} times in 7 days. Should we save you a seat?"),
        NudgeLine(id: "pf3", title: "{merchant} again?", body: "That's {count} times in 7 days. The dal at home feels left out."),
        NudgeLine(id: "pf4", title: "{merchant} misses you already", body: "{count} times in 7 days, well above your usual."),
        NudgeLine(id: "pf5", title: "Pressure cooker: 0. {merchant}: {count}.", body: "The last 7 days, as logged in Tula."),
    ]

    private static let playfulShop = [
        NudgeLine(id: "ps1", title: "{merchant}, {count} times in 7 days", body: "Someone's becoming a regular."),
        NudgeLine(id: "ps2", title: "You and {merchant}", body: "{count} times in 7 days. It's getting serious."),
        NudgeLine(id: "ps3", title: "{merchant} again?", body: "{count} times in 7 days. They must know you by name."),
        NudgeLine(id: "ps4", title: "Big week for {merchant}", body: "{count} times in 7 days, and it's all thanks to you."),
    ]

    private static let playfulWeekend = [
        NudgeLine(id: "pw1", title: "{amount} left this month", body: "The weekend has plans for it. Do you?"),
        NudgeLine(id: "pw2", title: "Friday. Finally.", body: "{amount} left in this month's budget. Choose your weekend wisely."),
        NudgeLine(id: "pw3", title: "Weekend budget check", body: "{amount} left this month. Chai plans, yes. Goa plans, maybe later."),
        NudgeLine(id: "pw4", title: "Your budget wants a quiet weekend", body: "It has {amount} left for the month."),
    ]

    private static let playfulGoodNews = [
        NudgeLine(id: "pg1", title: "{amount} less on {name}", body: "Compared with this point last month. Quietly impressive."),
        NudgeLine(id: "pg2", title: "{name} is behaving itself", body: "{amount} less than this point last month. Don't scare it."),
        NudgeLine(id: "pg3", title: "Who is this new you?", body: "{name} is {amount} below this point last month."),
        NudgeLine(id: "pg4", title: "Small round of applause", body: "{amount} less on {name} than this point last month."),
    ]

    private static let playfulPrice = [
        NudgeLine(id: "pp1", title: "{name} costs {amount} more", body: "Than last time at {merchant}. It hoped you wouldn't notice."),
        NudgeLine(id: "pp2", title: "We saw that, {name}", body: "Up {amount} since last time at {merchant}."),
        NudgeLine(id: "pp3", title: "{name} got a raise", body: "{amount} more than last time at {merchant}. Nobody asked us."),
    ]

    // MARK: Simple

    private static let simpleFrequent = [
        NudgeLine(id: "sf1", title: "{merchant}: {count} times in 7 days", body: "That's more than your usual week."),
    ]
    private static let simpleWeekend = [
        NudgeLine(id: "sw1", title: "{amount} left this month", body: "You're spending a little ahead of your monthly budget."),
    ]
    private static let simpleGoodNews = [
        NudgeLine(id: "sg1", title: "{name} is down {amount}", body: "Compared with this point last month."),
    ]
    private static let simplePrice = [
        NudgeLine(id: "sp1", title: "{name} went up {amount}", body: "Compared with last time at {merchant}."),
    ]
}
