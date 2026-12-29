//
//  SyncMergePlanner.swift
//  Tula
//
//  How this phone's own data folds into an account another device already
//  syncs. Records match by what they mean rather than by id: two phones that
//  never synced give the same account or the same coffee different ids.
//  Parents run first, so a child's references already point at synced ids
//  when it is compared. Each synced record pairs with at most one local
//  record. Same logic as Android's MergePlanner.kt; change both together.
//

import Foundation

nonisolated struct SyncMergeRecord: @unchecked Sendable {
    let type: String
    let id: String
    let json: [String: Any]
}

nonisolated struct SyncMergePlan: @unchecked Sendable {
    struct Duplicate: Equatable, Sendable {
        let type: String
        let localID: String
        let remoteID: String
    }
    /// Local records that are the same thing as a synced one: the local copy goes.
    var duplicates: [Duplicate] = []
    /// Local records that stay but pointed at a duplicate; references now name the synced record.
    var rewrites: [SyncMergeRecord] = []
    /// Synced records that gained something only this phone had (debt entries, line items).
    var enriched: [SyncMergeRecord] = []
}

nonisolated struct SyncMergeSummary: Equatable, Sendable {
    let matched: Int
    let uploaded: Int
    let downloaded: Int
    /// Synced expenses this phone had no copy of.
    var newExpenses = 0
}

