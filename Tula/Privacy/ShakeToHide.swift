//
//  ShakeToHide.swift
//  Tula
//
//  Optional "shake to hide numbers" (Settings › Privacy, off by default).
//

import SwiftUI
import UIKit

extension Notification.Name {
    static let tulaDeviceShaken = Notification.Name("tula.deviceShaken")
}

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .tulaDeviceShaken, object: nil)
        }
        super.motionEnded(motion, with: event)
    }
}

enum HideNumbersToggle {
    /// Flips Hide numbers. Showing amounts again needs unlock while App lock
    /// is on, so a shake (or the Home eye) can't undo it for someone else.
    @MainActor
    static func toggle(refresh: @escaping @MainActor () -> Void) {
        let display = PrivacyDisplay.shared
        let session = PrivacySession.shared
        if !display.hideNumbers || !session.lockMode.isOn {
            display.hideNumbers.toggle()
            Haptics.impact()
            refresh()
            return
        }
        Task {
            guard await session.requireUnlock(reason: "Unlock to show amounts") else { return }
            display.hideNumbers = false
            refresh()
        }
    }
}
