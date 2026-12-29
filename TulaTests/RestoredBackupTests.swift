import Foundation
import Testing
@testable import Tula

/// Joining sync on top of a restored backup: which copy of a shared record stays.
@Suite("Restore, then sync")
struct RestoredBackupTests {
    private let backupDate = Date(timeIntervalSince1970: 1_000)

    private func keeps(_ backup: RestoredBackup, editedSince: Int64? = nil, createdAt: Date? = Date(timeIntervalSince1970: 500),
                       remote: Int64, remoteDeleted: Bool = false) -> Bool {
        backup.keepsLocal(id: "e1", editedSince: editedSince, createdAt: createdAt, remoteModifiedAt: remote, remoteDeleted: remoteDeleted)
    }

    @Test("sync's copy wins when the backup had nothing unsent, however new the backup is")
    func syncedCopyWins() {
        #expect(!keeps(RestoredBackup(date: backupDate), remote: 1))
    }

    @Test("an edit that never reached sync stays if it's newer")
    func unsentEdit() {
        let backup = RestoredBackup(date: backupDate, editTimes: ["e1": 900_000])
        #expect(keeps(backup, remote: 800_000))
        #expect(!keeps(backup, remote: 950_000))
        #expect(!keeps(backup, remote: 900_000))
    }

    @Test("an edit or delete made on Home while sync catches up stays")
    func editedSinceRestore() {
        let backup = RestoredBackup(date: backupDate)
        #expect(keeps(backup, editedSince: 2_000_000, remote: 800_000))
        #expect(keeps(backup, editedSince: 2_000_000, createdAt: nil, remote: 800_000))
    }

    @Test("deleted on another phone stays deleted")
    func remoteDelete() {
        let backup = RestoredBackup(date: backupDate, editTimes: ["e1": 900_000])
        #expect(!keeps(backup, editedSince: 2_000_000, remote: 800_000, remoteDeleted: true))
    }

    @Test("a recurring occurrence generated here again gives way to the synced one")
    func generatedAgain() {
        #expect(!keeps(RestoredBackup(date: backupDate), editedSince: 2_000_000,
                       createdAt: Date(timeIntervalSince1970: 2_000), remote: 800_000))
    }

    @Test("a spend both phones have doesn't swallow a second, identical one")
    func identicalSpends() {
        func coffee(_ id: String) -> SyncMergeRecord {
            SyncMergeRecord(type: "expense", id: id, json: [
                "id": id, "amount": 120.0, "date": "2026-12-05T04:00:00Z", "merchant": "Blue Tokai",
            ])
        }
        #expect(SyncMergePlanner.plan(local: [coffee("both"), coffee("another")], remote: [coffee("both")]).duplicates.isEmpty)
        #expect(SyncMergePlanner.plan(local: [coffee("mine")], remote: [coffee("theirs")]).duplicates.count == 1)
    }
}