nonisolated enum SyncMergePlanner {
    /// Parents before children. Synced records are applied in this order too.
    static let order = ["account", "category", "recurringRule", "merchantRule", "itemRule", "supplier", "budget",
                        "expense", "transfer", "balanceAdjustment", "debt", "renewal"]
    /// Things that can honestly happen twice, unlike a category's name.
    private static let events: Set<String> = ["expense", "transfer", "balanceAdjustment"]
    private static let refs = ["categoryID", "accountID", "fromAccountID", "toAccountID", "recurringRuleID"]
    private static let namedTypes: Set<String> = ["account", "category", "merchantRule", "recurringRule", "debt", "supplier", "renewal"]

    static func plan(local: [SyncMergeRecord], remote: [SyncMergeRecord], calendar: Calendar = .current) -> SyncMergePlan {
        var idMap: [String: String] = [:]
        var plan = SyncMergePlan()
        let localByType = Dictionary(grouping: local, by: \.type)
        let remoteByType = Dictionary(grouping: remote, by: \.type)

        for type in order {
            let remotes = (remoteByType[type] ?? []).sorted { $0.id.lowercased() < $1.id.lowercased() }
            let remoteIDs = Set(remotes.map { $0.id.lowercased() })
            // A spend both phones already have under one id is paired: matching it again would fold a second,
            // identical coffee into the first.
            let paired = events.contains(type) ? Set((localByType[type] ?? []).map { $0.id.lowercased() }) : []
            var pool: [String: [SyncMergeRecord]] = [:]
            for r in remotes where !paired.contains(r.id.lowercased()) {
                if let k = key(type, r.json, calendar) { pool[k, default: []].append(r) }
            }
            for l in (localByType[type] ?? []).sorted(by: { $0.id.lowercased() < $1.id.lowercased() }) {
                let (moved, changed) = remap(l.json, idMap)
                var match: SyncMergeRecord?
                if !remoteIDs.contains(l.id.lowercased()), let k = key(type, moved, calendar), var bucket = pool[k], !bucket.isEmpty {
                    match = bucket.removeFirst()
                    pool[k] = bucket
                }
                guard let match else {
                    if changed { plan.rewrites.append(SyncMergeRecord(type: type, id: l.id, json: moved)) }
                    continue
                }
                let remoteID = match.id.lowercased()
                idMap[l.id.lowercased()] = remoteID
                plan.duplicates.append(.init(type: type, localID: l.id.lowercased(), remoteID: remoteID))
                if let more = enrich(type, local: moved, remote: match.json, calendar) {
                    plan.enriched.append(SyncMergeRecord(type: type, id: match.id, json: more))
                }
            }
        }
        return plan
    }

    /// What makes two records the same thing; nil when there's nothing to match on.
    static func key(_ type: String, _ o: [String: Any], _ calendar: Calendar) -> String? {
        let parts: [String]
        switch type {
        case "account": parts = [norm(o["name"]), o["kind"] as? String ?? "bank", o["last4Digits"] as? String ?? ""]
        case "category": parts = [norm(o["name"])]
        case "merchantRule": parts = [norm(o["pattern"])]
        case "itemRule": parts = [norm(o["pattern"])]
        case "supplier": parts = [norm(o["name"]), norm(o["item"])]
        case "renewal": parts = [(o["kind"] as? String) ?? "insurance", norm(o["title"]), norm(o["provider"])]
        case "budget": parts = [id(o["categoryID"]), o["periodRaw"] as? String ?? "monthly", String((o["isVault"] as? Bool) ?? false)]
        case "recurringRule": parts = [norm(o["name"]), o["kind"] as? String ?? "", money(o["amount"]), o["frequency"] as? String ?? ""]
        // A blank merchant falls back to the note so two different unnamed spends don't look alike.
        case "expense": parts = [day(o["date"], calendar), money(o["amount"]), norm(o["merchant"] ?? o["note"]), id(o["accountID"])]
        case "transfer": parts = [day(o["date"], calendar), money(o["amount"]), id(o["fromAccountID"]), id(o["toAccountID"])]
        case "balanceAdjustment": parts = [id(o["accountID"]), day(o["date"], calendar), money(o["delta"])]
        case "debt": parts = [norm(o["person"]), o["direction"] as? String ?? ""]
        default: return nil
        }
        if namedTypes.contains(type), parts[0].isEmpty { return nil }
        return parts.joined(separator: "|")
    }

    private static func remap(_ o: [String: Any], _ idMap: [String: String]) -> ([String: Any], Bool) {
        guard !idMap.isEmpty else { return (o, false) }
        var out = o
        var changed = false
        for ref in refs {
            if let value = o[ref] as? String, let target = idMap[value.lowercased()] {
                out[ref] = target
                changed = true
            }
        }
        if let entries = o["entries"] as? [[String: Any]] {
            var moved: [[String: Any]] = []
            for e in entries {
                let (m, c) = remap(e, idMap)
                moved.append(m)
                changed = changed || c
            }
            out["entries"] = moved
        }
        return (out, changed)
    }

    private static func enrich(_ type: String, local: [String: Any], remote: [String: Any], _ calendar: Calendar) -> [String: Any]? {
        switch type {
        case "debt":
            let theirs = remote["entries"] as? [[String: Any]] ?? []
            var seen = Set(theirs.map { entryKey($0, calendar) })
            let ids = Set(theirs.compactMap { ($0["id"] as? String)?.lowercased() })
            let added = (local["entries"] as? [[String: Any]] ?? []).filter { e in
                guard !ids.contains((e["id"] as? String)?.lowercased() ?? "") else { return false }
                return seen.insert(entryKey(e, calendar)).inserted
            }
            guard !added.isEmpty else { return nil }
            var out = remote
            out["entries"] = theirs + added
            return out
        case "expense":
            let theirs = remote["lineItems"] as? [Any] ?? []
            let mine = local["lineItems"] as? [Any] ?? []
            guard theirs.isEmpty, !mine.isEmpty else { return nil }
            var out = remote
            out["lineItems"] = mine
            return out
        default:
            return nil
        }
    }

    private static func entryKey(_ e: [String: Any], _ calendar: Calendar) -> String {
        [day(e["date"], calendar), money(e["amount"]), e["kind"] as? String ?? ""].joined(separator: "|")
    }

    private static func id(_ v: Any?) -> String { (v as? String)?.lowercased() ?? "" }

    private static func norm(_ v: Any?) -> String {
        ((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func money(_ v: Any?) -> String {
        guard let n = (v as? NSNumber)?.doubleValue else { return "" }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), n)
    }

    nonisolated(unsafe) private static let isoPlain = ISO8601DateFormatter()
    nonisolated(unsafe) private static let isoFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func day(_ v: Any?, _ calendar: Calendar) -> String {
        guard let s = v as? String, let date = isoPlain.date(from: s) ?? isoFraction.date(from: s) else { return "" }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
