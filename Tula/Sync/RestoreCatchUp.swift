//
//  RestoreCatchUp.swift
//  Tula
//
//  After a new phone restores the newest backup, Home opens straight away and
//  this joins sync behind it, bringing what changed since that backup. Kept
//  until it succeeds or is dismissed, so closing Tula halfway doesn't lose it.
//

import Foundation
import SwiftData
import SwiftUI

@MainActor
@Observable
final class RestoreCatchUp {
    static let shared = RestoreCatchUp()

    enum State: Equatable {
        case idle, running
        case done(newExpenses: Int)
        case failed(String)
        /// Sync is locked with a different passphrase from the backup's.
        case needsPassphrase
    }

    private struct Pending: Codable {
        var uid: String
        var backup: RestoredBackup
    }

    private(set) var state: State = .idle
    private var pending: Pending?
    private var container: ModelContainer?
    private let defaults = UserDefaults.standard
    private static let key = "restoreCatchUp.pending"

    private init() {
        pending = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Pending.self, from: $0) }
    }

    var backupDate: Date? { pending?.backup.date }

    /// Call right after the restore, before anything else can change data.
    func begin(after backup: RestoredBackup, uid: String, container: ModelContainer) {
        CloudSyncCenter.shared.noteRestored(container: container)
        store(Pending(uid: uid, backup: backup))
        Task { await run(container: container) }
    }

    /// Picks up a catch-up that Tula was closed in the middle of. Unstructured:
    /// Home cancels its own tasks when it leaves the screen.
    func resumeIfNeeded(container: ModelContainer) {
        self.container = container
        guard pending != nil, state == .idle else { return }
        Task { await run(container: container) }
    }

    /// At launch Home can appear before the account and plan have loaded.
    func planChanged() {
        if let container { resumeIfNeeded(container: container) }
    }

    /// `passphrase` is typed when sync's differs from the backup's.
    func run(passphrase typed: String? = nil, container: ModelContainer) async {
        guard let pending, state != .running else { return }
        let sync = CloudSyncCenter.shared
        // The account or plan can still be loading; `planChanged` tries again.
        guard sync.isEnabled || sync.canUse else { return }
        guard !sync.isEnabled, AppServices.shared.account.uid == pending.uid else {
            // Sync was turned on in Settings meanwhile, or another account signed in.
            dismiss()
            return
        }
        guard let passphrase = typed ?? CloudBackupCenter.shared.storedPassphrase else {
            state = .needsPassphrase
            return
        }
        state = .running
        switch await sync.enable(passphrase: passphrase, join: .merge, restored: pending.backup, container: container) {
        case .enabled(let merged):
            if typed != nil { CloudBackupCenter.shared.setPassphrase(passphrase) }
            store(nil)
            state = .done(newExpenses: merged?.newExpenses ?? 0)
            try? await Task.sleep(for: .seconds(4))
            if case .done = state { state = .idle }
        case .failed(let reason):
            state = reason == SyncKeyError.wrongPassphrase.errorDescription ? .needsPassphrase : .failed(reason)
        case .needsJoinChoice:
            state = .failed("Couldn't start syncing.")
        }
    }

    /// Stops asking. What was restored stays; sync can be turned on in Settings.
    func dismiss() {
        store(nil)
        state = .idle
    }

    private func store(_ value: Pending?) {
        pending = value
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
    }
}

/// Home's bar while the catch-up runs, and for a moment once it's done. Home
/// shows it only when there's something to say, and does the resuming.
struct RestoreCatchUpBar: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var catchUp = RestoreCatchUp.shared
    @State private var askingPassphrase = false
    @State private var passphrase = ""

    var body: some View {
        Group {
            switch catchUp.state {
            case .idle:
                EmptyView()
            case .running:
                bar(title: "Getting your latest changes", detail: upTo) {
                    ProgressView().tint(OB.accent)
                } actions: {
                    EmptyView()
                }
            case .done(let count):
                doneNote(count)
            case .failed(let reason):
                bar(title: "Couldn't get your latest changes", detail: reason) {
                    Image(systemName: "exclamationmark.arrow.triangle.2.circlepath").foregroundStyle(OB.accent)
                } actions: {
                    action("Try again") { Task { await catchUp.run(container: context.container) } }
                }
            case .needsPassphrase:
                bar(title: "Sync needs its passphrase", detail: "It's different from the one that opened your backup.") {
                    Image(systemName: "lock").foregroundStyle(OB.accent)
                } actions: {
                    action("Enter it") { askingPassphrase = true }
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: catchUp.state)
        .alert("Sync passphrase", isPresented: $askingPassphrase) {
            SecureField("Passphrase", text: $passphrase).textContentType(.password)
            Button("Sync") {
                let typed = passphrase
                passphrase = ""
                Task { await catchUp.run(passphrase: typed, container: context.container) }
            }
            Button("Cancel", role: .cancel) { passphrase = "" }
        } message: {
            Text("The one your other phones use for sync.")
        }
    }

    private var upTo: String {
        guard let date = catchUp.backupDate else { return "Your backup is in" }
        return "Showing everything up to \(WelcomeBackView.when(date))"
    }

    private func bar(title: LocalizedStringKey, detail: String, @ViewBuilder icon: () -> some View,
                     @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            icon().frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.tula(.subheadline, weight: .bold)).foregroundStyle(OB.ink)
                Text(detail).font(.tula(.footnote)).foregroundStyle(OB.muted)
                    .fixedSize(horizontal: false, vertical: true)
                actions()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(OB.soft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
        .transition(.opacity)
    }

    private func action(_ title: LocalizedStringKey, _ perform: @escaping () -> Void) -> some View {
        HStack(spacing: 20) {
            Button(title) { Haptics.tap(); perform() }.foregroundStyle(OB.accent)
            Button("Not now") { Haptics.tap(); catchUp.dismiss() }.foregroundStyle(OB.muted)
        }
        .font(.tula(.subheadline, weight: .semibold))
        .frame(minHeight: 44)
        .buttonStyle(.borderless)
    }

    private func doneNote(_ count: Int) -> some View {
        Label {
            Text(count == 0 ? "Up to date" : count == 1 ? "Up to date · 1 new expense" : "Up to date · \(count) new expenses")
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
        .font(.tula(.subheadline, weight: .bold))
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(Color.tulaCardSurface, in: Capsule())
        .frame(maxWidth: .infinity)
        .transition(.opacity)
    }
}
