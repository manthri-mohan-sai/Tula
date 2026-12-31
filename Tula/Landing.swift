import SwiftUI

/// Something came down on a row in a list. What each row around it does about it.
struct Landing {
    struct Push: Equatable {
        /// Changes with every landing, so the same push twice is still two.
        let count: Int
        /// Points up or down, away from the landing.
        let distance: CGFloat
        /// The knock travels: rows further away feel it later.
        let delay: Double
        /// The one it landed on gives a little instead of moving.
        let squash: CGFloat
    }

    private var count = 0
    private(set) var pushes: [AnyHashable: Push] = [:]

    /// - Parameter weight: 1 is a card dropped from where a finger holds it.
    mutating func cameDown<ID: Hashable>(on id: ID, among rows: [ID], weight: CGFloat = 1) {
        guard weight > 0, let place = rows.firstIndex(of: id) else { return }
        count += 1
        pushes = [:]
        for (index, row) in rows.enumerated() where abs(index - place) <= 3 {
            let steps = index - place, far = CGFloat(max(abs(steps), 1))
            pushes[AnyHashable(row)] = Push(count: count, distance: steps == 0 ? 0 : (steps > 0 ? 4 : -4) * weight / far,
                               delay: 0.03 * Double(max(abs(steps) - 1, 0)), squash: steps == 0 ? 0.03 * weight : 0)
        }
    }
}

extension View {
    /// Moves the row when something lands on it or beside it. See `Landing`.
    func jolted(by push: Landing.Push?) -> some View { modifier(Jolt(push: push)) }
}

private struct Jolt: ViewModifier {
    let push: Landing.Push?
    @State private var offset: CGFloat = 0
    @State private var squash: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: 1 + squash * 0.3, y: 1 - squash)
            .offset(y: offset)
            .onChange(of: push) { _, push in
                guard let push else { return }
                Task {
                    if push.delay > 0 { try? await Task.sleep(for: .seconds(push.delay)) }
                    // The knock is quick, getting over it is not.
                    withAnimation(.easeOut(duration: 0.08)) {
                        offset = push.distance
                        squash = push.squash
                    }
                    try? await Task.sleep(for: .seconds(0.08))
                    withAnimation(AppAnimation.settle) {
                        offset = 0
                        squash = 0
                    }
                }
            }
    }
}
