import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Activity's select gestures for a SwiftUI list: drag two fingers over rows to start selecting
/// them, or one finger down the checks once selecting. `UICollectionView` has these built in; a
/// `ScrollView` doesn't. Row frames and touches are both in the scroll view's content.
@MainActor
final class DragSelector: NSObject, UIGestureRecognizerDelegate {
    /// Visible rows, kept up to date by the rows themselves.
    var frames: [UUID: CGRect] = [:]

    private let scroller = EdgeScroller()
    private var twoFingers: UIPanGestureRecognizer?
    private var alongChecks: UIPanGestureRecognizer?
    private var isSelecting: () -> Bool = { false }
    private var onBegan: (UUID) -> Void = { _ in }
    private var onMoved: (UUID) -> Void = { _ in }
    private var active: UIPanGestureRecognizer?
    private var lastRow: UUID?

    func attach(
        to scrollView: UIScrollView,
        isSelecting: @escaping () -> Bool,
        onBegan: @escaping (UUID) -> Void,
        onMoved: @escaping (UUID) -> Void
    ) {
        detach()
        self.isSelecting = isSelecting
        self.onBegan = onBegan
        self.onMoved = onMoved
        scroller.scrollView = scrollView
        twoFingers = addPan(touches: 2, to: scrollView)
        alongChecks = addPan(touches: 1, to: scrollView)
    }

    /// Also drops the callbacks, which hold on to the screen's state.
    func detach() {
        finish()
        for pan in [twoFingers, alongChecks].compactMap({ $0 }) { pan.view?.removeGestureRecognizer(pan) }
        twoFingers = nil
        alongChecks = nil
        isSelecting = { false }
        onBegan = { _ in }
        onMoved = { _ in }
    }

    private func addPan(touches: Int, to scrollView: UIScrollView) -> UIPanGestureRecognizer {
        let pan = SelectionPan(target: self, action: #selector(panned))
        pan.minimumNumberOfTouches = touches
        pan.maximumNumberOfTouches = touches
        pan.delegate = self
        scrollView.addGestureRecognizer(pan)
        return pan
    }

    // MARK: Dragging

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            guard active == nil, let scrollView = scroller.scrollView, let row = rowID(at: pan.location(in: scrollView)) else { return }
            active = pan
            lastRow = row
            // Lets go of the list, so the drag selects instead of scrolling.
            scrollView.panGestureRecognizer.isEnabled = false
            scrollView.panGestureRecognizer.isEnabled = true
            onBegan(row)
            scroller.begin(at: pan.location(in: scrollView).y - scroller.visibleTop) { [weak self] in self?.reachRow() }
        case .changed:
            guard pan === active, let scrollView = scroller.scrollView else { return }
            reachRow()
            scroller.fingerMoved(to: pan.location(in: scrollView).y - scroller.visibleTop)
        case .ended, .cancelled, .failed:
            if pan === active { finish() }
        default:
            break
        }
    }

    /// Also runs as the list scrolls by itself under a finger held at its edge.
    private func reachRow() {
        guard let active, let scrollView = scroller.scrollView else { return }
        // Between two days there's no row: the last one reached stands.
        guard let row = rowID(at: active.location(in: scrollView)), row != lastRow else { return }
        lastRow = row
        onMoved(row)
    }

    private func finish() {
        scroller.end()
        active = nil
        lastRow = nil
    }

    /// Only the height counts, so a finger drifting off the side keeps selecting.
    private func rowID(at point: CGPoint) -> UUID? {
        frames.first { $0.value.minY <= point.y && point.y < $0.value.maxY }?.key
    }

    // MARK: Delegate

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gesture === alongChecks else { return true }
        guard isSelecting(), let scrollView = scroller.scrollView else { return false }
        let point = touch.location(in: scrollView)
        guard let row = rowID(at: point), let frame = frames[row] else { return false }
        return point.x < frame.minX + 48
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let scrollView = scroller.scrollView, rowID(at: gesture.location(in: scrollView)) != nil else { return false }
        // A second finger landing in the middle of a scroll isn't a selection.
        return gesture === alongChecks || abs(scrollView.panGestureRecognizer.translation(in: scrollView).y) < 40
    }

    /// Two fingers also start a scroll, which `panned` then cancels.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gesture === twoFingers && other === scroller.scrollView?.panGestureRecognizer
    }

    /// On the checks, one finger selects; the list scrolls from anywhere else.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture === alongChecks && other === scroller.scrollView?.panGestureRecognizer
    }
}

/// The row under the finger can't stop it, and lifting the finger doesn't also open that row.
private final class SelectionPan: UIPanGestureRecognizer {
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}
