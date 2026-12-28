//
//  RenewalAttachments.swift
//  Tula
//
//  Warranty cards, invoices and policy PDFs kept with a renewal. Plain files,
//  no SwiftData model: renewal-attachments/<renewalID>/ in the app group.
//  They go into backups but not into cloud sync (the sync contract has no
//  place for them yet).
//

import QuickLookThumbnailing
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum RenewalAttachments {
    static let maxCount = 5
    static let maxPDFBytes = 15 * 1024 * 1024

    struct File: Identifiable, Hashable {
        let url: URL
        var id: URL { url }
        var isPDF: Bool { url.pathExtension.lowercased() == "pdf" }
        /// The name without the ordering prefix.
        var name: String {
            let file = url.lastPathComponent
            guard let cut = file.firstIndex(of: "_") else { return file }
            return String(file[file.index(after: cut)...])
        }
    }

    enum AddError: LocalizedError {
        case tooMany, tooLarge, unreadable, noStorage

        var errorDescription: String? {
            switch self {
            case .tooMany: "A renewal can keep up to \(RenewalAttachments.maxCount) files."
            case .tooLarge: "That PDF is over 15 MB. Try a smaller copy of it."
            case .unreadable: "Tula couldn't read that file."
            case .noStorage: "Tula couldn't save the file on this iPhone."
            }
        }
    }

    static var rootURL: URL? {
        SharedStorage.sharedContainerURL?.appending(path: "renewal-attachments", directoryHint: .isDirectory)
    }

    static func folder(_ id: UUID) -> URL? {
        rootURL?.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    static func files(for id: UUID) -> [File] {
        guard let dir = folder(id),
              let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles) else { return [] }
        return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.map(File.init)
    }

    static func count(for id: UUID) -> Int { files(for: id).count }

    @discardableResult
    static func addImage(_ image: UIImage, to id: UUID) throws -> File {
        guard let data = ReceiptStorage.compress(image) else { throw AddError.unreadable }
        return try write(data, named: "Photo.jpg", to: id)
    }

    /// From the Files app, which hands over security-scoped URLs.
    @discardableResult
    static func addFile(at source: URL, to id: UUID) throws -> File {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let type = UTType(filenameExtension: source.pathExtension)
        if type?.conforms(to: .pdf) == true {
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard size <= maxPDFBytes else { throw AddError.tooLarge }
            guard let data = try? Data(contentsOf: source), !data.isEmpty else { throw AddError.unreadable }
            return try write(data, named: source.lastPathComponent, to: id)
        }
        guard let data = try? Data(contentsOf: source), let image = UIImage(data: data) else { throw AddError.unreadable }
        return try addImage(image, to: id)
    }

    static func remove(_ file: File) {
        try? FileManager.default.removeItem(at: file.url)
        RenewalAttachmentRevision.shared.bump()
    }

    static func removeAll(for id: UUID) {
        guard let dir = folder(id) else { return }
        try? FileManager.default.removeItem(at: dir)
        RenewalAttachmentRevision.shared.bump()
    }

    static func removeEverything() {
        guard let root = rootURL else { return }
        try? FileManager.default.removeItem(at: root)
        RenewalAttachmentRevision.shared.bump()
    }

    /// Folders whose renewal is gone: deleted on another device, or a new renewal that was never saved.
    static func pruneOrphans(context: ModelContext) {
        guard let root = rootURL,
              let renewals = try? context.fetch(FetchDescriptor<Renewal>()),
              let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles) else { return }
        let kept = Set(renewals.map(\.id.uuidString))
        for dir in dirs where !kept.contains(dir.lastPathComponent) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private static func write(_ data: Data, named name: String, to id: UUID) throws -> File {
        guard count(for: id) < maxCount else { throw AddError.tooMany }
        guard let dir = folder(id) else { throw AddError.noStorage }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var stamp = Int(Date().timeIntervalSince1970 * 1000)
            var url = dir.appending(path: "\(stamp)_\(safeName(name))")
            while FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
                stamp += 1
                url = dir.appending(path: "\(stamp)_\(safeName(name))")
            }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            RenewalAttachmentRevision.shared.bump()
            return File(url: url)
        } catch {
            throw AddError.noStorage
        }
    }

    private static func safeName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return "File" }
        let ext = (cleaned as NSString).pathExtension
        let base = String((cleaned as NSString).deletingPathExtension.prefix(80))
        return ext.isEmpty ? base : "\(base).\(ext)"
    }

    // MARK: Backups

    static func backupEntries() -> [RenewalAttachmentDTO] {
        guard let root = rootURL,
              let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                      options: .skipsHiddenFiles) else { return [] }
        return dirs.flatMap { dir -> [RenewalAttachmentDTO] in
            guard let id = UUID(uuidString: dir.lastPathComponent) else { return [] }
            return files(for: id).compactMap { file in
                (try? Data(contentsOf: file.url)).map {
                    RenewalAttachmentDTO(renewalID: id, fileName: file.url.lastPathComponent, data: $0)
                }
            }
        }
    }

    /// Restores files for renewals in the backup; a file already here is left as it is.
    static func restore(_ entries: [RenewalAttachmentDTO]) {
        for entry in entries {
            let name = (entry.fileName as NSString).lastPathComponent
            guard !name.isEmpty, !name.hasPrefix("."), name != "..", let dir = folder(entry.renewalID) else { continue }
            let url = dir.appending(path: name)
            guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { continue }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? entry.data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        RenewalAttachmentRevision.shared.bump()
    }

    /// Off the main actor: the generator calls back on its own queue.
    nonisolated static func thumbnail(for url: URL, side: CGFloat, scale: CGFloat) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale,
                                                   representationTypes: .all)
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                continuation.resume(returning: representation?.uiImage)
            }
        }
    }
}

/// Files aren't observed, so views that show counts read this to redraw after a change.
@Observable
final class RenewalAttachmentRevision {
    static let shared = RenewalAttachmentRevision()
    private(set) var value = 0
    func bump() { value += 1 }
}

/// A backup entry. Kept out of `RenewalDTO`, which is also the sync record.
struct RenewalAttachmentDTO: Codable {
    let renewalID: UUID
    let fileName: String
    let data: Data
}

// MARK: - Views

struct RenewalAttachmentTile: View {
    let url: URL
    var badge: String? = nil
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
            } else {
                Image(systemName: url.pathExtension.lowercased() == "pdf" ? "doc.richtext" : "photo")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let badge {
                Text(badge)
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(4)
            }
        }
        .frame(width: 72, height: 72)
        .overlay(RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .task(id: url) {
            image = await RenewalAttachments.thumbnail(for: url, side: 72, scale: displayScale)
        }
    }
}
