//
//  AppMessageViews.swift
//  Tula
//
//  The server message on Home, and the screens it can open.
//

import SwiftUI

// MARK: - Home banner

struct AppMessageCard: View {
    let message: AppMessage

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @State private var isVisible = false

    private var icon: (name: String, color: Color) {
        switch message.kind {
        case .service: ("exclamationmark.circle.fill", .orange)
        case .news: ("sparkles", .tulaBrandFallback)
        case .plan: ("crown.fill", .tulaBrandFallback)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            Image(systemName: icon.name)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(icon.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.title)
                        .font(.tula(.subheadline, weight: .semibold))
                        .padding(.trailing, 28)
                    Text(message.body)
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 4)
                }
                .accessibilityElement(children: .combine)
                if let title = message.buttonTitle {
                    Button {
                        Haptics.tap()
                        AppMessageCenter.shared.open(message)
                    } label: {
                        Text(title)
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, -Spacing.md)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Spacing.lg)
        .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.tulaCardSurface))
        .overlay(alignment: .topTrailing) { closeButton }
        .onScrollVisibilityChange(threshold: 0.5) { isVisible = $0 }
        .task(id: isVisible && scenePhase == .active) { await countWhenSeen() }
    }

    /// Seen: a second on screen with nothing over it.
    private func countWhenSeen() async {
        guard isVisible, scenePhase == .active else { return }
        while true {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            if !UIApplication.shared.isPresentingOverRoot, !PrivacySession.shared.isLocked {
                return AppMessageCenter.shared.count(.seen, message)
            }
        }
    }

    private var closeButton: some View {
        Button {
            Haptics.tap()
            AppMessageCenter.shared.close(message)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close message")
    }
}

// MARK: - What a message opens

/// Opens what a tapped message points to, in `RootTabView`, once launch and unlock are over
/// and whatever is on screen has been closed: an expense being typed is never thrown away.
struct AppMessagePages: ViewModifier {
    let launchFinished: Bool
    let select: (TulaTab) -> Void
    /// The sheets that waited for it can show now.
    let onClose: () -> Void

    @AppStorage("onboardingComplete") private var onboardingComplete = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    private var center: AppMessageCenter { AppMessageCenter.shared }

    private var isReady: Bool {
        launchFinished && onboardingComplete && scenePhase == .active && !PrivacySession.shared.isLocked
    }

    func body(content: Content) -> some View {
        @Bindable var center = AppMessageCenter.shared
        return content
            .sheet(item: $center.sheet, onDismiss: {
                AppMessageCenter.shared.sheetClosed()
                onClose()
            }) { sheet in
                switch sheet {
                case .page(let message, let page): AppPageView(message: message, page: page)
                case .screen(let destination): AppMessageScreen(destination: destination)
                }
            }
            .task(id: isReady ? center.opening : nil) { await open() }
    }

    private func open() async {
        guard isReady, let opening = center.opening else { return }
        StatementReveal.shared.finish()
        while UIApplication.shared.isPresentingOverRoot {
            try? await Task.sleep(for: .seconds(0.3))
            guard !Task.isCancelled else { return }
        }
        switch opening {
        case .screen(.home): leave(for: .home)
        case .screen(.stats): leave(for: .stats)
        case .screen(.budgets): leave(for: .budgets)
        case .screen(.store):
            let page = await AppStorePage.url()
            guard !Task.isCancelled else { return }
            openURL(page)
            center.finishOpening(nil)
        case .screen, .page:
            center.finishOpening(opening)
        }
    }

    private func leave(for tab: TulaTab) {
        select(tab)
        center.finishOpening(nil)
    }
}

/// The screens that aren't tabs, each as Settings or Home shows it.
private struct AppMessageScreen: View {
    let destination: AppMessage.Destination
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch destination {
        case .plan: pushed { PlanSettingsView() }
        case .reports: pushed { MonthlyReportsListView() }
        case .deliveries: pushed { DeliveriesView() }
        // These bring their own bar and Done.
        case .notifications: RemindersView()
        case .importStatement: ImportView()
        case .plans, .home, .store, .stats, .budgets, .page: PlansPaywallView(initialPlan: .plus)
        }
    }

    private func pushed(@ViewBuilder _ page: () -> some View) -> some View {
        NavigationStack {
            page().toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

extension UIApplication {
    /// A sheet, alert or cover is up, or there's no window yet.
    var isPresentingOverRoot: Bool {
        let window = connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        return window == nil || window?.rootViewController?.presentedViewController != nil
    }
}

// MARK: - App Store

/// Tula's own page. Apple gives the address for the bundle id, so no store id has to be kept in step.
enum AppStorePage {
    private struct Lookup: Decodable {
        struct App: Decodable { let trackId: Int }
        let results: [App]
    }

    /// The App Store itself when the page can't be found, as before the app is on sale.
    static func url() async -> URL {
        let store = URL(string: "https://apps.apple.com")!
        var lookup = URLComponents(string: "https://itunes.apple.com/lookup")!
        lookup.queryItems = [URLQueryItem(name: "bundleId", value: Bundle.main.bundleIdentifier),
                             URLQueryItem(name: "country", value: Locale.current.region?.identifier)]
        guard let url = lookup.url,
              let (data, _) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              let app = (try? JSONDecoder().decode(Lookup.self, from: data))?.results.first else { return store }
        return URL(string: "https://apps.apple.com/app/id\(app.trackId)") ?? store
    }
}
