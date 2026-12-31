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

/// Which shakes count: those that start and end while Tula is in front. iOS also
/// reports a shake to an app in the background, or once it's opened again.
nonisolated struct ShakeGate {
    /// When Tula last came to the front; nil while it isn't. In `UIEvent.timestamp` time.
    private var inFrontSince: TimeInterval?
    private var startedInFront = false

    mutating func setInFront(_ inFront: Bool, at time: TimeInterval) {
        guard inFront else {
            inFrontSince = nil
            startedInFront = false
            return
        }
        if inFrontSince == nil { inFrontSince = time }
    }

    mutating func began(at time: TimeInterval) { startedInFront = isInFront(at: time) }

    /// True when the shake counts.
    mutating func ended(at time: TimeInterval) -> Bool {
        defer { startedInFront = false }
        return startedInFront && isInFront(at: time)
    }

    private func isInFront(at time: TimeInterval) -> Bool { inFrontSince.map { time >= $0 } ?? false }
}

@MainActor
enum DeviceShake {
    static var gate = ShakeGate()

    static func setInFront(_ inFront: Bool) { gate.setInFront(inFront, at: ProcessInfo.processInfo.systemUptime) }
}

extension UIWindow {
    open override func motionBegan(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { DeviceShake.gate.began(at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime) }
        super.motionBegan(motion, with: event)
    }

    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake, DeviceShake.gate.ended(at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime) {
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
