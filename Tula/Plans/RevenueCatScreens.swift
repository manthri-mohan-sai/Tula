//
//  RevenueCatScreens.swift
//  Tula
//
//  RevenueCatUI hosts: the dashboard-designed paywall and Customer Center.
//  Both feed CustomerInfo back to PurchasesService so the plan updates at
//  once; the backend webhook remains the source of truth for gating.
//

import SwiftUI
#if canImport(RevenueCatUI)
import RevenueCat
import RevenueCatUI
#endif

/// Paywall for the `default` offering, as designed in the RevenueCat
/// dashboard. Dismisses itself after a purchase or a restore that unlocks Pro.
struct StorePaywall: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if canImport(RevenueCatUI)
        RevenueCatUI.PaywallView(displayCloseButton: true)
            .onPurchaseCompleted { info in
                PurchasesService.shared.handle(info)
                Task { await AppServices.shared.refreshEntitlements(force: true) }
                dismiss()
            }
            .onRestoreCompleted { info in
                PurchasesService.shared.handle(info)
                Task { await AppServices.shared.refreshEntitlements(force: true) }
                if info.entitlements[PurchasesService.proEntitlement]?.isActive == true
                    || info.entitlements[PurchasesService.plusEntitlement]?.isActive == true {
                    dismiss()
                }
            }
        #else
        PlansPaywallView(initialPlan: .pro)
        #endif
    }
}

extension View {
    /// RevenueCat Customer Center: cancel, refund request, plan change and
    /// restore without leaving the app.
    func customerCenterSheet(isPresented: Binding<Bool>) -> some View {
        sheet(isPresented: isPresented, onDismiss: {
            Task { await AppServices.shared.refreshEntitlements(force: true) }
        }) {
            #if canImport(RevenueCatUI)
            CustomerCenterView()
            #else
            EmptyView()
            #endif
        }
    }
}
