//
//  ReceiptPages.swift
//  Tula
//
//  Multi-page receipts (stitched for storage and on-device OCR, sent as
//  separate pages to Tula AI) and duplicate-scan detection by image
//  fingerprint.
//

import UIKit

enum ReceiptPages {
    static let maxPages = 3

    /// Pages stacked top to bottom at a common width, so one stored image
    /// holds the whole invoice and on-device OCR reads it in order.
    static func stitch(_ pages: [UIImage], maxWidth: CGFloat = 1600) -> UIImage? {
        let pages = Array(pages.prefix(maxPages))
        guard let first = pages.first else { return nil }
        guard pages.count > 1 else { return first }
        let width = min(maxWidth, pages.map(\.size.width).max() ?? first.size.width)
        let scaled = pages.map { page -> CGSize in
            let scale = width / max(page.size.width, 1)
            return CGSize(width: width, height: page.size.height * scale)
        }
        let size = CGSize(width: width, height: scaled.reduce(0) { $0 + $1.height })
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            var y: CGFloat = 0
            for (page, pageSize) in zip(pages, scaled) {
                page.draw(in: CGRect(origin: CGPoint(x: 0, y: y), size: pageSize))
                y += pageSize.height
            }
        }
    }
}

/// 64-bit difference hash: robust to re-encoding, small crops and lighting,
/// so the same receipt photographed or picked twice matches.
nonisolated enum ReceiptFingerprint {
    static func hash(_ image: UIImage) -> UInt64? {
        let width = 9, height = 8
        guard let cgImage = image.cgImage,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
              ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)
        var hash: UInt64 = 0
        for row in 0..<height {
            for column in 0..<(width - 1) {
                hash <<= 1
                if pixels[row * width + column] > pixels[row * width + column + 1] { hash |= 1 }
            }
        }
        return hash
    }

    static func distance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }
}

/// Fingerprints of receipts already saved with an expense, newest first.
/// Device-local; holds no image or amount data.
nonisolated enum ReceiptFingerprintStore {
    private static let key = "receiptFingerprints.v1"
    private static let capacity = 500
    /// Bits that may differ for two photos of the same receipt.
    static let matchThreshold = 6

    private struct Entry: Codable {
        let hash: UInt64
        let expenseID: UUID
    }

    private static func load(_ defaults: UserDefaults) -> [Entry] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    static func record(_ hash: UInt64, expenseID: UUID, defaults: UserDefaults = .standard) {
        var entries = load(defaults).filter { $0.expenseID != expenseID }
        entries.insert(Entry(hash: hash, expenseID: expenseID), at: 0)
        if let data = try? JSONEncoder().encode(Array(entries.prefix(capacity))) {
            defaults.set(data, forKey: key)
        }
    }

    /// Expense ids whose receipt looks like `hash`, closest first.
    static func matches(for hash: UInt64, defaults: UserDefaults = .standard) -> [UUID] {
        load(defaults)
            .map { ($0.expenseID, ReceiptFingerprint.distance($0.hash, hash)) }
            .filter { $0.1 <= matchThreshold }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }
}
