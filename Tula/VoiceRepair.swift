import Foundation

/// A word the person already told Tula it mishears, fixed again without asking. Only their own fixes, never a stored
/// guess, and `ExpenseInterpreter.repaired` still refuses anything that would change the money.
@MainActor
enum VoiceRepair {
    struct Fix {
        let text: String
        let reading: ExpenseReading
    }

    static func remembered(for reading: ExpenseReading, heard: String, interpreter: ExpenseInterpreter,
                           memory: EntryRepairMemory = EntryRepairMemory()) -> Fix? {
        // Undone once means it was heard right.
        guard interpreter.unknownItems(in: reading).contains(where: { !memory.isFine($0) }),
              let text = memory.fix(heard), let better = interpreter.repaired(text, for: heard, reading) else { return nil }
        return Fix(text: text, reading: better)
    }
}
