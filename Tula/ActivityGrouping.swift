import Foundation

/// List helpers for expenses already sorted newest first, as Activity's query returns them.
/// They avoid a scan or a regroup of the whole history when only a slice is needed.
nonisolated enum NewestFirst {
    /// The items dated in `start..<end`, found by binary search instead of a full scan.
    static func slice<T>(_ items: [T], from start: Date, to end: Date, date: (T) -> Date) -> ArraySlice<T> {
        let lower = boundary(in: items) { date($0) < end }
        let upper = boundary(in: items) { date($0) < start }
        return items[lower..<max(lower, upper)]
    }

    /// Runs of items that share a key, in list order. Matches `Dictionary(grouping:)` plus a sort
    /// whenever equal keys sit together, which a date-sorted list grouped by day guarantees.
    static func runs<T, Key: Equatable>(_ items: some Sequence<T>, key: (T) -> Key) -> [(key: Key, items: [T])] {
        var result: [(key: Key, items: [T])] = []
        for item in items {
            let itemKey = key(item)
            if let last = result.indices.last, result[last].key == itemKey {
                result[last].items.append(item)
            } else {
                result.append((itemKey, [item]))
            }
        }
        return result
    }

    /// First index where `isOlder` holds; it must be false and then true along the list.
    private static func boundary<T>(in items: [T], where isOlder: (T) -> Bool) -> Int {
        var low = 0
        var high = items.count
        while low < high {
            let mid = (low + high) / 2
            if isOlder(items[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }
}
