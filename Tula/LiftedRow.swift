import SwiftUI
import UIKit

// MARK: Look

/// A row held above its card: an outline and a shadow around it, and a dashed outline where it came from.
struct LiftedRow: ViewModifier {
    /// 0 is lying in the card, 1 is fully lifted.
    var lift: CGFloat
    var offset: CGFloat = 0
    var scale: CGFloat = 1

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(Color.tulaCardSurface)
                    .shadow(color: .black.opacity(0.2 * lift), radius: 10, y: 4)
                    .opacity(lift)
                    .padding(.horizontal, Spacing.xs)
            }
            .overlay {
                shape.strokeBorder(Color.tulaBrandFallback.opacity(0.7 * lift), lineWidth: 1.5)
                    .padding(.horizontal, Spacing.xs)
                    .allowsHitTesting(false)
            }
            .scaleEffect(scale)
            .offset(y: offset)
            .background {
                shape.strokeBorder(Color.tulaBrandFallback.opacity(0.35 * lift), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .padding(Spacing.xs)
            }
    }
}

extension View {
    /// Lifts the row, lets it hover towards the one above and puts it back, each time `trigger` changes: "you can move me".
    func hintsAtDragging(trigger: Int) -> some View { modifier(DragHint(trigger: trigger)) }
}

private struct DragHint: ViewModifier {
    let trigger: Int
    @State private var lift: CGFloat = 0
    @State private var offset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .modifier(LiftedRow(lift: lift, offset: offset))
            .task(id: trigger) {
                guard trigger > 0 else { return }
                withAnimation(AppAnimation.bouncy) { lift = 1; offset = -12 }
                for height in [-7, -12, -7, -12] as [CGFloat] {
                    try? await Task.sleep(for: .seconds(0.2))
                    guard !Task.isCancelled else { break }
                    withAnimation(.easeInOut(duration: 0.2)) { offset = height }
                }
                try? await Task.sleep(for: .seconds(0.2))
                withAnimation(AppAnimation.gentle) { lift = 0; offset = 0 }
            }
    }
}

// MARK: Gesture

/// Hold, then move. UIKit's long press, because once it begins the scrolling, the swipe and the tap all stand back, and
/// because it says when a drag is cancelled, which the system's drag and drop doesn't.
struct HoldToDrag: UIGestureRecognizerRepresentable {
    enum Phase { case began, moved, dropped, cancelled }

    let isEnabled: Bool
    /// How far the finger has moved since the hold, up or down.
    let onChange: (Phase, CGFloat) -> Void

    final class Coordinator { var startY: CGFloat = 0 }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.3
        hold.isEnabled = isEnabled
        return hold
    }

    func updateUIGestureRecognizer(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        // In the window: the row itself moves under the finger.
        let y = recognizer.location(in: nil).y
        switch recognizer.state {
        case .began:
            context.coordinator.startY = y
            onChange(.began, 0)
        case .changed: onChange(.moved, y - context.coordinator.startY)
        case .ended: onChange(.dropped, y - context.coordinator.startY)
        case .cancelled, .failed: onChange(.cancelled, 0)
        default: break
        }
    }
}
