//
//  AppNotice.swift
//  Tula
//
//  App-wide transient notices (e.g. "Using on-device parsing for the rest
//  of the month"). Posted from anywhere on the main actor, rendered once by
//  `RootTabView` as a capsule at the top of the screen.
//

import SwiftUI
import Observation

@MainActor
@Observable
final class AppNoticeCenter {
    static let shared = AppNoticeCenter()

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let systemImage: String
    }

    private(set) var current: Notice?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    private init() {}

    func post(_ message: String, systemImage: String = "info.circle.fill", duration: Duration = .seconds(3.5)) {
        let notice = Notice(message: message, systemImage: systemImage)
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { current = notice }
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.current?.id == notice.id else { return }
            withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) { self.current = nil }
        }
    }
}

/// Overlay host. Attach once near the root.
struct AppNoticeOverlay: View {
    private var center: AppNoticeCenter { AppNoticeCenter.shared }

    var body: some View {
        VStack {
            if let notice = center.current {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: notice.systemImage)
                        .foregroundStyle(Color.tulaBrandFallback)
                        .accessibilityHidden(true)
                    Text(notice.message)
                        .font(.tula(.subheadline, weight: .medium))
                        .multilineTextAlignment(.leading)
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.sm + 2)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
                .padding(.top, Spacing.sm)
                .padding(.horizontal, Spacing.lg)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isStaticText)
                .onAppear {
                    AccessibilityNotification.Announcement(notice.message).post()
                }
            }
            Spacer()
        }
        .allowsHitTesting(false)
    }
}
