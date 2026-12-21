//
//  CloudBackupIntroView.swift
//  Tula
//
//  Full-screen explainer shown before the backup passphrase is chosen, in the
//  style of Apple's own welcome sheets: the passphrase is the only key, Tula
//  can't read or recover it, so it has to be kept somewhere safe.
//

import SwiftUI

struct CloudBackupIntroView: View {
    let onContinue: () -> Void
    let onCancel: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        // The hero scrolls with the text and runs under the status bar, so no
        // gap opens between them while scrolling.
        ScrollView {
            hero
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2, content: {
                    Text("Your backups, your key")
                        .font(.tula(.title))
                    Text("Cloud backup locks your data with a passphrase only you know.")
                        .font(.tula(.title3))
                        .foregroundStyle(.secondary)
                })
                VStack(alignment: .leading, spacing: 18) {
                    point("lock.iphone",
                          "Locked on this iPhone",
                          "Each backup is encrypted with your passphrase before it's uploaded.")
                    point("eye.slash",
                          "Not even Tula can read it",
                          "Tula never sees your passphrase, so nobody at Tula can open your backups.")
                    point("key",
                          "You need it to restore",
                          "On a new phone, the passphrase is the only way back in. If it's lost, Tula can't reset it and the backups can't be opened.")
                }
                .padding(.top, 5)
                .padding(.bottom, 20)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
        }
        .ignoresSafeArea(edges: .top)
        .scrollBounceBehavior(.basedOnSize)
        // Text scrolls under the buttons and fades out above them, so the
        // last lines never collide with the footer.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                Text("Save it in your Passwords app or write it down and keep it somewhere safe.")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(action: onContinue) {
                    Text("Choose a Passphrase")
                        .font(.tula(.headline))
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Color.tulaBrandFallback)
                Button("Not Now", action: onCancel)
                    .font(.tula(.subheadline))
            }
            .padding(.horizontal, 28)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .background(alignment: .top) {
                VStack(spacing: 0) {
                    LinearGradient(colors: [Color(.systemBackground).opacity(0), Color(.systemBackground)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 36)
                        .offset(y: -36)
                    Color(.systemBackground)
                }
                .allowsHitTesting(false)
            }
        }
        .background(Color(.systemBackground))
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.7)) { appeared = true }
        }
    }

    private var hero: some View {
        ZStack {
            LinearGradient(colors: [Color.tulaBrandFallback.opacity(0.35), Color(.secondarySystemBackground)],
                           startPoint: .top, endPoint: .bottom)
            Image(systemName: "lock.icloud.fill")
                .font(.system(size: 96, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.tulaBrandFallback)
                .scaleEffect(appeared ? 1 : 0.8)
                .opacity(appeared ? 1 : 0)
                .padding(.top, 36)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
    }

    private func point(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: symbol)
                .font(.tula(.title2))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.tula(.headline))
                Text(detail).font(.tula(.subheadline)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
