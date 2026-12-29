import SwiftUI

/// Tapping the tab you're already on scrolls its main list to the top, which also brings
/// the shrunk iOS 26 tab bar back to full size.
@MainActor
@Observable
final class TabReselection {
    static let shared = TabReselection()
    private var taps: [TulaTab: Int] = [:]

    private init() {}

    func reselect(_ tab: TulaTab) { taps[tab, default: 0] += 1 }
    func count(for tab: TulaTab) -> Int { taps[tab] ?? 0 }
}

private struct ScrollsToTopOnReselect: ViewModifier {
    let tab: TulaTab
    @State private var position = ScrollPosition(edge: .top)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onChange(of: TabReselection.shared.count(for: tab)) {
                withAnimation(reduceMotion ? nil : .smooth) { position.scrollTo(edge: .top) }
            }
    }
}

extension View {
    /// Apply to a tab's main scroll view.
    func scrollsToTopOnReselect(_ tab: TulaTab) -> some View { modifier(ScrollsToTopOnReselect(tab: tab)) }
}
