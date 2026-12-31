import Foundation

/// What the card asks, and why. Code branches on `kind`; `text` is only for people and may be translated.
struct EntryQuestion: Equatable {
    enum Kind: String {
        /// "split 3 ways", "my share": the whole or a part of it.
        case share
        /// "50 off", "20%": before or after the reduction.
        case reduction
        /// "OTP 482910", "bill no 45": a figure that names something.
        case reference
        /// "5 of 12".
        case instalment
        /// "780 including 70", "5000 out of 20000": two figures about one payment.
        case partOfTotal
        /// Two figures could each be the price, or both could.
        case twoPrices
        /// The words allow another number, or the number is unusually large.
        case reading
        /// Stated total and parts disagree, or a unit price has no count.
        case arithmetic
        /// A figure the reading has no place for.
        case unexplained
        case account, date
    }
    var kind: Kind
    var text: String
}

/// A value the parser read, how sure it is, and what to ask when it isn't.
struct ParsedField<Value> {
    var value: Value
    var confidence: FieldConfidence
    var question: EntryQuestion? = nil
}

/// One thing bought. `linePrice` covers the whole quantity, like `LineItem.price`.
struct ItemDraft: Equatable {
    var name: String
    var quantity: Double? = nil
    var unit: String? = nil
    var linePrice: Double? = nil
    /// Where the person put it in the items sheet: a category other than the expense's, and a subcategory.
    var categoryID: UUID? = nil
    var subcategory: String? = nil
    var isPlaced = false
}

struct EntryDraft {
    var amount: ParsedField<Double>
    /// Other figures the amount might be, best first, for one-tap correction. Empty when there is no doubt.
    var amountChoices: [Double] = []
    var merchant: ParsedField<String?>
    var items: [ItemDraft]
    var account: ParsedField<Account?>
    var category: ParsedField<Category?>
    /// The categories it could be, likeliest first, when the words point to more than one.
    var categoryChoices: [Category] = []
    var date: ParsedField<Date>
    /// Who or what it was for: "For Sunitha".
    var note: String? = nil
    /// True when the parser could not tell one bill from several expenses.
    var groupingUnsure = false
    /// The figures the amount was added up from.
    var addends: [Double] = []

    /// Units that describe a purchase instead of counting what was bought ("recharge 799 for 84 days").
    static let measures: Set<String> = ["day", "week", "month", "year", "night", "hour", "minute", "person", "people", "guest",
                                        "km", "gb", "mb", "watt", "inch", "sqft", "way", "percent"]
}

struct ParsedEntry {
    enum Intent: String { case expense, lending, moneyIn, transfer, nothing }
    enum Disposition { case save, review([String]), reject(String) }

    var intent: Intent
    /// Filled whenever a figure was said, also for lending or money in, so there is always a card to show.
    var drafts: [EntryDraft]
    /// The other whole reading, when two figures may be one thing or two: "Both, as two expenses" is one tap.
    var alternative: [EntryDraft] = []
    /// Doubt about the entry as a whole: "Looks like lending. Log it as an expense?"
    var note: String? = nil

    /// What a surface that saves without a card (Siri, Watch, notification reply) may do.
    /// A missing category, or an account nobody mentioned, never blocks. An account that was
    /// mentioned but not recognised does: saving the default would contradict the person.
    var disposition: Disposition {
        guard !drafts.isEmpty else { return .reject(note ?? "I didn't hear an amount.") }
        var reasons = [note].compactMap { $0 }
        for d in drafts {
            if d.amount.confidence < .high { reasons.append(d.amount.question?.text ?? "Check the amount") }
            if d.date.confidence < .high { reasons.append(d.date.question?.text ?? "Check the date") }
            if let q = d.account.question { reasons.append(q.text) }
            if d.groupingUnsure { reasons.append("One bill or separate expenses?") }
        }
        if reasons.isEmpty, intent != .expense { reasons.append("Is this an expense?") }
        return reasons.isEmpty ? .save : .review(reasons)
    }
}

/// Words that decide whether an entry is spending at all, and whether all of a figure was spent. Data, like `ParserLexicon`.
struct IntentWords: Codable {
    var lending: Set<String> = ["lent", "loaned", "lend", "borrowed", "udhaar", "udhar", "owes", "owe", "returned"]
    var lendingPhrases = ["loan of", "loan to", "paid me", "me back", "paid back", "gave back", "returned me"]
    var received: Set<String> = ["received", "refund", "refunded", "credited", "reimbursed", "sold", "selling", "won", "interest"]
    var receivedPhrases = ["gave me", "sent me", "got salary"]
    var moved: Set<String> = ["withdrew", "withdraw", "withdrawal", "withdrawn"]
    /// Money moved only when two accounts are named.
    var movedBetween: Set<String> = ["transferred", "transfer", "moved", "added", "loaded"]
    /// Where a person's own money goes: "transfer 5000 to savings", "added 500 to wallet".
    var ownPots: Set<String> = ["savings", "wallet", "fd", "rd", "deposit"]
    var notYetPhrases = ["need to pay", "have to pay", "remind me", "will pay", "should pay", "to be paid", "due on", "is due"]
    var statusPhrases = ["balance is", "balance of", "available balance", "my balance", "limit is"]
    /// What people say when they did spend.
    var spent: Set<String> = ["spent", "paid", "bought", "purchased", "ordered", "ate", "had", "drank", "gave", "sent", "took", "filled", "donated", "booked",
                              "repaired", "serviced", "watched", "picked", "washed", "stitched", "printed", "renewed", "recharged", "subscribed", "tipped",
                              "refilled", "hired", "rented", "shopped", "topped", "used", "kharch", "kharcha", "diya", "diye", "kiya", "kharida", "liya"]
    /// Money that comes in, unless a payee or a spend verb says otherwise ("maid salary 3500").
    var income: Set<String> = ["salary", "income", "bonus", "dividend", "profit", "prize", "lottery", "pension", "stipend", "cashback"]
    /// Frames for plans, states and questions, and past verbs that do not end in -ed.
    var notSpending: Set<String> = ["meeting", "remind", "reminder", "appointment", "how", "what", "when", "why", "will", "want", "need", "should", "might", "going", "planning",
                                    "is", "are", "wants", "wanted", "quote", "quoted", "price", "score", "call", "alarm", "balance", "limit", "budget", "target", "goal", "made", "lost", "found", "kept", "met"]

    var includes: Set<String> = ["including", "includes", "include", "included", "incl", "inclusive"]
    var portions: Set<String> = ["half", "share", "portion"]
    /// "size 32", "screen 3": the figure names the thing.
    var attributes: Set<String> = ["size", "screen", "route", "gate", "seat", "platform", "class", "model", "version", "shade", "plot", "phase", "block", "sector", "channel", "part", "volume", "season"]
    /// Nouns that complete the one before them: "bus 218 ticket 40", "dolo 650 strip 32".
    var completing: Set<String> = ["ticket", "tickets", "pass", "fare", "strip", "cover", "case", "charger", "guard", "pack", "key", "spare", "battery", "tablet", "tablets", "capsules"]
    var payees: Set<String> = ["plumber", "electrician", "maid", "driver", "cook", "watchman", "carpenter", "mechanic", "milkman", "gardener", "cleaner", "painter", "tailor"]

    static let standard = IntentWords()
}
