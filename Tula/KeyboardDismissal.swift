import SwiftUI
import UIKit

/// Closes the keyboard on a tap anywhere outside a field, on every screen and sheet.
///
/// One recognizer on the app's window instead of a gesture per screen: a SwiftUI tap gesture on a
/// Form or List blocks its rows. The tap isn't swallowed, so whatever it landed on still works.
/// Views that help with typing opt out with `keepsKeyboardOnTap()`.
@MainActor
final class KeyboardDismissal: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardDismissal()

    private static let tapName = "tula.keyboardDismissal"
    fileprivate let keepAreas = NSHashTable<KeyboardKeepArea>.weakObjects()
    /// The field that was being edited when the tap began.
    private weak var editing: UIResponder?

    /// Call once at launch, before the first window appears.
    func start() {
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameVisible),
                                               name: UIWindow.didBecomeVisibleNotification, object: nil)
    }

    @objc private func windowBecameVisible(_ notification: Notification) {
        // The app's own windows only: the keyboard, its menus and the lock screen sit at higher levels.
        guard let window = notification.object as? UIWindow, window.windowLevel == .normal,
              window.gestureRecognizers?.contains(where: { $0.name == Self.tapName }) != true else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.name = Self.tapName
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let field = editing, let window = tap.view else { return }
        // After the tap's own action, which may have moved to another field: then the keyboard stays.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            if field.isFirstResponder { window.endEditing(true) }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = gestureRecognizer.view as? UIWindow,
              let field = UIResponder.editingField,
              // The items editor has its own rule, which knows its price boxes.
              window.gestureRecognizers?.contains(where: { $0.name == KeyboardDismissOnTap.tapName }) != true,
              !isControl(touch.view), !isInKeepArea(touch, in: window) else { return false }
        editing = field
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// Fields, switches, pickers, bar buttons and menus (Paste, Select All) handle their own taps.
    private func isControl(_ touched: UIView?) -> Bool {
        var view = touched
        while let current = view {
            if current is UITextField || current is UITextView || current is UISearchBar || current is UIControl
                || current is UINavigationBar || current is UITabBar || current is UIToolbar
                || isSystemMenu(current) { return true }
            view = current.superview
        }
        return false
    }

    /// UIKit's menu views aren't public. SwiftUI's hosting views can have "Menu" somewhere in their
    /// long generic names, so those are left out.
    private func isSystemMenu(_ view: UIView) -> Bool {
        let name = String(describing: type(of: view))
        return name.hasPrefix("_UI") && name.contains("Menu") && !name.contains("<")
    }

    private func isInKeepArea(_ touch: UITouch, in window: UIWindow) -> Bool {
        let root = touch.view.flatMap(presentationRoot)
        return keepAreas.allObjects.contains { area in
            // An area under a sheet doesn't count for taps on the sheet.
            area.window === window && area.bounds.contains(touch.location(in: area)) && presentationRoot(area) === root
        }
    }

    /// The outermost view controller of the screen or sheet a view belongs to.
    private func presentationRoot(_ view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let current = responder, !(current is UIViewController) { responder = current.next }
        var controller = responder as? UIViewController
        while let parent = controller?.parent { controller = parent }
        return controller
    }
}

private extension UIResponder {
    private weak static var found: UIResponder?

    /// The text field being edited, if any.
    static var editingField: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.tulaCaptureFirstResponder), to: nil, from: nil, for: nil)
        return found is UITextInput ? found : nil
    }

    @objc func tulaCaptureFirstResponder() { UIResponder.found = self }
}

/// Marks where a tap keeps the keyboard.
fileprivate final class KeyboardKeepArea: UIView {}

private struct KeyboardKeepAreaView: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyboardKeepArea {
        let view = KeyboardKeepArea()
        view.isUserInteractionEnabled = false
        KeyboardDismissal.shared.keepAreas.add(view)
        return view
    }

    func updateUIView(_ uiView: KeyboardKeepArea, context: Context) {}
}

extension View {
    /// For suggestions and previews used while typing: a tap here doesn't close the keyboard.
    func keepsKeyboardOnTap() -> some View { background(KeyboardKeepAreaView()) }
}
