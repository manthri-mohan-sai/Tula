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
    static func authenticateDetailed() async -> Outcome {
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
                localizedReason: "Unlock Tula to view your expenses"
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

    /// Turns the lock off. Writes the same key the Settings toggle and
    /// `TulaApp` read, so the change is picked up everywhere.
    static func disableLock() {
        UserDefaults.standard.set(false, forKey: enabledKey)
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

/// Overlay view shown when the app is locked. Displays a blurred
/// background with a lock icon and "Unlock" button.
struct AppLockView: View {
    let onUnlock: () -> Void

    @State private var isAuthenticating = false
    @State private var feedback: String?
    @State private var lockDisabled = false

    // Resolved once per view instance instead of building an LAContext
    // on every render.
    private let biometricName = AppLockManager.biometricTypeName
    private let biometricIcon = AppLockManager.biometricIconName

    @ScaledMetric(relativeTo: .largeTitle) private var watermarkSize: CGFloat = 80
    @ScaledMetric(relativeTo: .largeTitle) private var glyphSize: CGFloat = 48

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()

            VStack(spacing: Spacing.xl) {
                Spacer()

                Text("तुला")
                    .font(.system(size: watermarkSize, weight: .bold))
                    .foregroundStyle(Color.tulaBrandFallback.opacity(0.3))
                    .accessibilityHidden(true)

                Image(systemName: biometricIcon)
                    .font(.system(size: glyphSize))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .padding(.bottom, Spacing.sm)
                    .accessibilityHidden(true)

                Text("Tula is Locked")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                Text(lockDisabled ? "App Lock has been turned off." : "Use \(biometricName) to unlock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.xl)

                if let feedback {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                        Image(systemName: lockDisabled ? "info.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(lockDisabled ? Color.secondary : .orange)
                            .accessibilityHidden(true)
                        Text(feedback)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, Spacing.xl)
                    .accessibilityElement(children: .combine)
                }

                Button {
                    if lockDisabled {
                        onUnlock()
                    } else {
                        unlock()
                    }
                } label: {
                    Text(lockDisabled ? "Continue" : (feedback == nil ? "Unlock" : "Try Again"))
                        .font(.headline)
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: 320)
                        .frame(minHeight: 44)
                        .padding(.vertical, Spacing.xs)
                        .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
                }
                .padding(.horizontal, Spacing.xl)
                .disabled(isAuthenticating)

                Spacer()
                Spacer()
            }
        }
        .onAppear { unlock() }
    }

    private func unlock() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task {
            let outcome = await AppLockManager.authenticateDetailed()
            await MainActor.run {
                isAuthenticating = false
                switch outcome {
                case .success:
                    feedback = nil
                    onUnlock()
                case .cancelled:
                    feedback = "Authentication was cancelled. Tap Try Again to unlock."
                case .failed:
                    feedback = "\(biometricName) didn't match. Tap Try Again to unlock."
                    AccessibilityNotification.Announcement("Authentication failed. Try again.").post()
                case .unavailable(let message):
                    lockDisabled = true
                    feedback = message
                    AccessibilityNotification.Announcement(message).post()
                }
            }
        }
    }
}
