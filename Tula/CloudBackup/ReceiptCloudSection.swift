//
//  ReceiptCloudSection.swift
//  Tula
//
//  Cloud Backup › Receipt photos: cloud usage, full / daily-limit / after-Pro
//  warnings, Save as ZIP, and the questions about removing cloud copies.
//  Saving never deletes anything on its own.
//

import SwiftData
import SwiftUI

struct ReceiptCloudSection: View {
    @Environment(\.modelContext) private var context
    @State private var receipts = ReceiptSyncCenter.shared
    @State private var sync = CloudSyncCenter.shared
    @State private var job = ReceiptZipJob.shared
    @State private var savedFolderShown = false
    @Environment(\.openURL) private var openURL
    @State private var years: [Int] = []
    @State private var choosingYear = false
    @State private var busy: String?
    @State private var result: ReceiptZipResult?
    @State private var askDelete = false
    @State private var confirmDeleteNow = false
    @State private var message: String?
    let onUpgrade: () -> Void

    private static let warnAt = 0.8

    private var removalDate: Date? {
        guard sync.pause == .plan, let usage = receipts.usage, usage.bytes > 0 else { return nil }
        return usage.removalDate()
    }

    var body: some View {
        Section {
            Toggle("Sync receipt photos", isOn: Binding(
                get: { receipts.isEnabled },
                set: { receipts.setEnabled($0, context: context) }
            ))
            .tint(Color.tulaBrandFallback)
            if let usage = receipts.usage {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Receipt photos in the cloud").font(.tula(.subheadline, weight: .semibold))
                    ProgressView(value: min(usage.fraction, 1))
                        .tint(usage.fraction >= Self.warnAt ? .orange : Color.tulaBrandFallback)
                    Text("\(Self.size(usage.bytes)) of \(Self.size(usage.capBytes))")
                        .font(.tula(.caption)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                warning(usage)
            }
            if job.isRunning {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.total > 0 ? "Saving receipts · \(job.done) of \(job.total)" : "Saving receipts…")
                            .font(.tula(.subheadline))
                        ProgressView(value: job.total > 0 ? Double(job.done) / Double(job.total) : 0)
                    }
                    Button("Cancel", role: .cancel) { job.cancel() }
                        .buttonStyle(.borderless)
                }
            } else {
                Button {
                    years = receipts.years(context: context)
                    if years.isEmpty { message = "No receipt photos to save yet." } else { choosingYear = true }
                } label: {
                    Label(busy ?? "Save Receipts as ZIP", systemImage: "archivebox")
                }
                .disabled(busy != nil)
                if let paused = job.pausedYear {
                    Button {
                        job.start(year: paused, container: context.container)
                    } label: {
                        Label("Saving paused · Continue", systemImage: "arrow.clockwise")
                    }
                }
            }
            if let message { Text(message).font(.tula(.footnote)).foregroundStyle(.secondary) }
            if savedFolderShown {
                Button {
                    if let url = URL(string: "shareddocuments://" + ReceiptSyncCenter.zipFolder.path) { openURL(url) }
                } label: {
                    Label("Show in Files", systemImage: "folder")
                }
            }
        } header: {
            Text("Receipt photos")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text(receipts.isEnabled ? "Photos sync encrypted with your passphrase, up to \(Self.size(receipts.usage?.capBytes ?? ReceiptUsage.defaultCap)). Saving a ZIP downloads and decrypts them on this iPhone into Files › On My iPhone › Tula › Receipts, and keeps going if you leave Tula. Nothing is deleted unless you choose to." : "Off on this iPhone: photos stay here and are included in backups. Photos already in the cloud stay there, and you can still save them as a ZIP.")
                .font(.tula(.footnote))
        }
        .task { await receipts.loadUsage() }
        .confirmationDialog("Which receipts?", isPresented: $choosingYear, titleVisibility: .visible) {
            Button("All Receipts") { save(year: nil) }
            ForEach(years, id: \.self) { y in Button(String(y)) { save(year: y) } }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: job.result != nil, initial: true) { _, ready in
            guard ready, let saved = job.result else { return }
            job.consumeResult()
            savedFolderShown = true
            if saved.cloudIDs.isEmpty {
                message = "Saved \(saved.saved) receipts to Files › On My iPhone › Tula › Receipts." + missingText(saved)
            } else {
                result = saved
                askDelete = true
            }
        }
        .onChange(of: job.lastError) { _, error in if let error { message = error } }
        .alert(deleteTitle, isPresented: $askDelete, presenting: result) { r in
            if let removalDate {
                Button("Delete Now", role: .destructive) { confirmDeleteNow = true }
                Button("Keep Until \(removalDate.formatted(date: .abbreviated, time: .omitted))", role: .cancel) { self.result = nil }
            } else if (receipts.usage?.fraction ?? 0) >= Self.warnAt {
                Button("Delete from Cloud", role: .destructive) { deleteCloudCopies(r) }
                Button("Keep in Cloud", role: .cancel) { self.result = nil }
            } else {
                Button("Keep in Cloud", role: .cancel) { self.result = nil }
                Button("Delete from Cloud", role: .destructive) { deleteCloudCopies(r) }
            }
        } message: { r in
            Text(deleteMessage(r))
        }
        .alert("Delete cloud copies now?", isPresented: $confirmDeleteNow, presenting: result) { r in
            Button("Delete Now", role: .destructive) { deleteCloudCopies(r) }
            Button("Cancel", role: .cancel) { self.result = nil }
        } message: { r in
            Text("\(r.cloudIDs.count) receipts leave the cloud now instead of on \(removalDate?.formatted(date: .abbreviated, time: .omitted) ?? "the removal date"). Your other devices keep receipts they've already opened.")
        }
    }

    @ViewBuilder
    private func warning(_ usage: ReceiptUsage) -> some View {
        if let removalDate {
            Button(action: onUpgrade) {
                LabeledContent {
                    Text("See Pro")
                } label: {
                    Text("Receipt photos leave the cloud on \(removalDate.formatted(date: .abbreviated, time: .omitted))")
                    Text("Pro has ended. Save them as a ZIP, or get Pro again to keep them. Photos on your devices stay.")
                }
            }
        } else if usage.full {
            Label {
                Text("Cloud storage is full. New receipt photos stay on this iPhone; save older ones as a ZIP and remove them from the cloud to make room.")
            } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.tula(.footnote))
        } else if let until = usage.blockedUntil, until > .now {
            Label("Daily upload limit reached. Receipt photos upload again tomorrow.", systemImage: "clock")
                .font(.tula(.footnote))
        } else if usage.fraction >= Self.warnAt {
            Label {
                Text("Cloud storage is almost full. Save older receipts as a ZIP and remove them from the cloud to make room.")
            } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.tula(.footnote))
        }
    }

    private var deleteTitle: String {
        guard let result else { return "" }
        return removalDate == nil ? "Delete these \(result.cloudIDs.count) receipts from the cloud too?" : "Saved \(result.saved) receipts"
    }

    private func deleteMessage(_ r: ReceiptZipResult) -> String {
        if let removalDate {
            return "Your cloud copies will be removed on \(removalDate.formatted(date: .abbreviated, time: .omitted))." + missingText(r)
        }
        var text = "Saved \(r.saved) receipts to Files › Tula › Receipts. They'll stay on this iPhone and in your ZIP. Your other devices keep receipts they've already opened."
        if let usage = receipts.usage, usage.fraction >= Self.warnAt {
            text += " Frees \(Self.size(r.cloudBytes)) of \(Self.size(usage.capBytes))."
        }
        return text + missingText(r)
    }

    private func missingText(_ r: ReceiptZipResult) -> String {
        guard !r.missing.isEmpty else { return "" }
        let names = r.missing.prefix(3).joined(separator: ", ")
        return "\n\n\(r.missing.count) couldn't be downloaded and aren't in the ZIP: \(names)\(r.missing.count > 3 ? "…" : "")"
    }

    private func save(year: Int?) {
        message = nil
        savedFolderShown = false
        job.start(year: year, container: context.container)
    }

    private func deleteCloudCopies(_ r: ReceiptZipResult) {
        result = nil
        busy = "Removing cloud copies…"
        Task {
            defer { busy = nil }
            do {
                try await receipts.deleteFromCloud(r.cloudIDs)
                message = "Removed \(r.cloudIDs.count) receipts from the cloud. They stay on this iPhone and in your ZIP."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
    }
}
