//
//  ByokCheckView.swift
//  Tula
//
//  Settings › AI › Your own AI key › Check Connection: how far a small real
//  request got, and the fix when it stopped.
//

import SwiftUI

struct ByokCheckView: View {
    let provider: ByokProvider
    /// The key or model was changed from here.
    let onChange: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var checker = ByokChecker.shared
    @State private var replacing = false

    private enum StepState { case waiting, checking, done, failed }

    private var config: CloudAIConfig { ByokKeyStore.load(provider) }
    private var checking: Bool { checker.running.contains(provider) }
    private var result: ByokCheckResult? { checking ? nil : checker.latest[provider] }
    private var company: String { provider.companyName }

    var body: some View {
        List {
            verdict
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            steps
            actions
        }
        .navigationTitle("Check connection")
        .navigationBarTitleDisplayMode(.inline)
        .task { if checker.latest[provider] == nil { await check() } }
        .sheet(isPresented: $replacing) {
            ByokKeySheet(provider: provider, onSaved: onChange)
        }
    }

    private func check() async {
        guard !checking else { return }
        let result = await checker.run(provider, config: config)
        if result.outcome == .working { Haptics.success() } else { Haptics.warning() }
    }

    // MARK: Verdict

    private var verdict: some View {
        VStack(spacing: Spacing.sm) {
            ZStack {
                Circle().fill(tint.opacity(0.15)).frame(width: 96, height: 96)
                if let result {
                    Image(systemName: icon(result.outcome)).font(.system(size: 40, weight: .semibold)).foregroundStyle(tint)
                } else {
                    ProgressView().controlSize(.large).tint(tint)
                }
            }
            .padding(.bottom, Spacing.sm)
            .accessibilityHidden(true)
            Text(title).font(.tula(.title2, weight: .bold)).multilineTextAlignment(.center)
            Text(explanation).font(.tula(.subheadline)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.xl)
        .animation(AppAnimation.snappy, value: result)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var tint: Color {
        switch result?.outcome {
        case .none: return .tulaBrandFallback
        case .working: return .green
        case .rejected: return .red
        case .offline: return .secondary
        default: return .orange
        }
    }

    private func icon(_ outcome: ByokCheckResult.Outcome) -> String {
        switch outcome {
        case .working: return "checkmark"
        case .rejected: return "xmark"
        case .offline: return "wifi.slash"
        case .busy: return "hourglass"
        case .noCredit, .modelRefused, .providerDown: return "exclamationmark"
        }
    }

    private var title: String {
        guard let result else { return "Checking your key" }
        switch result.outcome {
        case .working: return "Your key works"
        case .providerDown: return "\(company) is having trouble"
        default: return result.summary
        }
    }

    private var explanation: String {
        guard let result else { return "This takes a few seconds." }
        switch result.outcome {
        case .working: return "\(company) answered in \(result.seconds.formatted(.number.precision(.fractionLength(1)))) seconds."
        case .offline: return "Check your internet connection, then try again. Your key is still saved."
        case .rejected: return "It may have been deleted or copied without its last few characters. Copy it again and replace it."
        case .noCredit: return "Your key is fine, but your \(company) account needs credit before it answers."
        case .busy: return "Your key is fine. \(company) is limiting how often it can be used; it opens up again by itself."
        case .modelRefused: return "Your key is fine, but this model can't be used with it."
        case .providerDown: return "Nothing to fix on your side. Try again in a few minutes."
        }
    }

    // MARK: Steps

    private var steps: some View {
        let outcome = result?.outcome
        let reached = outcome != .offline && outcome != .providerDown
        let accepted = reached && outcome != .rejected
        func state(_ passed: Bool, tried: Bool) -> StepState {
            guard outcome != nil else { return .checking }
            return !tried ? .waiting : passed ? .done : .failed
        }
        return Section {
            step("Reach \(company)", state(reached, tried: true))
            step("Accept your key", state(accepted, tried: reached), detail: "•••• \(String(config.apiKey.suffix(4)))")
            step("Answer an entry", state(outcome == .working, tried: accepted), detail: result?.model ?? config.model)
        } footer: {
            if let detail = result?.detail, outcome != .rejected {
                Text("\(company) said: \(detail)").font(.tula(.footnote))
            }
        }
    }

    private func step(_ title: String, _ state: StepState, detail: String? = nil) -> some View {
        HStack(spacing: Spacing.md) {
            Group {
                switch state {
                case .checking: ProgressView().controlSize(.small)
                case .waiting: Image(systemName: "minus.circle").foregroundStyle(.tertiary)
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
            }
            .font(.tula(.title3))
            .frame(width: 28)
            .accessibilityHidden(true)
            Text(title).foregroundStyle(state == .waiting ? .secondary : .primary)
            Spacer(minLength: Spacing.sm)
            if let detail {
                Text(detail).font(.tula(.footnote)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(state == .done ? "done" : state == .failed ? "failed" : state == .waiting ? "not reached" : "checking")
    }

    // MARK: Actions

    private var actions: some View {
        Section {
            Button(checking ? "Checking…" : "Check Again") { Task { await check() } }
                .disabled(checking)
            switch result?.outcome {
            case .rejected:
                Button("Replace key") { replacing = true }
            case .noCredit:
                Button("Open \(company) Billing") {
                    openURL(provider == .gemini ? ByokKeyStore.keyPage(.gemini) : URL(string: "https://platform.openai.com/settings/organization/billing")!)
                }
            case .modelRefused where config.model != ByokKeyStore.defaults(provider).model:
                Button("Use the Recommended Model") {
                    ByokKeyStore.save(provider, key: config.apiKey, model: ByokKeyStore.defaults(provider).model, endpoint: config.endpoint)
                    onChange()
                    Task { await check() }
                }
            default:
                EmptyView()
            }
        } footer: {
            Text("Sends one short test message to \(company). None of your expenses are in it.").font(.tula(.footnote))
        }
    }
}
