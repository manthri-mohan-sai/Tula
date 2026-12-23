//
//  PrivacyOverlay.swift
//  Tula
//
//  The lock screen, PIN challenge and app-switcher cover live in their own
//  UIWindow above the app's window, so they also cover presented sheets
//  (Settings, Add Expense, the vault) — a ZStack in the root view can't.
//

import SwiftUI
import SwiftData
import UIKit
import AuthenticationServices

// MARK: - Window

@MainActor
final class PrivacyOverlayWindow {
    static let shared = PrivacyOverlayWindow()

    /// Set at launch; used by "Erase private data and reset PIN".
    var container: ModelContainer?
    /// The lock screen waits for the launch animation; the root view shows
    /// an opaque cover underneath it until then.
    var isReadyForLockScreen = false {
        didSet { sync() }
    }

    /// Set when Face ID was just asked for over the launch splash and
    /// didn't succeed: the lock screen then waits for a tap instead of
    /// prompting again straight away.
    var skipNextAutoPrompt = false

    private var window: UIWindow?

    private init() {}

    /// Shows or hides the overlay to match `PrivacySession`.
    func sync() {
        let session = PrivacySession.shared
        let lockWanted = session.isLocked && isReadyForLockScreen
        // Until the launch splash is done it is the cover: the Face ID sheet
        // bounces the scene through inactive, and a second cover would flash
        // the static mark over the held animation.
        let coverWanted = session.isCovered && isReadyForLockScreen
        let wanted = lockWanted || session.challenge != nil || coverWanted
        if wanted { show() } else { hide() }
    }

    private func show() {
        guard window == nil, let scene = activeScene() else { return }
        let overlay = UIWindow(windowScene: scene)
        overlay.windowLevel = .alert + 1
        let host = UIHostingController(rootView: PrivacyOverlayRoot())
        host.view.backgroundColor = .clear
        overlay.rootViewController = host
        overlay.makeKeyAndVisible()
        window = overlay
    }

    private func hide() {
        guard let overlay = window else { return }
        overlay.isHidden = true
        window = nil
        overlay.windowScene?.windows.first { $0 !== overlay && !$0.isHidden }?.makeKey()
    }

    private func activeScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
            ?? scenes.first
    }
}

private struct PrivacyOverlayRoot: View {
    private let session = PrivacySession.shared

    var body: some View {
        Group {
            if session.isLocked && !session.lockUndecided {
                PrivacyLockScreen()
            } else if let challenge = session.challenge {
                PINChallengeView(reason: challenge.reason)
            } else {
                PrivacyCoverView()
            }
        }
        .tint(Color.tulaBrandFallback)
        // The lock screen isn't mounted while undecided, so the cover takes
        // over its job of resuming as soon as UIKit reports active.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if session.lockUndecided { session.resumeFromBackground() }
        }
    }
}

// MARK: - Cover

/// Brand cover for the app switcher and the cold-start frame before the
/// lock screen appears.
struct PrivacyCoverView: View {
    @ScaledMetric(relativeTo: .largeTitle) private var watermarkSize: CGFloat = 80

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            TulaMark()
                .frame(width: watermarkSize)
        }
    }
}

// MARK: - Lock screen

struct PrivacyLockScreen: View {
    private let session = PrivacySession.shared

    @State private var feedback: String?
    @State private var isAuthenticating = false
    @State private var showingForgotPIN = false
    @State private var lockDisabled = false
    @State private var awaitingActivation = UIApplication.shared.applicationState != .active

