import SwiftUI

/// The tab bar shrinks while scrolling down (iOS 26+). The system brings it back only once the
/// content reaches the top on some screens, so scrolling up briefly turns shrinking off, which
/// expands the bar at once; it turns back on when the scrolling settles or reverses.
@MainActor
@Observable
final class TabBarMinimizer {
    static let shared = TabBarMinimizer()

    private(set) var suspended = false
    @ObservationIgnored private var upward: CGFloat = 0
    @ObservationIgnored private var resume: Task<Void, Never>?

    /// How far a scroll towards the top must go before the bar comes back, so a jitter doesn't.
    private static let threshold: CGFloat = 24

    private init() {}

    /// The offset held between the content's top and bottom, so a bounce or a pull to refresh,
    /// which springs back towards the top, doesn't count as scrolling up.
    nonisolated static func clampedOffset(y: CGFloat, topInset: CGFloat, bottomInset: CGFloat,
                                          contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        let top = -topInset
        let bottom = max(top, contentHeight + bottomInset - viewportHeight)
        return min(max(y, top), bottom)
    }

    /// `delta` is the change in content offset: negative is towards the top.
    func scrolled(by delta: CGFloat) {
        if delta > 0 {
            upward = 0
            resumeNow()
            return
        }
        upward -= delta
        guard upward > Self.threshold else { return }
        if !suspended { suspended = true }
        resume?.cancel()
        resume = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.resumeNow()
        }
    }

    private func resumeNow() {
        resume?.cancel()
        resume = nil
        if suspended { suspended = false }
    }
}

/// Applied to the tab view. A modifier of its own, so only it redraws when the state flips.
struct MinimizesTabBarOnScroll: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(TabBarMinimizer.shared.suspended ? .never : .onScrollDown)
        } else {
            content
        }
    }
}

/// Applied to a tab's main scroll view: scrolling towards the top brings the full tab bar back.
struct RestoresTabBarOnScrollUp: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                TabBarMinimizer.clampedOffset(y: geometry.contentOffset.y, topInset: geometry.contentInsets.top,
                                              bottomInset: geometry.contentInsets.bottom,
                                              contentHeight: geometry.contentSize.height,
                                              viewportHeight: geometry.containerSize.height)
            } action: { old, new in
                TabBarMinimizer.shared.scrolled(by: new - old)
            }
        } else {
            content
        }
    }
}

extension View {
    func restoresTabBarOnScrollUp() -> some View { modifier(RestoresTabBarOnScrollUp()) }
}
