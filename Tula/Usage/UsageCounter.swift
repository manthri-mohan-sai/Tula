//
//  UsageCounter.swift
//  Tula
//
//  The one place features are counted. Called where something is saved or a screen is open.
//

import Foundation
import SwiftUI

@MainActor
enum UsageCounter {
    /// Settings › Privacy › Share Usage Counts. On unless it's turned off.
    nonisolated static let sharesKey = "usage.shares"
    private static let countsKey = "usage.counts"
    private static var isSending = false

    /// Not before the notice that explains it has been accepted.
    private static var isOn: Bool {
        TulaLegal.hasAcceptedUsageCounts && (UserDefaults.standard.object(forKey: sharesKey) as? Bool ?? true)
    }

    static func count(_ feature: TulaFeature) {
        guard isOn else { return }
        change { $0.count(feature, at: .now) }
    }

    static func sharingChanged() {
        if !isOn { change { $0.clear() } }
    }

    /// After the server answered: the days that are over, then they're forgotten. What fails goes next time.
    static func send() {
        let days = counts.finished(at: .now)
        guard isOn, !isSending, !days.isEmpty else { return }
        isSending = true
        Task {
            defer { isSending = false }
            do {
                try await AppServices.shared.backend.usageCounts(days)
            } catch BackendError.invalidArgument {
                // The server will never take these.
            } catch {
                return
            }
            change { $0.sent(days) }
        }
    }

    private static func change(_ edit: (inout UsageCounts) -> Void) {
        var changed = counts
        edit(&changed)
        UserDefaults.standard.set(try? JSONEncoder().encode(changed), forKey: countsKey)
    }

    private static var counts: UsageCounts {
        UserDefaults.standard.data(forKey: countsKey).flatMap { try? JSONDecoder().decode(UsageCounts.self, from: $0) } ?? UsageCounts()
    }
}

extension View {
    /// Counts a screen once it has been open for 2 seconds, once per visit.
    /// `isTab`: the screen is never closed, so every time it's shown is a visit.
    func countsUse(_ feature: TulaFeature, when isUsed: Bool = true, isTab: Bool = false) -> some View {
        modifier(CountsUse(feature: feature, isUsed: isUsed, isTab: isTab))
    }
}

private struct CountsUse: ViewModifier {
    let feature: TulaFeature
    let isUsed: Bool
    let isTab: Bool
    @State private var isCounted = false

    func body(content: Content) -> some View {
        content.task(id: isUsed) {
            guard isUsed, isTab || !isCounted else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            isCounted = true
            UsageCounter.count(feature)
        }
    }
}
