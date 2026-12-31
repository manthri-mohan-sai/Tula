import SwiftUI

// MARK: - Shimmer

/// A diagonal light sweep used to signal "AI is working on this". Apply to any
/// view; the sweep only runs while `active` is true, so it costs nothing at rest.
struct ShimmerModifier: ViewModifier {
    var active: Bool
    var tint: Color = .white

    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                // A continuously sweeping band is exactly the kind of motion
                // Reduce Motion asks us to drop — the host still shows its
                // own "working" affordance.
                if active && !reduceMotion {
                    GeometryReader { geo in
                        let width = geo.size.width
                        LinearGradient(
                            colors: [.clear, tint.opacity(0.55), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: width * 0.6)
                        .offset(x: phase * width * 1.6)
                        .blendMode(.plusLighter)
                        .allowsHitTesting(false)
                    }
                    .mask { content }
                }
            }
            .onAppear { startIfNeeded() }
            .onChange(of: active) { _, _ in startIfNeeded() }
    }

    private func startIfNeeded() {
        guard active, !reduceMotion else { return }
        phase = -1
        withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) {
            phase = 1
        }
    }
}

extension View {
    /// Sweeps a soft light band across the view while `active`.
    func shimmering(active: Bool, tint: Color = .white) -> some View {
        modifier(ShimmerModifier(active: active, tint: tint))
    }
}
