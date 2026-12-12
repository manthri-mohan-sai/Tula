import Foundation
import LocalAuthentication
import SwiftUI

/// Manages app lock state using Face ID / Touch ID.
/// When enabled, the app requires biometric authentication on each
/// foreground return. Falls back to device passcode if biometrics fail.
enum AppLockManager {

    /// UserDefaults key backing the "App Lock" toggle in Settings and the
    /// lock gate in `TulaApp`. Centralised so the manager can switch the
    /// lock off when the device can no longer authenticate.
    static let enabledKey = "appLockEnabled"

    /// Outcome of an authentication attempt, with enough detail for the
    /// UI to react sensibly instead of collapsing everything to `false`.
    enum Outcome: Sendable, Equatable {
        /// The user authenticated.
        case success
        /// The user cancelled or the system interrupted the prompt.
        case cancelled
        /// Biometrics/passcode were presented but didn't match.
        case failed
        /// The device cannot authenticate at all (no passcode set, no
        /// biometrics, policy unavailable). The lock has been switched off
        /// so the user is never stranded; `message` explains why.
        case unavailable(message: String)
    }

    /// Whether *any* device-owner authentication (biometrics or passcode)
    /// is available. This is the policy the lock actually uses, so it's the
    /// right check before enabling the feature.
    static func deviceAuthenticationAvailability() -> (available: Bool, message: String?) {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            return (true, nil)
        }
        return (false, unavailableMessage(for: error))
    }

    /// Whether biometric authentication is available on this device.
    static var isBiometricsAvailable: Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    /// Human-readable name for the biometric type ("Face ID" or "Touch ID").
    static var biometricTypeName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .none:      return "Passcode"
        case .faceID:    return "Face ID"
        case .touchID:   return "Touch ID"
        case .opticID:   return "Optic ID"
        @unknown default: return "Biometrics"
        }
    }

    /// SF Symbol name for the current biometric type.
    static var biometricIconName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .none:      return "lock.fill"
        case .faceID:    return "faceid"
        case .touchID:   return "touchid"
        case .opticID:   return "opticid"
        @unknown default: return "lock.fill"
        }
    }

    /// Attempts biometric authentication. Falls back to device passcode
    /// if biometrics are unavailable or fail. Convenience wrapper kept for
    /// call sites that only need a yes/no (e.g. the scene-phase re-auth).
    static func authenticate() async -> Bool {
        await authenticateDetailed() == .success
    }

    /// Attempts authentication and reports *why* it didn't succeed. When
    /// the device cannot authenticate at all, the lock is disabled so the
    /// user is never locked out of their own data.
    static func authenticateDetailed(reason: String = "Unlock Tula to view your expenses") async -> Outcome {
        let context = LAContext()
        context.localizedCancelTitle = "Cancel"

        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            let message = unavailableMessage(for: policyError)
            disableLock()
            return .unavailable(message: message)
        }

        do {
            let ok = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            )
            return ok ? .success : .failed
        } catch let error as LAError {
            // The pre-check above already confirmed the device can
            // authenticate, so any error thrown *during* evaluation (a
            // failed Face ID falling back to an unavailable passcode,
            // lockout, etc.) is a failed attempt — never a reason to turn
            // the lock off. The user stays on the lock screen.
            switch error.code {
            case .userCancel, .systemCancel, .appCancel, .userFallback:
                return .cancelled
            default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    /// Turns the device lock off when the device can no longer
    /// authenticate. Tula PIN modes don't depend on the device and stay on.
    static func disableLock() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        if PrivacySettings.lockMode == .device {
            PrivacySettings.lockMode = .off
        }
    }

    /// Current biometric enrollment fingerprint (`evaluatedPolicyDomainState`),
    /// nil when biometrics aren't available.
    static func currentBiometricDomainState() -> Data? {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return nil
        }
        return context.evaluatedPolicyDomainState
    }

    /// Biometrics only — no device-passcode fallback. Used by "Tula PIN +
    /// biometrics", where the fallback is the Tula PIN.
    static func authenticateBiometricsOnly(reason: String) async -> Bool {
        let context = LAContext()
        context.localizedFallbackTitle = "Use PIN"
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return false
        }
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                    localizedReason: reason)
        } catch {
            return false
        }
    }

    private static func unavailableMessage(for error: NSError?) -> String {
        let code = error.flatMap { LAError.Code(rawValue: $0.code) }
        switch code {
        case .passcodeNotSet:
            return "App Lock needs a device passcode. Set one in iOS Settings → Face ID & Passcode, then turn App Lock back on."
        case .biometryNotEnrolled:
            return "No Face ID or Touch ID is set up, and no passcode is available. App Lock has been turned off."
        case .biometryNotAvailable:
            return "Biometric authentication isn't available on this device. App Lock has been turned off."
        default:
            return "This device can't authenticate right now, so App Lock has been turned off."
        }
    }
}
