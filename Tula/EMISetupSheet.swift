//
//  EMISetupSheet.swift
//  Tula
//
//  Basic EMI setup. Collects total + tenure (+ optional interest), then creates
//  a finite monthly recurring rule via EMIPlanner. Balance-correct: installments
//  are generated on their due dates by the recurring engine, not upfront.
//

import SwiftUI
import SwiftData

struct EMISetupSheet: View {
    let accounts: [Account]
    let categories: [Category]
    var initialAmount: Double = 0
    var initialDescription: String = ""
    var initialCategory: Category? = nil
    var initialAccount: Account? = nil
    var currencyCode: String = "INR"
    /// True when pushed onto Add expense's stack instead of a sheet on its sheet.
    var pushed = false
    var title = "Split into EMI"
    var onCreated: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var descriptionText = ""
    @State private var total: Double = 0
    @State private var months = 3
    @State private var hasInterest = false
    @State private var interestAmount: Double = 0
    @State private var processingFee: Double = 0
    @State private var firstDate = Date()
    @State private var category: Category?
    @State private var account: Account?
    @State private var didHydrate = false
    @State private var didCreate = false

    private var interest: Double { hasInterest ? interestAmount : 0 }
    private var perMonth: Double {
        EMIPlanner.installmentAmount(total: total, interest: interest, months: months)
    }
    private var isValid: Bool { total > 0 && months >= 2 && account != nil }

    /// Why "Create" is disabled, so the user is never left guessing.
    private var disabledReason: String? {
        if total <= 0 { return "Enter the total amount to continue." }
        if account == nil { return "Choose an account to continue." }
        return nil
    }

    /// An EMI that began earlier logs its past payments straight away: say so before it happens.
    private var dueNote: String {
        let due = EMIPlanner.dueDates(from: firstDate, months: months).count
        guard due > 1 else {
            return "Each payment is logged automatically on its due date, so your balance updates month by month."
        }
        if due == months { return "All \(due) payments are already due and will be logged now, on their own dates." }
        return "\(due) payments are already due and will be logged now, on their own dates. The rest are logged as they come due."
    }

    private func moneyRow(_ label: String, value: Binding<Double>) -> some View {
        HStack {
            Text(label)
                .accessibilityHidden(true)
            Spacer(minLength: Spacing.md)
            // Not `.combine`: merging a TextField into a combined element
            // breaks VoiceOver editing. The field carries the label itself.
            FormattedAmountField(
                value: value,
                currencyCode: currencyCode,
                placeholder: "0",
                accessibilityLabel: label
            )
                .frame(minWidth: 96)
        }
    }

    /// An EMI is a recurring rule, so it counts against the Free cap.
    @Query private var planCountedRules: [RecurringRule]

    var body: some View {
        PlanLimitGate(resource: .recurring, currentCount: planCountedRules.count, isCreating: true) {
            editor
        }
    }

    private var editor: some View {
        SheetOrPushed(pushed: pushed) {
            Form {
                Section("Purchase") {
                    TextField("Description (e.g. Car Insurance)", text: $descriptionText)
                    moneyRow("Total amount", value: $total)
                }

                Section("Plan") {
                    Stepper("Tenure: ^[\(months) month](inflect: true)", value: $months, in: 2...36)
                    DatePicker("First payment",
                               selection: $firstDate,
                               displayedComponents: .date)
                    Toggle("Add interest", isOn: $hasInterest)
                    if hasInterest {
                        moneyRow("Total interest over tenure", value: $interestAmount)
                    }
                    moneyRow("Processing fee (one-time)", value: $processingFee)
                }

                Section("Category & Account") {
                    Picker("Category", selection: $category) {
                        Text("None").tag(Category?.none)
                        ForEach(categories) { cat in
                            Text(cat.name).tag(Category?.some(cat))
                        }
                    }
                    Picker("Account", selection: $account) {
                        Text("Select").tag(Account?.none)
                        ForEach(accounts) { acc in
                            Text(acc.name).tag(Account?.some(acc))
                        }
                    }
                    if account?.kind == .creditCard {
                        Text("On a credit card the full amount is billed now, but Tula tracks the EMI as a monthly spend so your cash-flow stays accurate. Log your card bill payment separately as a transfer.")
                            .font(.tula(.footnote))
                            .foregroundStyle(.secondary)
                    }
                }

                if isValid {
                    Section {
                        let perMonthText = Currency.format(perMonth, code: currencyCode)
                        let startText = firstDate.formatted(date: .abbreviated, time: .omitted)
                        if processingFee > 0 {
                            let feeText = Currency.format(processingFee, code: currencyCode)
                            Text("^[\(months) monthly payment](inflect: true) of \(perMonthText) starting \(startText). Plus a one-time \(feeText) processing fee.")
                                .font(.tula(.footnote))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("^[\(months) monthly payment](inflect: true) of \(perMonthText) starting \(startText).")
                                .font(.tula(.footnote))
                                .foregroundStyle(.secondary)
                        }
                    } footer: {
                        Text(dueNote)
                            .font(.tula(.footnote))
                    }
                } else if let disabledReason {
                    Section {
                        EmptyView()
                    } footer: {
                        Label(disabledReason, systemImage: "info.circle")
                            .font(.tula(.footnote))
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(!isValid)
                }
            }
            .onAppear {
                guard !didHydrate else { return }
                didHydrate = true
                if initialAmount > 0 { total = initialAmount }
                descriptionText = initialDescription
                category = initialCategory
                account = initialAccount ?? accounts.first
            }
        }
    }

    private func create() {
        // A second tap while the form closes would create the plan twice.
        guard !didCreate else { return }
        didCreate = true
        EMIPlanner.createPlan(
            EMIPlanner.Input(
                description: descriptionText,
                totalAmount: total,
                months: months,
                interestAmount: interest,
                processingFee: processingFee,
                firstPaymentDate: firstDate,
                category: category,
                account: account
            ),
            in: context
        )
        Haptics.success()
        onCreated()
        // Home's recent list and totals update on a save; autosave takes seconds to get there.
        context.safeSave()
        dismiss()
        RecurringEngine.generateMissingInBackground(context.container)
        Task { @MainActor in
            // After the form has closed, so they don't make it stutter.
            try? await Task.sleep(for: .milliseconds(500))
            WidgetRefresh.refresh(using: context)
            NotificationManager.refreshDailyReminder(using: context)
        }
    }
}
