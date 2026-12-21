//
//  RedeemCodeSheet.swift
//  Tula
//
//  "Redeem code" (Settings › Plan) and "Have a code?" (paywall footer):
//  Tula launch promo codes via `redeemCode` (CONTRACT.md v1.1). An unknown
//  code offers the App Store offer-code sheet instead.
//

import SwiftUI

struct RedeemCodeSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var code = ""
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var offerStoreRedemption = false
    @State private var unlockedUntil: Date?
    @State private var unlockedPlan: PlanTier = .pro
    @FocusState private var focused: Bool

    private var trimmedCode: String {
        code.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        Group {
            if let unlockedUntil {
                successView(until: unlockedUntil)
            } else {
                form
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        // A text field brings the keyboard up: keep .large available.
        .fittedSheet(adding: [.large])
    }

    private var form: some View {
        VStack(spacing: Spacing.lg) {
            VStack(spacing: Spacing.sm) {
                Image(systemName: "gift.fill")
                    .font(.tula(.title2, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(width: 56, height: 56)
                    .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text("Redeem a code")
                    .font(.tula(.title3, weight: .bold))
                Text("Codes from Tula unlock Pro without a card. Nothing renews.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            TextField("e.g. LAUNCH30", text: $code)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .font(.tula(.body).monospaced())
                .multilineTextAlignment(.center)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(submit)
                .padding(.horizontal, Spacing.lg)
                .frame(minHeight: 50)
                .background(Color.tulaBackground,
                            in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))

            if let errorMessage {
                Text(errorMessage)
                    .font(.tula(.footnote))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if offerStoreRedemption {
                Button {
                    PurchasesService.shared.presentCodeRedemptionSheet()
                } label: {
                    Label("Is this an App Store code? Redeem it there", systemImage: "apple.logo")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: Spacing.sm) {
                Button(action: submit) {
                    Group {
                        if isSubmitting {
                            ProgressView().tint(Color.onBrand)
                        } else {
                            Text("Redeem")
                                .font(.tula(.body, weight: .semibold))
                                .foregroundStyle(Color.onBrand)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(trimmedCode.isEmpty ? Color.gray : Color.tulaBrandFallback,
                                in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
                .disabled(trimmedCode.isEmpty || isSubmitting)

                Button("Cancel") { dismiss() }
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .onAppear { focused = true }
    }

    private func successView(until: Date) -> some View {
        VStack(spacing: Spacing.lg) {
            Image(systemName: "gift.fill")
                .font(.tula(.title2, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(width: 56, height: 56)
                .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            Text("Tula \(unlockedPlan.displayName) unlocked until \(until.formatted(.dateTime.day().month(.abbreviated)))")
                .font(.tula(.title3, weight: .bold))
                .multilineTextAlignment(.center)
            Text("Enjoy Tula AI. When it ends you move back to Free — nothing is lost.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.tula(.body, weight: .semibold))
                    .foregroundStyle(Color.onBrand)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Color.tulaBrandFallback,
                                in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
        }
    }

    private func submit() {
        guard !trimmedCode.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        offerStoreRedemption = false
        let submitted = trimmedCode
        Task {
            defer { isSubmitting = false }
            do {
                let result = try await AppServices.shared.redeem(code: submitted)
                Haptics.success()
                unlockedPlan = result.plan == .free ? .pro : result.plan
                unlockedUntil = result.trial.promoEndsAt ?? result.expiresAt ?? result.trial.endsAt ?? .now
            } catch let error as BackendError {
                Haptics.error()
                handle(error)
            } catch {
                Haptics.error()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func handle(_ error: BackendError) {
        switch (error, error.reason) {
        case (.notFound, _), (_, "invalid"?):
            errorMessage = "That code isn't valid."
            offerStoreRedemption = true
        case (_, "expired"?):
            errorMessage = "That code has expired."
        case (_, "exhausted"?):
            errorMessage = "That code has been fully claimed."
        case (_, "used"?), (.alreadyExists, _):
            errorMessage = "A launch code has already been used on this account or device."
        case (_, "integrity"?):
            errorMessage = "Couldn't verify this device. Try again later."
        case (.resourceExhausted, _):
            errorMessage = "Too many attempts. Try again in a minute."
        default:
            errorMessage = error.localizedDescription
        }
    }
}
