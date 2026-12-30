import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Sync: AI answers rank below edits")
struct SyncRankTests {
    @Test("an AI answer is newer than what it answered, and older than any edit made since")
    func rank() {
        var ledger = SyncLedger()
        ledger.touch(id: "a", type: "expense", at: 1_000, deleted: false)
        ledger.touchByAI(id: "a", type: "expense", at: 9_000)
        #expect(ledger.entries["a"]?.modifiedAt == 1_001)
        ledger.touch(id: "a", type: "expense", at: 5_000, deleted: false)
        #expect(ledger.entries["a"]?.modifiedAt == 5_000)
    }

    @Test("an expense sync hasn't seen yet still counts as changed")
    func unseen() {
        var ledger = SyncLedger()
        ledger.touchByAI(id: "a", type: "expense", at: 9_000)
        #expect(ledger.pending.count == 1)
    }
}
