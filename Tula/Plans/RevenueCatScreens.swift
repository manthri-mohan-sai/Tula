//
//  RevenueCatScreens.swift
//  Tula
//
//  RevenueCatUI host for Customer Center (managing an existing subscription).
//  Buying goes through Tula's own plans screen (PlansPaywallView).
//

import SwiftUI
#if canImport(RevenueCatUI)
import RevenueCat
import RevenueCatUI
#endif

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
