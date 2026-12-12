//
//  AskTulaView.swift
//  Tula
//
//  Ask Tula sheet: a question box, suggestions, and answers worked out on
//  the phone. Pro; on other plans it explains what Pro adds.
//

import SwiftData
import SwiftUI

struct AskTulaView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @FocusState private var fieldFocused: Bool

    @State private var question = ""
    @State private var exchanges: [Exchange] = []
    @State private var isAsking = false
    @State private var showingPaywall = false
    @State private var consentSubject: AIConsent.Subject?
    /// Question waiting for the consent decision.
    @State private var pendingQuestion: String?

    @PrimaryCurrency private var currencyCode

    private var store: EntitlementsStore { EntitlementsStore.shared }
    private var isUnlocked: Bool { store.access(.askTula).isGranted }

    private struct Exchange: Identifiable {
        let id = UUID()
        let question: String
        var result: Result<AskTulaAnswer, AskTulaService.Failure>?
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.lg) {
                        if isUnlocked {
                            if exchanges.isEmpty { intro }
                            ForEach(exchanges) { exchange in
                                exchangeView(exchange).id(exchange.id)
                            }
                        } else {
                            lockedCard
                        }
                    }
                    .padding(.vertical, Spacing.lg)
                    .adaptiveContentWidth()
                }
                .onChange(of: exchanges.count) { _, _ in
                    if let last = exchanges.last {
                        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { proxy.scrollTo(last.id, anchor: .top) }
                    }
                }
            }
            .background(Color.tulaBackground.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if isUnlocked { inputBar }
            }
            .navigationTitle("Ask Tula")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: .pro)
            .sheet(item: $consentSubject) { subject in
                AIConsentSheet(subject: subject) { decision in
                    AIConsent.record(decision, for: subject)
                    consentSubject = nil
                    if decision == .granted, let pending = pendingQuestion {
                        pendingQuestion = nil
                        send(pending)
                    }
                }
            }
        }
    }

    // MARK: Sections

    private var intro: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            Text("Ask about your spending")
                .font(.title2.weight(.bold))
            Text("Only your question goes to Tula AI. The numbers are worked out on your phone, and private items are never included.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Spacing.sm) {
                ForEach(AskTulaService.suggestions, id: \.self) { suggestion in
                    Button {
                        send(suggestion)
                    } label: {
                        Text(suggestion)
                            .font(.subheadline)
                            .padding(.horizontal, Spacing.md)
                            .padding(.vertical, Spacing.sm)
                            .background(Capsule().fill(Color.tulaCardSurface))
                    }
                    .buttonStyle(PressableScaleStyle(scale: 0.97))
                    .disabled(isAsking)
                }
            }
            usageFootnote
        }
    }

    private var lockedCard: some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack {
                    Text("Ask Tula").font(.headline)
                    Spacer()
                    LockedPlanPill(plan: .pro)
                }
                Text("\"How much on food this month?\" \"Top merchants this year?\" Ask in plain words; Tula works out the answer on your phone.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    showingPaywall = true
                } label: {
                    Text("See Pro")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
            }
        }
    }

    @ViewBuilder
    private var usageFootnote: some View {
        let current = store.current
        let left = max(0, current.limits.aiCreditsPerMonth - current.usage.aiCredits)
        let asksLeft = current.limits.askPerMonth > 0 ? max(0, current.limits.askPerMonth - current.usage.asks) : nil
        Text(asksLeft.map { "\($0) questions left in your trial" }
             ?? "Each question uses 1 of your AI entries · \(left) left this month")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func exchangeView(_ exchange: Exchange) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack {
                Spacer(minLength: Spacing.xxxl)
                Text(exchange.question)
                    .font(.subheadline)
                    .foregroundStyle(Color.onBrand)
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            switch exchange.result {
            case .none:
                HStack(spacing: Spacing.sm) {
                    ProgressView()
                    Text("Working it out…").font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, Spacing.sm)
            case .success(let answer):
                answerCard(answer)
            case .failure(let failure):
                failureCard(failure)
            }
        }
    }

    private func answerCard(_ answer: AskTulaAnswer) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text(display(answer.headline))
                    .font(.title3.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = answer.detail {
                    Text(display(detail))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !answer.rows.isEmpty {
                    VStack(spacing: Spacing.sm) {
                        ForEach(answer.rows) { row in
                            answerRow(row)
                        }
                    }
                }
                if let scope = answer.scope {
                    Text(scope).font(.caption).foregroundStyle(.secondary)
                }
                if let footnote = answer.footnote {
                    Text(footnote).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func answerRow(_ row: AskTulaAnswer.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.label).font(.subheadline).lineLimit(1)
                Spacer()
                Text(display(row.value)).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            if let share = row.share {
                GeometryReader { geo in
                    Capsule().fill(Color.tulaBrandFallback.opacity(0.15))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.tulaBrandFallback)
                                .frame(width: max(4, geo.size.width * share))
                        }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
        }
    }

    private func failureCard(_ failure: AskTulaService.Failure) -> some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                Text(AskTulaService.message(for: failure))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                if case .limit = failure {
                    Text("Your own AI key isn't used for Ask Tula yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: Spacing.sm) {
            TextField("Ask about your spending", text: $question, axis: .vertical)
                .lineLimit(1...3)
                .focused($fieldFocused)
                .submitLabel(.send)
                .onSubmit { send(question) }
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.sm)
                .background(Capsule().fill(Color.tulaCardSurface))
                .onChange(of: question) { _, value in
                    if value.count > AskTulaService.maxQuestionLength {
                        question = String(value.prefix(AskTulaService.maxQuestionLength))
                    }
                }
            Button {
                send(question)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
                    .foregroundStyle(canSend ? Color.tulaBrandFallback : Color.secondary)
            }
            .disabled(!canSend)
            .accessibilityLabel("Ask")
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.sm)
        .background(.bar)
    }

    // MARK: Actions

    private var canSend: Bool {
        !isAsking && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Amounts follow Hide numbers like the rest of the app.
    private func display(_ text: String) -> String {
        PrivacyDisplay.shared.display(text, code: currencyCode)
    }

    private func send(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isAsking else { return }
        guard AIConsent.isGranted(.tulaAI) else {
            pendingQuestion = trimmed
            consentSubject = .tulaAI
            return
        }
        Haptics.tap()
        question = ""
        fieldFocused = false
        isAsking = true
        let exchange = Exchange(question: trimmed)
        exchanges.append(exchange)
        Task {
            let result = await AskTulaService.ask(trimmed, in: modelContext)
            if let index = exchanges.firstIndex(where: { $0.id == exchange.id }) {
                exchanges[index].result = result
            }
            isAsking = false
            if case .success = result { Haptics.success() } else { Haptics.error() }
        }
    }
}