    private let biometricName = AppLockManager.biometricTypeName
    private let biometricIcon = AppLockManager.biometricIconName

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if session.lockMode.usesPIN {
                PINEntryView(
                    title: "Enter your Tula PIN",
                    message: feedback,
                    biometricIcon: session.biometricsAllowed ? biometricIcon : nil,
                    onBiometrics: { Task { await tryBiometrics() } },
                    onForgot: { showingForgotPIN = true },
                    onSubmit: { pin in session.verifyPIN(pin) }
                )
            } else {
                deviceLock
            }
        }
        // The overlay appears while the app is still in the background;
        // Face ID can only be asked for once it's active again.
        // Only after a real trip to the background: the Face ID sheet
        // itself bounces the app through inactive, and re-prompting then
        // would loop after a cancel.
        .onAppear { if !awaitingActivation { autoPrompt() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            awaitingActivation = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard awaitingActivation else { return }
            awaitingActivation = false
            // iOS can report activation here before the scene phase reaches
            // the session: apply the auto-lock delay first, and prompt only
            // if Tula is still locked after it.
            session.resumeFromBackground()
            guard session.isLocked else { return }
            autoPrompt()
        }
        .sheet(isPresented: $showingForgotPIN) {
            ForgotPINView()
        }
    }

    private func autoPrompt() {
        if PrivacyOverlayWindow.shared.skipNextAutoPrompt {
            PrivacyOverlayWindow.shared.skipNextAutoPrompt = false
            return
        }
        guard UIApplication.shared.applicationState == .active, !showingForgotPIN else { return }
        if session.lockMode == .device || session.biometricsAllowed {
            Task { await tryBiometrics() }
        }
    }

    private var deviceLock: some View {
        VStack(spacing: Spacing.xl) {
            Spacer()
            Image(systemName: biometricIcon)
                .font(.system(size: 48))
                .foregroundStyle(Color.tulaBrandFallback)
                .accessibilityHidden(true)
            Text("Tula is Locked")
                .font(.tula(.title3, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(feedback ?? "Use \(biometricName) to unlock")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xl)
            Button {
                if lockDisabled {
                    session.resolveDisabledLock()
                } else {
                    Task { await tryBiometrics() }
                }
            } label: {
                Text(lockDisabled ? "Continue" : (feedback == nil ? "Unlock" : "Try Again"))
                    .font(.tula(.headline))
                    .foregroundStyle(Color.onBrand)
                    .frame(maxWidth: 320, minHeight: 44)
                    .padding(.vertical, Spacing.xs)
                    .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
            }
            .padding(.horizontal, Spacing.xl)
            .disabled(isAuthenticating)
            Spacer()
            Spacer()
        }
    }

    private func tryBiometrics() async {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        let outcome = await session.unlockWithBiometrics(reason: "Unlock Tula to view your expenses")
        switch outcome {
        case .success:
            feedback = nil
        case .cancelled:
            if session.lockMode == .device {
                feedback = "Authentication was cancelled. Tap Try Again to unlock."
            }
        case .failed:
            if session.lockMode == .device {
                feedback = "\(biometricName) didn't match. Tap Try Again to unlock."
            }
        case .unavailable(let message):
            // The device can't authenticate; the device lock was switched off
            // so the user isn't stranded.
            lockDisabled = true
            feedback = message
        }
    }
}

// MARK: - Challenge

/// PIN prompt for an action inside an unlocked app (vault, export, …).
struct PINChallengeView: View {
    let reason: String
    private let session = PrivacySession.shared
    @State private var showingForgotPIN = false

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    Button("Cancel") { session.cancelChallenge() }
                        .padding(Spacing.lg)
                }
                PINEntryView(
                    title: "Enter your Tula PIN",
                    message: reason,
                    biometricIcon: nil,
                    onBiometrics: {},
                    onForgot: { showingForgotPIN = true },
                    onSubmit: { pin in session.verifyPIN(pin) }
                )
            }
        }
        .sheet(isPresented: $showingForgotPIN) {
            ForgotPINView()
        }
    }
}

// MARK: - PIN pad

/// Dots + keypad. Auto-submits once the stored PIN length is reached and
/// shows the wrong-PIN / lockout state.
struct PINEntryView: View {
    let title: String
    var message: String?
    var biometricIcon: String?
    var onBiometrics: () -> Void
    var onForgot: () -> Void
    var onSubmit: (String) -> PINStore.VerifyResult

    @State private var digits = ""
    @State private var error: String?
    @State private var lockedUntil: Date?
    @State private var now = Date.now

    private var pinLength: Int { PINStore.shared.storedHash?.length ?? PINHash.allowedLengths.upperBound }
    private var remaining: TimeInterval { lockedUntil.map { max(0, $0.timeIntervalSince(now)) } ?? 0 }

    var body: some View {
        VStack(spacing: Spacing.xl) {
            Spacer(minLength: Spacing.lg)
            Image(systemName: "lock.fill")
                .font(.system(size: 36))
                .foregroundStyle(Color.tulaBrandFallback)
                .accessibilityHidden(true)
            Text(title)
                .font(.tula(.title3, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let message {
                Text(message)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.xl)
            }
            PINDots(filled: digits.count, total: pinLength)
            Text(statusText ?? " ")
                .font(.tula(.footnote))
                .foregroundStyle(.red)
                .multilineTextAlignment(.center)
                .frame(minHeight: 18)
            PINKeypad(
                biometricIcon: biometricIcon,
                disabled: remaining > 0,
                onDigit: append,
                onDelete: { if !digits.isEmpty { digits.removeLast() } },
                onBiometrics: onBiometrics
            )
            Button("Forgot PIN?", action: onForgot)
                .font(.tula(.footnote, weight: .semibold))
            Spacer(minLength: Spacing.lg)
        }
        .padding(.horizontal, Spacing.xl)
        .onAppear { refreshLockout() }
        .task(id: lockedUntil) {
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                now = .now
            }
        }
    }

    private var statusText: String? {
        if remaining > 0 {
            return "Too many attempts. Try again in \(Self.durationText(remaining))."
        }
        return error
    }

