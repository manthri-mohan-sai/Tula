//
//  PrivateMerchantsView.swift
//  Tula
//
//  Settings › Privacy › Private merchants: every expense from these
//  merchants is private, current and future (matched as in merchant rules).
//

import SwiftData
import SwiftUI

struct PrivateMerchantsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<MerchantRule> { $0.isPrivate }, sort: \MerchantRule.pattern)
    private var rules: [MerchantRule]
    @State private var newMerchant = ""
    @State private var showingPaywall = false

    private var trimmed: String { newMerchant.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canAdd: Bool { trimmed.count >= PrivacyScope.minimumPatternLength }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Merchant name, e.g. Apollo Pharmacy", text: $newMerchant)
                            .limitText($newMerchant, to: TextLimits.merchant)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .disabled(!canAdd)
                    }
                } footer: {
                    Text("Expenses whose merchant contains this name become private, including ones you've already logged.")
                        .font(.tula(.footnote))
                }

                Section("Private merchants") {
                    if rules.isEmpty {
                        Text("None yet")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(rules) { rule in
                        Text(rule.pattern.capitalized)
                    }
                    .onDelete(perform: remove)
                }
            }
            .navigationTitle("Private merchants")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: .pro)
        }
    }

    private func add() {
        guard canAdd else { return }
        let merchant = trimmed
        newMerchant = ""
        Task {
            await PrivacyActions.setMerchantPrivate(merchant, category: nil, true, context: context,
                                                    onNeedsPro: { showingPaywall = true })
        }
    }

    /// Removing asks for unlock (making something visible again).
    private func remove(at offsets: IndexSet) {
        let patterns = offsets.map { rules[$0].pattern }
        Task {
            for pattern in patterns {
                await PrivacyActions.setMerchantPrivate(pattern, category: nil, false, context: context)
            }
        }
    }
}
