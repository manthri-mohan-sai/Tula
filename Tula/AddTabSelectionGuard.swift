import SwiftUI
import UIKit

/// Stops the tab bar from ever selecting the Add tab, and opens Add instead.
///
/// SwiftUI only reports a tab selection after `UITabBarController` has begun
/// switching to that tab, so cancelling it in the selection binding still
/// shows the Add tab's empty page for a moment (the white flash). Here the
/// answer is given earlier, in `tabBarController(_:shouldSelectTab:)`, so the
/// switch never starts.
///
/// SwiftUI owns the tab bar controller's delegate. The coordinator wraps it:
/// it answers `shouldSelectTab` and forwards every other delegate call to
/// SwiftUI's delegate unchanged. If the controller can't be found, nothing is
/// installed and the selection binding's interception still opens Add.
struct AddTabSelectionGuard: UIViewRepresentable {
    let addTabTitle: String
    let onAdd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        context.coordinator.addTabTitle = addTabTitle
        context.coordinator.onAdd = onAdd
        context.coordinator.install(from: view)
    }

    /// Installs once it's in a window, and again on the next run loop in
    /// case the tab bar controller isn't attached yet.
    final class AnchorView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.install(from: self)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.coordinator?.install(from: self)
            }
        }
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate {
        var addTabTitle = ""
        var onAdd: () -> Void = {}
        /// SwiftUI's own delegate. Read from the nonisolated forwarding
        /// overrides, which UIKit only calls on the main thread.
        nonisolated(unsafe) private weak var original: UITabBarControllerDelegate?

        func install(from view: UIView) {
            guard let root = view.window?.rootViewController,
                  let controller = Self.tabBarController(in: root),
                  controller.delegate !== self else { return }
            original = controller.delegate
            controller.delegate = self
        }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            for child in controller.children {
                if let found = tabBarController(in: child) { return found }
            }
            return nil
        }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelectTab tab: UITab) -> Bool {
            // `.search` (iOS 26) arrives as a UISearchTab; the title covers
            // `.prominent` on later releases.
            if tab is UISearchTab || tab.title == addTabTitle {
                onAdd()
                return false
            }
            return original?.tabBarController?(tabBarController, shouldSelectTab: tab) ?? true
        }

        nonisolated override func responds(to aSelector: Selector!) -> Bool {
            super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
        }

        nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let original, original.responds(to: aSelector) { return original }
            return super.forwardingTarget(for: aSelector)
        }
    }
}