    private func append(_ digit: String) {
        guard remaining == 0, digits.count < pinLength else { return }
        digits.append(digit)
        error = nil
        if digits.count == pinLength { submit() }
    }

    private func submit() {
        let pin = digits
        digits = ""
        switch onSubmit(pin) {
        case .success:
            Haptics.success()
        case .wrong(let lockedFor):
            Haptics.error()
            error = "Wrong PIN."
            if lockedFor > 0 { lockedUntil = Date.now.addingTimeInterval(lockedFor) }
            AccessibilityNotification.Announcement("Wrong PIN").post()
        case .lockedOut(let remaining):
            lockedUntil = Date.now.addingTimeInterval(remaining)
        case .noPIN:
            error = "No PIN is set."
        }
        now = .now
    }

    private func refreshLockout() {
        let remaining = PINLockoutPolicy.remainingLockout(PINStore.shared.lockoutState, now: .now)
        lockedUntil = remaining > 0 ? Date.now.addingTimeInterval(remaining) : nil
        now = .now
    }

    static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        if total >= 60 {
            let minutes = (total + 59) / 60
            return minutes == 1 ? "1 minute" : "\(minutes) minutes"
        }
        return total == 1 ? "1 second" : "\(total) seconds"
    }
}

struct PINDots: View {
    let filled: Int
    let total: Int

    var body: some View {
        HStack(spacing: Spacing.md) {
            ForEach(0..<total, id: \.self) { index in
                Circle()
                    .strokeBorder(Color.tulaBrandFallback, lineWidth: 1.5)
                    .background(Circle().fill(index < filled ? Color.tulaBrandFallback : .clear))
                    .frame(width: 14, height: 14)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(filled) of \(total) digits entered")
    }
}

struct PINKeypad: View {
    var biometricIcon: String?
    var disabled: Bool
    var onDigit: (String) -> Void
    var onDelete: () -> Void
    var onBiometrics: () -> Void

    private let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    var body: some View {
        VStack(spacing: Spacing.md) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: Spacing.xl) {
                    ForEach(row, id: \.self) { digit in key(digit) }
                }
            }
            HStack(spacing: Spacing.xl) {
                if let biometricIcon {
                    roundButton(systemImage: biometricIcon, label: "Use biometrics", action: onBiometrics)
                } else {
                    Color.clear.frame(width: 72, height: 72)
                }
                key("0")
                roundButton(systemImage: "delete.left", label: "Delete", action: onDelete)
            }
        }
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
    }

    private func key(_ digit: String) -> some View {
        Button {
            Haptics.selection()
            onDigit(digit)
        } label: {
            Text(digit)
                .font(.tulaSystem(.title, weight: .medium))
                .frame(width: 72, height: 72)
                .background(Circle().fill(Color.tulaCardSurface))
        }
        .buttonStyle(.plain)
    }

    private func roundButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.tula(.title2))
                .frame(width: 72, height: 72)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - PIN setup

/// Enter a new 4–6 digit PIN twice. Used by Settings › Privacy and by the
/// forgot-PIN reset.
struct PINSetupView: View {
    var title: String = "Set a Tula PIN"
    var onDone: (String) -> Void
    var onCancel: () -> Void

    @State private var first: String?
    @State private var digits = ""
    @State private var error: String?

    private var stepTitle: String { first == nil ? title : "Confirm your PIN" }

