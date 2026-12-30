import Foundation

/// Second opinion on a spoken entry whose item makes no sense: a fix saved on this phone first, then AI on Plus and Pro.
/// AI returns a sentence, never values. The same parser reads it, and `ExpenseInterpreter.repaired` has the last word.
@MainActor
enum VoiceRepair {
    enum Outcome {
        /// Nothing looked misheard, or there was nobody to ask.
        case notNeeded
        /// Asked, and what was heard stands.
        case unchanged
        case fixed(Fix)
        /// No answer in time.
        case unanswered
    }

    struct Fix {
        let text: String
        let reading: ExpenseReading
        let byAI: Bool
    }

    /// The voice card's own animation covers about half of this.
    nonisolated private static let patience: Duration = .seconds(2)

    static func check(_ reading: ExpenseReading, heard: String, alternatives: [String],
                      interpreter: ExpenseInterpreter, memory: EntryRepairMemory = EntryRepairMemory()) async -> Outcome {
        let odd = interpreter.unknownItems(in: reading).filter { !memory.isFine($0) }
        guard !odd.isEmpty, heard.count <= ExpenseInterpreter.longestRepair else { return .notNeeded }

        if let text = memory.fix(heard), let better = interpreter.repaired(text, for: heard, reading) {
            return .fixed(Fix(text: text, reading: better, byAI: false))
        }

        let others = Array(alternatives.filter { !$0.isEmpty && $0 != heard && $0.count <= ExpenseInterpreter.longestRepair }.prefix(3))
        guard SmartExpenseParser.canRepairVoice(([heard] + others).joined(separator: " ")) else { return .notNeeded }
        let accounts = interpreter.accounts.filter { !$0.isArchived }
            .map { AccountEntry(name: $0.name, kind: $0.kind.displayName, last4Digits: nil) }

        let answer = await withTaskGroup(of: String?.self) { group in
            group.addTask { await SmartExpenseParser.repairVoice(heard, alternatives: others, accounts: accounts) }
            group.addTask { try? await Task.sleep(for: patience); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let answer else { return .unanswered }
        if let better = interpreter.repaired(answer, for: heard, reading) {
            return .fixed(Fix(text: answer.trimmingCharacters(in: .whitespacesAndNewlines), reading: better, byAI: true))
        }
        // "Xerox" is a real thing to pay for: asked once is enough.
        if EntryRepairMemory.words(answer) == EntryRepairMemory.words(heard) { memory.markFine(odd) }
        return .unchanged
    }
}
