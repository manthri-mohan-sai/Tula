import SwiftUI
import UIKit

extension View {
    /// Swipe left to remove a row on a card. The row follows the finger; a flick or a long swipe removes it, a short one
    /// springs back. Does nothing while `action` is nil.
    func swipeToRemove(_ action: (() -> Void)?) -> some View {
        modifier(SwipeToRemove(onRemove: action))
    }
}

private struct SwipeToRemove: ViewModifier {
    let onRemove: (() -> Void)?

    @State private var offset: CGFloat = 0
    @State private var width: CGFloat = 0
    /// From the first movement until the row has settled, so what is behind it is only drawn when it can be seen.
    @State private var isSwiping = false
    @State private var isPastEdge = false
    @State private var isLeaving = false

    private static let removeDistance: CGFloat = 120
    private static let flickSpeed: CGFloat = 700

    func body(content: Content) -> some View {
        content
            .background(isSwiping ? Color.tulaCardSurface : Color.clear)
            .offset(x: offset)
            .background {
                if isSwiping {
                    Color.red.overlay(alignment: .trailing) {
                        Text("Remove")
                            .font(.tula(.subheadline, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.trailing, Spacing.xl)
                    }
                    .accessibilityHidden(true)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(LeftwardPan(isEnabled: onRemove != nil && !isLeaving, onChange: follow, onEnd: release))
            .accessibilityActions {
                if let onRemove { Button("Remove", action: onRemove) }
            }
    }

    private func follow(_ translation: CGFloat) {
        guard !isLeaving else { return }
        isSwiping = true
        // Past the point of removal it resists, and to the right there is nothing to reach.
        offset = translation > 0 ? translation * 0.15
            : translation < -Self.removeDistance ? -Self.removeDistance + (translation + Self.removeDistance) * 0.6 : translation
        let past = translation < -Self.removeDistance
        if past != isPastEdge {
            isPastEdge = past
            Haptics.tap()
        }
    }

    private func release(_ translation: CGFloat, _ velocity: CGFloat) {
        guard !isLeaving else { return }
        isPastEdge = false
        let isRemoving = translation < -Self.removeDistance || velocity < -Self.flickSpeed
        let end = isRemoving ? -width : 0
        let distance = end - offset
        let spring = Animation.interpolatingSpring(duration: isRemoving ? 0.25 : 0.4, bounce: isRemoving ? 0 : 0.2,
                                                   initialVelocity: abs(distance) > 1 ? velocity / distance : 0)
        isLeaving = isRemoving
        withAnimation(AppAnimation.adaptive(spring)) {
            offset = end
        } completion: {
            if isRemoving { onRemove?() } else if offset == 0 { isSwiping = false }
        }
    }
}

/// UIKit's pan, because it can refuse to begin: a SwiftUI drag on a row holds up the scrolling of the list it is in.
private struct LeftwardPan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x < 0 && abs(velocity.x) > abs(velocity.y) * 1.2
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        pan.isEnabled = isEnabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let translation = recognizer.translation(in: recognizer.view).x
        switch recognizer.state {
        case .began, .changed: onChange(translation)
        case .ended: onEnd(translation, recognizer.velocity(in: recognizer.view).x)
        case .cancelled, .failed: onEnd(0, 0)
        default: break
        }
    }
}