    var body: some View {
        VStack(spacing: Spacing.xl) {
            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                if first == nil && PINHash.isValid(digits) {
                    Button("Next") { advance() }
                        .fontWeight(.semibold)
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.top, Spacing.lg)
            Spacer(minLength: 0)
            Text(stepTitle)
                .font(.tula(.title3, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(first == nil ? "4 to 6 digits." : "Enter the same PIN again.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            PINDots(filled: digits.count, total: first?.count ?? max(PINHash.allowedLengths.lowerBound, digits.count))
            Text(error ?? " ")
                .font(.tula(.footnote))
                .foregroundStyle(.red)
                .frame(minHeight: 18)
            PINKeypad(
                biometricIcon: nil,
                disabled: false,
                onDigit: append,
                onDelete: { if !digits.isEmpty { digits.removeLast() } },
                onBiometrics: {}
            )
            Spacer(minLength: Spacing.lg)
        }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
    }

    private func append(_ digit: String) {
        error = nil
        if let first {
            guard digits.count < first.count else { return }
            digits.append(digit)
            if digits.count == first.count { confirm(first) }
        } else {
            guard digits.count < PINHash.allowedLengths.upperBound else { return }
            digits.append(digit)
            if digits.count == PINHash.allowedLengths.upperBound { advance() }
        }
    }

    private func advance() {
        guard PINHash.isValid(digits) else { return }
        first = digits
        digits = ""
    }

    private func confirm(_ pin: String) {
        if digits == pin {
            Haptics.success()
            onDone(pin)
        } else {
            Haptics.error()
            error = "PINs didn't match. Start again."
            first = nil
            digits = ""
        }
    }
}

// MARK: - Forgot PIN

/// Signed in with Apple or Google: re-authenticate to set a new PIN.
/// Otherwise the only way back in is erasing private data.
struct ForgotPINView: View {
    @Environment(\.dismiss) private var dismiss
    private let services = AppServices.shared

    @State private var currentNonce: String?
    @State private var verified = false
    @State private var errorMessage: String?
    @State private var showingEraseConfirm = false
    @State private var isWorking = false

    var body: some View {
        if verified {
            PINSetupView(title: "Set a new Tula PIN", onDone: { pin in
                PINStore.shared.setPIN(pin)
                PrivacySession.shared.didResetPIN()
                dismiss()
            }, onCancel: { dismiss() })
        } else {
            NavigationStack {
                List {
                    if services.account.isLinkedWithApple || services.account.isLinkedWithGoogle {
                        Section {
                            if services.account.isLinkedWithApple {
                                AppleSignInButton(label: .continue) { request in
                                    let nonce = AccountSettingsView.randomNonce()
                                    currentNonce = nonce
                                    request.requestedScopes = []
                                    request.nonce = AccountSettingsView.sha256(nonce)
                                } onCompletion: { result in
                                    handleApple(result)
                                }
                                .standaloneListRow()
                            }
                            if services.account.isLinkedWithGoogle, GoogleSignInFlow.isAvailable {
                                GoogleSignInButton(title: "Continue with Google", action: verifyWithGoogle)
                                    .standaloneListRow()
                            }
                        } footer: {
                            Text("Confirm it's you with the login linked to Tula, then choose a new PIN. Nothing is deleted.")
                                .font(.tula(.footnote))
                        }
                    }
                    Section {
                        Button("Erase private data and reset PIN", role: .destructive) {
                            showingEraseConfirm = true
                        }
                    } footer: {
                        Text("Permanently deletes your private expenses and everything in the vault, then turns the Tula PIN off. Other expenses are kept.")
                            .font(.tula(.footnote))
                    }
                    if let errorMessage {
                        Section { Text(errorMessage).foregroundStyle(.red) }
                    }
                }
                .navigationTitle("Forgot PIN")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .disabled(isWorking)
                .confirmationDialog("Erase private data?", isPresented: $showingEraseConfirm, titleVisibility: .visible) {
                    Button("Erase and reset PIN", role: .destructive) { erase() }
                } message: {
                    Text("Private expenses and the vault are deleted from this device. This can't be undone.")
                }
            }
        }
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) {
        guard case .success(let authorization) = result,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8),
              let nonce = currentNonce else {
            if case .failure(let error) = result, (error as? ASAuthorizationError)?.code != .canceled {
                errorMessage = "Apple sign-in didn't complete. Try again."
            }
            return
        }
        isWorking = true
        Task {
            defer { isWorking = false }
            if await services.reauthenticateApple(idToken: idToken, rawNonce: nonce) {
                verified = true
            } else {
                errorMessage = "Couldn't confirm it's you. Use the Apple ID linked to Tula and check your connection."
            }
        }
    }

    private func verifyWithGoogle() {
        Task {
            do {
                guard let tokens = try await GoogleSignInFlow.run() else { return }
                isWorking = true
                defer { isWorking = false }
                if await services.reauthenticateGoogle(idToken: tokens.idToken, accessToken: tokens.accessToken) {
                    verified = true
                } else {
                    errorMessage = "Couldn't confirm it's you. Use the Google account linked to Tula and check your connection."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func erase() {
        guard let container = PrivacyOverlayWindow.shared.container else { return }
        let context = ModelContext(container)
        PrivateDataEraser.erase(in: context)
        PrivacySession.shared.setLockMode(.off)
        PrivacySession.shared.refreshScope(using: context)
        PrivacySession.shared.didResetPIN()
        WidgetRefresh.refresh(using: context)
        dismiss()
    }
}

// MARK: - Erase

enum PrivateDataEraser {
    /// Deletes private expenses, vault accounts (with their expenses and
    /// transfers), vault budgets and private recurring rules.
    static func erase(in context: ModelContext) {
        let scope = PrivacyScope.make(in: context)
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        for expense in expenses where scope.isPrivate(expense) {
            context.delete(expense)
        }
        let rules = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        for rule in rules where scope.isPrivate(rule) {
            ModelDeletion.delete(rule, in: context)
        }
        let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        for budget in budgets where budget.isVault {
            context.delete(budget)
        }
        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        for account in accounts where account.isVault {
            ModelDeletion.delete(account, in: context)
        }
        context.safeSave()
    }
}
