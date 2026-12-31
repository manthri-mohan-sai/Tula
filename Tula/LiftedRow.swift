import SwiftUI
import UIKit

// MARK: Look

/// A row held above its card: an outline, a shadow that grows with the height, and a dashed outline where it came from.
struct LiftedRow: ViewModifier {
    /// 0 is lying in the card, 1 is fully lifted.
    var lift: CGFloat
    var offset: CGFloat = 0
    /// Degrees it leans, towards or away from the person.
    var tilt: Double = 0
    var scale: CGFloat = 1

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous) }

    func body(content: Content) -> some View {
        content
            .background {
                shape.fill(Color.tulaCardSurface)
                    .shadow(color: .black.opacity(0.18 * lift), radius: 2 + 12 * lift, y: 1 + 8 * lift)
                    .opacity(min(lift * 4, 1))
                    .padding(.horizontal, Spacing.xs)
            }
            .overlay {
                shape.strokeBorder(Color.tulaBrandFallback.opacity(0.6 * lift), lineWidth: 1.5)
                    .padding(.horizontal, Spacing.xs)
                    .allowsHitTesting(false)
            }
            // Nearer to the eye, so a little larger.
            .scaleEffect(scale * (1 + 0.015 * lift))
            .rotation3DEffect(.degrees(tilt), axis: (x: 1, y: 0, z: 0), perspective: 0.4)
            .offset(y: offset)
            .background {
                shape.strokeBorder(Color.tulaBrandFallback.opacity(0.3 * lift), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .padding(Spacing.xs)
            }
    }
}

extension View {
    /// Picks the row up a little, lets it float for a moment and sets it down, each time `trigger` changes: "you can move me".
    func hintsAtDragging(trigger: Int, onTouchDown: @escaping () -> Void) -> some View {
        modifier(DragHint(trigger: trigger, onTouchDown: onTouchDown))
    }
}

private struct DragHint: ViewModifier {
    let trigger: Int
    let onTouchDown: () -> Void
    @State private var lift: CGFloat = 0
    @State private var offset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .modifier(LiftedRow(lift: lift, offset: offset))
            .task(id: trigger) {
                guard trigger > 0 else { return }
                withAnimation(AppAnimation.hint) { lift = 0.7; offset = -7 }
                try? await Task.sleep(for: .seconds(0.75))
                // Nothing held in the air is perfectly still.
                for height in [-5, -7] as [CGFloat] where !Task.isCancelled {
                    withAnimation(.easeInOut(duration: 0.55)) { offset = height }
                    try? await Task.sleep(for: .seconds(0.5))
                }
                withAnimation(AppAnimation.settle) { lift = 0; offset = 0 }
                try? await Task.sleep(for: .seconds(AppAnimation.touchdown))
                if !Task.isCancelled { onTouchDown() }
            }
    }
}

// MARK: Speed

/// How fast a finger is moving along one axis, smoothed, so letting go carries on from it.
struct DragSpeed {
    /// Points per second.
    private(set) var value: CGFloat = 0
    private var place: CGFloat = 0
    private var movedAt = CACurrentMediaTime()

    mutating func move(to new: CGFloat) {
        let now = CACurrentMediaTime()
        value += ((new - place) / CGFloat(max(now - movedAt, 1.0 / 240)) - value) * 0.4
        place = new
        movedAt = now
    }

    /// The speed as a share of the way left, which is what a spring starts from. None once the finger has rested.
    func share(of distance: CGFloat) -> Double {
        guard abs(distance) > 4, CACurrentMediaTime() - movedAt < 0.06 else { return 0 }
        return Double(max(-12, min(12, value / distance)))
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
