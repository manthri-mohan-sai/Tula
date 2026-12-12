//
//  ReceiptPages.swift
//  Tula
//
//  Multi-page receipts (stitched for storage and on-device OCR, sent as
//  separate pages to Tula AI) and duplicate-scan detection by image
//  fingerprint.
//

import UIKit
import Vision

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

// MARK: - More than one receipt in a photo

/// On-device check, run before anything is uploaded: does this photo hold
/// more than one receipt? Tula AI reads one receipt per scan, so a photo of
/// several mixes their amounts. Deliberately conservative (a false alarm
/// costs a tap, a miss costs a wrong expense), and run per page so the
/// pages of one long invoice never count as several receipts.
nonisolated enum ReceiptCountCheck {
    /// Lines that close a bill. Plain "total" is left out: sub-totals and
    /// "total qty" appear on single receipts all the time.
    private static let closingLine = try! NSRegularExpression(
        pattern: #"\b(grand\s*total|net\s*(amount|payable|total)|total\s*(amount|payable|due)|amount\s*(payable|due|paid)|bill\s*amount)\b"#,
        options: [.caseInsensitive]
    )
    private static let totalWord = try! NSRegularExpression(pattern: #"\b(total|amount|payable)\b"#, options: [.caseInsensitive])

    /// Normalised (0...1) box of a recognised line, Vision coordinates.
    struct Line: Equatable, Sendable {
        var text: String
        var box: CGRect
    }

    /// Runs Vision off the main thread. Any page that looks like several
    /// receipts makes the whole scan count as several.
    static func looksLikeSeveral(_ pages: [UIImage]) async -> Bool {
        let images = pages.compactMap(\.cgImage)
        return await Task.detached(priority: .userInitiated) {
            images.contains { decide(lines: recognizeLines($0), rectangles: detectRectangles($0)) }
        }.value
    }

    /// Pure decision, unit-tested.
    static func decide(lines: [Line], rectangles: [CGRect]) -> Bool {
        // Two closing lines side by side: receipts laid next to each other.
        let closing = lines.filter { matches(closingLine, $0.text) }
        for (i, a) in closing.enumerated() {
            for b in closing[(i + 1)...] where abs(a.box.midX - b.box.midX) > 0.3 {
                return true
            }
        }
        // Two separate paper outlines, each with its own total.
        let large = rectangles.filter { $0.width * $0.height >= 0.08 }
        let withTotals = large.filter { rect in
            lines.contains { rect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) && matches(totalWord, $0.text) }
        }
        for (i, a) in withTotals.enumerated() {
            for b in withTotals[(i + 1)...] {
                let overlap = a.intersection(b)
                let smaller = min(a.width * a.height, b.width * b.height)
                if overlap.isNull || overlap.width * overlap.height < 0.1 * smaller { return true }
            }
        }
        return false
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // Vision's perform is synchronous; results are read after it returns
    // (no completion handler, so nothing can resume twice).
    private static func recognizeLines(_ cgImage: CGImage) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cgImage).perform([request])
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { Line(text: $0.string, box: observation.boundingBox) }
        }
    }

    private static func detectRectangles(_ cgImage: CGImage) -> [CGRect] {
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 6
        request.minimumSize = 0.2
        request.minimumConfidence = 0.6
        request.minimumAspectRatio = 0.15
        request.quadratureTolerance = 30
        try? VNImageRequestHandler(cgImage: cgImage).perform([request])
        return (request.results ?? []).map(\.boundingBox)
    }
}
