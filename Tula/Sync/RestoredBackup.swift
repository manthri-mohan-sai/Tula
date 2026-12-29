//
//  RestoredBackup.swift
//  Tula
//
//  What a restored backup says about its age, so joining sync afterwards can
//  tell which copy of a record is newer. Same rules as Android's
//  `RestoredCopy` in SyncEngine.kt; change both together.
//

import Foundation

nonisolated struct RestoredBackup: Codable, Equatable, Sendable {
    /// When the backup was made.
    var date: Date
    /// Records the backup held that sync hadn't sent yet: lowercase id → when
    /// each was edited (epoch ms). Empty for backups from older versions.
    var editTimes: [String: Int64] = [:]

    /// Whether this phone's copy stays when sync has the same record.
    ///
    /// - Parameters:
    ///   - editedSince: when it was edited or deleted here after the restore.
    ///   - createdAt: when this phone's copy was created; nil once deleted.
    func keepsLocal(id: String, editedSince: Int64?, createdAt: Date?, remoteModifiedAt: Int64, remoteDeleted: Bool) -> Bool {
        // Deleted elsewhere stays deleted: an older backup mustn't bring it back.
        if remoteDeleted { return false }
        // Made here since the backup under an id another phone also made: a
        // recurring occurrence both generated. The other phone's may hold edits.
        if let createdAt, createdAt > date { return false }
        guard let edited = [editTimes[id], editedSince].compactMap({ $0 }).max() else { return false }
        return edited > remoteModifiedAt
    }
}
