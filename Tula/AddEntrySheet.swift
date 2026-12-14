//
//  AddEntrySheet.swift
//  Tula
//
//  The Add sheet: an expense by default, a transfer one tap away. Both
//  forms show the same Expense | Transfer switch in their title bar, and
//  the amount typed so far carries across.
//

import SwiftUI

enum EntryMode: String, CaseIterable, Identifiable {
    case expense
    case transfer

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .expense: "Expense"
        case .transfer: "Transfer"
        }
    }
}

/// Title-bar switch shared by both forms.
struct EntryModePicker: View {
    let current: EntryMode
    let onSelect: (EntryMode) -> Void

    var body: some View {
        Picker("Entry type", selection: Binding(
            get: { current },
            set: { mode in
                guard mode != current else { return }
                Haptics.selection()
                onSelect(mode)
            }
        )) {
            ForEach(EntryMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 200)
    }
}

struct AddEntrySheet: View {
    let openCameraOnAppear: Bool

    @State private var mode: EntryMode = .expense
    @State private var carriedAmount: Double = 0
    /// The camera opens with the first expense form only, not after
    /// switching back from Transfer.
    @State private var hasSwitched = false

    var body: some View {
        switch mode {
        case .expense:
            AddExpenseView(
                openCameraOnAppear: openCameraOnAppear && !hasSwitched,
                presetAmount: carriedAmount,
                onSwitchToTransfer: { amount in switchTo(.transfer, carrying: amount) }
            )
        case .transfer:
            TransferFormView(
                presetAmount: carriedAmount,
                onSwitchToExpense: { amount in switchTo(.expense, carrying: amount) }
            )
        }
    }

    private func switchTo(_ newMode: EntryMode, carrying amount: Double) {
        carriedAmount = amount
        hasSwitched = true
        mode = newMode
    }
}
