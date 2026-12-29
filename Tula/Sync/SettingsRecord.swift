//
//  SettingsRecord.swift
//  Tula
//
//  The settings that describe your money, not this phone, as one synced
//  record: currency, receipt auto-delete, no-spend days, catch-up, budget
//  warning level, private items in reports, Tula AI on/off, the daily summary,
//  theme, hide numbers and shake to hide. It travels only inside encrypted
//  sync. Each field carries its own change time and the newest change wins per
//  field, so a change on one phone never undoes a different change on another.
//  Fields this version doesn't know are kept and sent on. Same record on
//  Android (SettingsRecord.kt); "settings" in DATA_MODEL.md.
//
//  Never synced: app lock, PIN, auto-lock, Face ID, launch animation, the daily
//  reminder, notification detail, receipt photo sync, last used account,
//  onboarding and dismissed cards. They belong to the phone.
//

import Foundation

/// A JSON value, so fields of any shape travel and unknown ones are kept as they arrived.
nonisolated enum SyncedJSON: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SyncedJSON])
    case object([String: SyncedJSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([SyncedJSON].self) { self = .array(a) }
        else { self = .object(try c.decode([String: SyncedJSON].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            // Whole numbers as integers, as Android writes them.
            if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    /// The same text on every phone for the same value; breaks exact ties.
    var canonical: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

/// One field: its value and when it was last chosen (epoch ms). 0 means a default nobody chose.
nonisolated struct SyncedSettingField: Codable, Equatable, Sendable {
    var value: SyncedJSON
    var updatedAt: Int64
}

/// One no-spend day's state: marked, or unmarked (kept so the unmark reaches other phones), and when.
nonisolated struct DayMark: Equatable, Sendable {
    var marked: Bool
    var updatedAt: Int64
}

/// No-spend days travel per date, not as one set, so days marked on two phones are both kept and an
/// unmark sticks. Pure, and the same as Android's `DayMarks`.
nonisolated enum DayMarks {
    /// `{"yyyy-MM-dd": {"marked": Bool, "updatedAt": ms}}`.
    static let fieldKey = "noSpendDayMarks"
    /// The whole set as one array, written by the first version of settings sync. Read, never written.
    static let legacyKey = "noSpendDays"

    static func decode(_ value: SyncedJSON?) -> [String: DayMark] {
        guard case .object(let days)? = value else { return [:] }
        var out: [String: DayMark] = [:]
        for (day, entry) in days {
            guard isDay(day), case .object(let o) = entry,
                  case .bool(let marked)? = o["marked"], case .number(let at)? = o["updatedAt"], at > 0 else { continue }
            out[day] = DayMark(marked: marked, updatedAt: Int64(at))
        }
        return out
    }

    static func encode(_ marks: [String: DayMark]) -> SyncedJSON {
        .object(marks.mapValues { SyncedJSON.object(["marked": .bool($0.marked), "updatedAt": .number(Double($0.updatedAt))]) })
    }

    /// The marks as one field; its time is the newest day's, so a change on any day reads as a change.
    static func field(_ marks: [String: DayMark]) -> SyncedSettingField? {
        guard let newest = marks.values.map(\.updatedAt).max() else { return nil }
        return SyncedSettingField(value: encode(marks), updatedAt: newest)
    }

    /// Newest wins per day. On an exact tie the mark is kept, the same choice on every phone.
    static func merge(_ a: [String: DayMark], _ b: [String: DayMark]) -> [String: DayMark] {
        a.merging(b) { x, y in
            if x.updatedAt != y.updatedAt { return x.updatedAt > y.updatedAt ? x : y }
            return x.marked ? x : y
        }
    }

    /// An old copy's whole set: each listed day marked, at the set's time.
    static func fromLegacy(_ field: SyncedSettingField) -> [String: DayMark] {
        guard case .array(let items) = field.value else { return [:] }
        var out: [String: DayMark] = [:]
        for case .string(let day) in items where isDay(day) { out[day] = DayMark(marked: true, updatedAt: field.updatedAt) }
        return out
    }

    /// Marks and unmarks for the days that changed between two local sets.
    static func changes(from old: Set<String>, to new: Set<String>, at: Int64, keepingFrom cutoff: String) -> [String: DayMark] {
        var out: [String: DayMark] = [:]
        for day in new.subtracting(old) { out[day] = DayMark(marked: true, updatedAt: at) }
        // A day dropped for age isn't an unmark.
        for day in old.subtracting(new) where day >= cutoff { out[day] = DayMark(marked: false, updatedAt: at) }
        return out
    }

    /// Drops days before `cutoff` (`yyyy-MM-dd`; keys sort by date).
    static func pruned(_ marks: [String: DayMark], keepingFrom cutoff: String) -> [String: DayMark] {
        marks.filter { $0.key >= cutoff }
    }

    static func markedDays(_ marks: [String: DayMark]) -> Set<String> {
        Set(marks.filter(\.value.marked).keys)
    }

    private static func isDay(_ key: String) -> Bool {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        return key.count == 10 && parts.count == 3 && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }
}

/// The per-field merge, kept pure so both apps can be checked against the same cases (SettingsMergeTests).
nonisolated enum SettingsMerge {
    /// Set before settings synced: older than any real change, and loses a tie to a value already synced.
    static let legacy: Int64 = 1

    struct Result: Equatable {
        /// What both phones should end up with.
        var merged: [String: SyncedSettingField]
        /// Fields whose remote value replaces the one here.
        var taken: Set<String>
        /// Something here is newer than, or missing from, the remote copy: send it back.
        var sendBack: Bool
    }

    static func merge(local: [String: SyncedSettingField], remote: [String: SyncedSettingField]) -> Result {
        let mine = foldingLegacyDays(local.filter { $0.value.updatedAt > 0 })
        let theirs = foldingLegacyDays(remote.filter { $0.value.updatedAt > 0 })
        var merged: [String: SyncedSettingField] = [:]
        var taken = Set<String>()
        var sendBack = false
        for key in Set(mine.keys).union(theirs.keys) {
            if key == DayMarks.fieldKey, let l = mine[key], let r = theirs[key] {
                let lm = DayMarks.decode(l.value), rm = DayMarks.decode(r.value)
                let m = DayMarks.merge(lm, rm)
                merged[key] = DayMarks.field(m)
                if m != lm { taken.insert(key) }
                if m != rm { sendBack = true }
                continue
            }
            switch (mine[key], theirs[key]) {
            case let (l?, r?):
                if localWins(l, r) {
                    merged[key] = l
                    if l != r { sendBack = true }
                } else {
                    merged[key] = r
                    if l.value != r.value { taken.insert(key) }
                }
            case let (l?, nil):
                merged[key] = l
                sendBack = true
            case let (nil, r?):
                merged[key] = r
                taken.insert(key)
            case (nil, nil):
                break
            }
        }
        return Result(merged: merged, taken: taken, sendBack: sendBack)
    }

    /// An old copy's whole no-spend set becomes per-day marks at its time, and the old field is dropped,
    /// so the merged copy carries only the new form.
    private static func foldingLegacyDays(_ fields: [String: SyncedSettingField]) -> [String: SyncedSettingField] {
        var out = fields
        guard let legacy = out.removeValue(forKey: DayMarks.legacyKey) else { return out }
        let marks = DayMarks.merge(DayMarks.decode(out[DayMarks.fieldKey]?.value), DayMarks.fromLegacy(legacy))
        out[DayMarks.fieldKey] = DayMarks.field(marks)
        return out
    }

    /// Newest wins. On an exact tie: a value set before sync yields to the synced one,
    /// otherwise the same rule on every phone picks the same value.
    private static func localWins(_ l: SyncedSettingField, _ r: SyncedSettingField) -> Bool {
        if l.updatedAt != r.updatedAt { return l.updatedAt > r.updatedAt }
        if l.value == r.value { return true }
        if l.updatedAt == legacy { return false }
        return l.value.canonical > r.value.canonical
    }
}

@MainActor
enum SettingsRecord {
    static let type = "settings"
    static let id = StableID.make("tula.settings").uuidString.lowercased()
    private static let metaKey = "settingsSync.meta"

    private struct Payload: Codable {
        var id: String?
        var fields: [String: SyncedSettingField]
    }

    /// When each field here was last chosen, and fields from a newer app kept to send on.
    private struct Meta: Codable {
        var times: [String: Int64] = [:]
        var extras: [String: SyncedSettingField] = [:]
        /// Per-day no-spend state, unmarks included. Nil until first needed: then seeded from the days here.
        var dayMarks: [String: DayMarkEntry]?
    }

    private struct DayMarkEntry: Codable {
        var marked: Bool
        var updatedAt: Int64
    }

    /// One synced setting and where this phone keeps it.
    private struct Spec {
        let key: String
        let read: () -> SyncedJSON
        /// Chosen at some point, even before settings synced.
        let isSet: () -> Bool
        let write: (SyncedJSON) -> Void
    }

    // MARK: Fields

    private static var standard: UserDefaults { .standard }
    private static var group: UserDefaults { PrivacySettings.defaults }

    private static let specs: [Spec] = [
        Spec(key: "currency",
             read: { .string(standard.string(forKey: "primaryCurrencyCode") ?? "INR") },
             isSet: { standard.object(forKey: "primaryCurrencyCode") != nil },
             write: { if case .string(let code) = $0, code.count == 3 { standard.set(code.uppercased(), forKey: "primaryCurrencyCode") } }),
        Spec(key: "receiptAutoDeleteDays",
             read: { .number(Double(standard.integer(forKey: "receiptAutoDeleteDays"))) },
             isSet: { standard.object(forKey: "receiptAutoDeleteDays") != nil },
             write: { if let days = int($0), days >= 0 { standard.set(days, forKey: "receiptAutoDeleteDays") } }),
        Spec(key: "catchUpHorizon",
             read: {
                 let at = standard.double(forKey: "catchUpHorizon")
                 return at > 0 ? .string(DayKey.string(from: Date(timeIntervalSince1970: at))) : .null
             },
             isSet: { standard.double(forKey: "catchUpHorizon") > 0 },
             write: { value in
                 if case .string(let key) = value, let day = DayKey.date(from: key) {
                     standard.set(day.timeIntervalSince1970, forKey: "catchUpHorizon")
                 } else if value == .null {
                     standard.removeObject(forKey: "catchUpHorizon")
                 }
             }),
        Spec(key: "budgetAttention",
             read: { .number(BudgetAttention.threshold) },
             isSet: { standard.object(forKey: BudgetAttention.key) != nil },
             write: { if case .number(let n) = $0 { standard.set(min(max(n, 0.5), 0.99), forKey: BudgetAttention.key) } }),
        Spec(key: "reportIncludesPrivate",
             read: { .bool(PrivacySettings.reportIncludesPrivate) },
             isSet: { group.object(forKey: PrivacySettings.Keys.reportIncludesPrivate) != nil },
             write: {
                 guard case .bool(let on) = $0 else { return }
                 PrivacySettings.reportIncludesPrivate = on
                 MonthlyReportCenter.shared.privacySettingsChanged()
             }),
        Spec(key: "smartParsing",
             read: { .bool(standard.object(forKey: "smartParsingEnabled") as? Bool ?? true) },
             isSet: { standard.object(forKey: "smartParsingEnabled") != nil },
             write: { if case .bool(let on) = $0 { standard.set(on, forKey: "smartParsingEnabled") } }),
        Spec(key: "summaryEnabled",
             read: { .bool(standard.bool(forKey: "summaryEnabled")) },
             isSet: { standard.object(forKey: "summaryEnabled") != nil },
             write: { if case .bool(let on) = $0 { standard.set(on, forKey: "summaryEnabled") } }),
        Spec(key: "summaryTime",
             read: {
                 let hour = standard.object(forKey: "summaryHour") as? Int ?? 21
                 let minute = standard.object(forKey: "summaryMinute") as? Int ?? 0
                 return .string(String(format: "%02d:%02d", hour, minute))
             },
             isSet: { standard.object(forKey: "summaryHour") != nil || standard.object(forKey: "summaryMinute") != nil },
             write: { value in
                 guard case .string(let text) = value else { return }
                 let parts = text.split(separator: ":").compactMap { Int($0) }
                 guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return }
                 standard.set(parts[0], forKey: "summaryHour")
                 standard.set(parts[1], forKey: "summaryMinute")
             }),
        Spec(key: "theme",
             read: { .string(TulaTheme.current.id) },
             isSet: { standard.object(forKey: TulaTheme.themeKey) != nil },
             write: { value in
                 if case .string(let id) = value, let preset = TulaTheme.presets.first(where: { $0.id == id }) { TulaTheme.select(preset) }
             }),
        Spec(key: "hideNumbers",
             read: { .bool(PrivacyDisplay.shared.hideNumbers) },
             isSet: { PrivacyDisplay.defaults.object(forKey: PrivacyDisplay.hideNumbersKey) != nil },
             write: { if case .bool(let on) = $0 { PrivacyDisplay.shared.hideNumbers = on } }),
        Spec(key: "aiReader",
             read: { .string(AIReaderSettings.storedReader.rawValue) },
             isSet: { group.object(forKey: AIReaderSettings.readerKey) != nil },
             write: { if case .string(let raw) = $0, let reader = AIReader(rawValue: raw) { AIReaderSettings.reader = reader } }),
        Spec(key: "aiBackup",
             read: { .bool(AIReaderSettings.backup) },
             isSet: { group.object(forKey: AIReaderSettings.backupKey) != nil },
             write: { if case .bool(let on) = $0 { AIReaderSettings.backup = on } }),
        Spec(key: "shakeToHide",
             read: { .bool(PrivacySettings.shakeToHide) },
             isSet: { group.object(forKey: PrivacySettings.Keys.shakeToHide) != nil },
             write: { if case .bool(let on) = $0 { PrivacySettings.shakeToHide = on } }),
    ]

    private static func int(_ value: SyncedJSON) -> Int? {
        if case .number(let n) = value, n.rounded() == n { return Int(n) }
        return nil
    }

    // MARK: Local state

    private static func loadMeta() -> Meta {
        standard.data(forKey: metaKey).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) } ?? Meta()
    }

    private static func saveMeta(_ meta: Meta) {
        standard.set(try? JSONEncoder().encode(meta), forKey: metaKey)
    }

    /// Every field this phone would send, with when it was chosen. Defaults nobody chose are left out.
    static func localFields() -> [String: SyncedSettingField] {
        let meta = loadMeta()
        var out = meta.extras
        for spec in specs {
            let at = meta.times[spec.key] ?? (spec.isSet() ? SettingsMerge.legacy : 0)
            guard at > 0 else { continue }
            out[spec.key] = SyncedSettingField(value: spec.read(), updatedAt: at)
        }
        out[DayMarks.fieldKey] = DayMarks.field(DayMarks.pruned(dayMarks(meta), keepingFrom: dayCutoff()))
        return out
    }

    // MARK: No-spend days

    private static let noSpendKey = "noSpendDaysRaw"

    private static func localNoSpendDays() -> Set<String> {
        NoSpendDayStore(raw: standard.string(forKey: noSpendKey) ?? "").keys
    }

    /// The oldest day kept, the same window the no-spend store keeps.
    private static func dayCutoff(now: Date = .now) -> String {
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -NoSpendDayStore.retentionDays, to: cal.startOfDay(for: now)) ?? now
        return DayKey.string(from: start, calendar: cal)
    }

    /// The stored marks, or the days here marked as set before sync when there are none yet.
    private static func dayMarks(_ meta: Meta) -> [String: DayMark] {
        if let stored = meta.dayMarks { return stored.mapValues { DayMark(marked: $0.marked, updatedAt: $0.updatedAt) } }
        return Dictionary(uniqueKeysWithValues: localNoSpendDays().map { ($0, DayMark(marked: true, updatedAt: SettingsMerge.legacy)) })
    }

    private static func store(_ marks: [String: DayMark], in meta: inout Meta) {
        meta.dayMarks = DayMarks.pruned(marks, keepingFrom: dayCutoff()).mapValues { DayMarkEntry(marked: $0.marked, updatedAt: $0.updatedAt) }
    }

    /// The newest field change here; nil when there's nothing to send.
    static var changedAt: Int64? { localFields().values.map(\.updatedAt).max() }

    // MARK: Watching for changes

    private static var snapshot: [String: SyncedJSON] = [:]
    private static var applying = false
    private static var observer: NSObjectProtocol?
    /// A check is already queued; a burst of writes is looked at once.
    private static var checkQueued = false

    private static func current() -> [String: SyncedJSON] {
        var values = Dictionary(uniqueKeysWithValues: specs.map { ($0.key, $0.read()) })
        values[DayMarks.fieldKey] = .array(localNoSpendDays().sorted().map(SyncedJSON.string))
        return values
    }

    private static func days(_ value: SyncedJSON?) -> Set<String> {
        guard case .array(let items)? = value else { return [] }
        return Set(items.compactMap { if case .string(let day) = $0 { return day } else { return nil } })
    }

    /// Stamps a field the moment it changes here, whichever screen changed it, so the
    /// many places that write these settings don't each need to know about sync.
    static func startObserving() {
        guard observer == nil else { return }
        snapshot = current()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { _ in
            Task { @MainActor in
                guard !checkQueued else { return }
                checkQueued = true
                Task { @MainActor in noteChanges() }
            }
        }
    }

    private static func noteChanges() {
        checkQueued = false
        guard !applying else { return }
        let now = current()
        let previous = snapshot
        let changed = now.filter { previous[$0.key] != $0.value }.map(\.key)
        snapshot = now
        guard !changed.isEmpty else { return }
        var meta = loadMeta()
        let at = Int64(Date().timeIntervalSince1970 * 1000)
        for key in changed where key != DayMarks.fieldKey { meta.times[key] = at }
        if changed.contains(DayMarks.fieldKey) {
            let old = days(previous[DayMarks.fieldKey]), new = days(now[DayMarks.fieldKey])
            // Seeded from the days before this change, so they keep their before-sync time.
            if meta.dayMarks == nil { store(Dictionary(uniqueKeysWithValues: old.map { ($0, DayMark(marked: true, updatedAt: SettingsMerge.legacy)) }), in: &meta) }
            let changes = DayMarks.changes(from: old, to: new, at: at, keepingFrom: dayCutoff())
            store(dayMarks(meta).merging(changes) { $1 }, in: &meta)
        }
        saveMeta(meta)
        CloudSyncCenter.shared.settingsChanged()
    }

    // MARK: Sync

    static func encode() throws -> Data {
        try JSONEncoder().encode(Payload(id: id, fields: localFields()))
    }

    /// Merges another phone's copy field by field. True when this phone holds something
    /// newer or missing there, so the merged copy has to go back out.
    @discardableResult
    static func apply(_ json: Data) throws -> Bool {
        let remote = try JSONDecoder().decode(Payload.self, from: json).fields
        let result = SettingsMerge.merge(local: localFields(), remote: remote)
        var meta = loadMeta()
        applying = true
        defer {
            applying = false
            snapshot = current()
        }
        let known = Set(specs.map(\.key)).union([DayMarks.fieldKey, DayMarks.legacyKey])
        for spec in specs where result.taken.contains(spec.key) {
            guard let field = result.merged[spec.key] else { continue }
            spec.write(field.value)
            meta.times[spec.key] = field.updatedAt
        }
        if let field = result.merged[DayMarks.fieldKey] {
            let marks = DayMarks.pruned(DayMarks.decode(field.value), keepingFrom: dayCutoff())
            store(marks, in: &meta)
            if result.taken.contains(DayMarks.fieldKey) {
                standard.set(DayMarks.markedDays(marks).sorted().joined(separator: ","), forKey: noSpendKey)
            }
        }
        // Kept as the other phone wrote them, so an older app here never drops them.
        meta.extras = result.merged.filter { !known.contains($0.key) }
        saveMeta(meta)
        return result.sendBack
    }
}
