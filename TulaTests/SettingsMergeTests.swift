import Foundation
import Testing
@testable import Tula

/// The same cases as Android's SettingsMergeTest: both apps must merge settings alike.
@Suite("Synced settings merge field by field")
struct SettingsMergeTests {
    private func f(_ value: SyncedJSON, _ at: Int64) -> SyncedSettingField { SyncedSettingField(value: value, updatedAt: at) }

    @Test func newestWinsPerField() {
        let local = ["currency": f(.string("USD"), 200), "hideNumbers": f(.bool(false), 100)]
        let remote = ["currency": f(.string("INR"), 150), "hideNumbers": f(.bool(true), 300)]
        let r = SettingsMerge.merge(local: local, remote: remote)
        #expect(r.merged["currency"] == f(.string("USD"), 200))
        #expect(r.merged["hideNumbers"] == f(.bool(true), 300))
        #expect(r.taken == ["hideNumbers"])
        #expect(r.sendBack)
    }

    @Test func aiReaderAndBackupMergeLikeAnyField() {
        let local = ["aiReader": f(.string("onDevice"), 400), "aiBackup": f(.bool(true), SettingsMerge.legacy)]
        let remote = ["aiReader": f(.string("ownKey"), 300), "aiBackup": f(.bool(false), 350)]
        let r = SettingsMerge.merge(local: local, remote: remote)
        #expect(r.merged["aiReader"]?.value == .string("onDevice"))
        #expect(r.merged["aiBackup"]?.value == .bool(false))
        #expect(r.taken == ["aiBackup"])
        // The raw values both apps write.
        #expect(AIReader.allCases.map(\.rawValue) == ["tulaAI", "ownKey", "onDevice"])
    }

    @Test func unknownRemoteFieldsAreKept() {
        let remote = ["futureSetting": f(.object(["a": .number(1)]), 50)]
        let r = SettingsMerge.merge(local: [:], remote: remote)
        #expect(r.merged["futureSetting"] == remote["futureSetting"])
        #expect(!r.sendBack)
    }

    @Test func defaultsNeverWin() {
        let local = ["currency": f(.string("INR"), 0)]
        let remote = ["currency": f(.string("EUR"), 10)]
        let r = SettingsMerge.merge(local: local, remote: remote)
        #expect(r.merged["currency"]?.value == .string("EUR"))
        #expect(r.taken == ["currency"])
        #expect(!r.sendBack)
    }

    @Test func firstSyncDoesNotOverwriteSyncedValues() {
        let local = ["theme": f(.string("ocean"), SettingsMerge.legacy), "shakeToHide": f(.bool(true), SettingsMerge.legacy)]
        let remote = ["theme": f(.string("rose"), SettingsMerge.legacy)]
        let r = SettingsMerge.merge(local: local, remote: remote)
        #expect(r.merged["theme"]?.value == .string("rose"))
        #expect(r.merged["shakeToHide"]?.value == .bool(true))
        #expect(r.taken == ["theme"])
        #expect(r.sendBack)
    }

    @Test func exactTiePicksTheSameValueOnBothPhones() {
        let a = ["budgetAttention": f(.number(0.8), 500)]
        let b = ["budgetAttention": f(.number(0.9), 500)]
        let onA = SettingsMerge.merge(local: a, remote: b)
        let onB = SettingsMerge.merge(local: b, remote: a)
        #expect(onA.merged == onB.merged)
    }

    @Test func sameValuesNothingToDo() {
        let both = ["summaryTime": f(.string("21:00"), 42)]
        let r = SettingsMerge.merge(local: both, remote: both)
        #expect(r.taken.isEmpty)
        #expect(!r.sendBack)
    }

    // MARK: No-spend days, per day

    private func marks(_ days: [String: (Bool, Int64)]) -> SyncedSettingField {
        DayMarks.field(days.mapValues { DayMark(marked: $0.0, updatedAt: $0.1) })!
    }

    private func decoded(_ r: SettingsMerge.Result) -> [String: DayMark] {
        DayMarks.decode(r.merged[DayMarks.fieldKey]?.value)
    }

    @Test func daysMarkedOnBothPhonesAreKept() {
        let local = [DayMarks.fieldKey: marks(["2026-12-20": (true, 100)])]
        let remote = [DayMarks.fieldKey: marks(["2026-12-21": (true, 200)])]
        let r = SettingsMerge.merge(local: local, remote: remote)
        #expect(DayMarks.markedDays(decoded(r)) == ["2026-12-20", "2026-12-21"])
        #expect(r.taken == [DayMarks.fieldKey])
        #expect(r.sendBack)
    }

    @Test func newerUnmarkWins() {
        let local = [DayMarks.fieldKey: marks(["2026-12-20": (true, 100)])]
        let remote = [DayMarks.fieldKey: marks(["2026-12-20": (false, 300)])]
        let r = SettingsMerge.merge(local: local, remote: remote)
        #expect(decoded(r)["2026-12-20"] == DayMark(marked: false, updatedAt: 300))
        #expect(DayMarks.markedDays(decoded(r)).isEmpty)
        #expect(!r.sendBack)
    }

    @Test func oldWholeSetFieldIsReadAsMarks() {
        let legacy = f(.array([.string("2026-12-18"), .string("2026-12-19")]), 150)
        let local = [DayMarks.fieldKey: marks(["2026-12-19": (false, 400)])]
        let r = SettingsMerge.merge(local: local, remote: [DayMarks.legacyKey: legacy])
        #expect(decoded(r)["2026-12-18"] == DayMark(marked: true, updatedAt: 150))
        #expect(decoded(r)["2026-12-19"] == DayMark(marked: false, updatedAt: 400))
        #expect(r.merged[DayMarks.legacyKey] == nil)
        #expect(r.sendBack)
    }

    @Test func oldDaysArePruned() {
        let all = ["2026-09-01": DayMark(marked: true, updatedAt: 5), "2026-12-01": DayMark(marked: false, updatedAt: 6)]
        #expect(DayMarks.pruned(all, keepingFrom: "2026-10-01").keys.sorted() == ["2026-12-01"])
    }

    @Test func localChangesSkipDaysDroppedForAge() {
        let c = DayMarks.changes(from: ["2026-09-01", "2026-12-20"], to: ["2026-12-21"], at: 9, keepingFrom: "2026-10-01")
        #expect(c == ["2026-12-20": DayMark(marked: false, updatedAt: 9), "2026-12-21": DayMark(marked: true, updatedAt: 9)])
    }

    @Test func dayMarksRoundTrip() {
        let m = ["2026-12-20": DayMark(marked: true, updatedAt: 1_767_000_000_000), "2026-12-21": DayMark(marked: false, updatedAt: 7)]
        #expect(DayMarks.decode(DayMarks.encode(m)) == m)
    }
}
