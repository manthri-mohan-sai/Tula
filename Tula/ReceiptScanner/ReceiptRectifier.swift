//
//  ReceiptRectifier.swift
//  Tula
//
//  Turns a photo and a page outline into the flat, cropped scan.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Looks the user can give a scan. Applied after perspective correction.
nonisolated enum ReceiptScanFilter: String, CaseIterable, Identifiable, Sendable {
    case original
    case enhanced
    case grayscale
    case blackAndWhite

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Original"
        case .enhanced: "Enhanced"
        case .grayscale: "Grayscale"
        case .blackAndWhite: "B&W"
        }
    }

    func apply(to image: CIImage) -> CIImage {
        switch self {
        case .original:
            image
        case .enhanced:
            Self.documentEnhanced(image)
        case .grayscale:
            image.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0,
                kCIInputContrastKey: Self.grayscaleContrast,
            ])
        case .blackAndWhite:
            // Deliberately not a hard threshold: thermal print fades, and
            // binarising it deletes the faint digits. Flattening the paper
            // first, then a steep contrast curve, keeps them.
            Self.documentEnhanced(image).applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0,
                kCIInputContrastKey: Self.blackAndWhiteContrast,
            ])
        }
    }

    /// Apple's document enhancer: evens out shadows and whitens the paper.
    private static func documentEnhanced(_ image: CIImage) -> CIImage {
        let filter = CIFilter.documentEnhancer()
        filter.inputImage = image
        filter.amount = enhancerAmount
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    private static let enhancerAmount: Float = 1
    private static let grayscaleContrast = 1.05
    private static let blackAndWhiteContrast = 1.5
}

nonisolated enum ReceiptRectifier {
    /// Longest side of a captured photo, in pixels. A 12 MP still is far
    /// more than a receipt needs and three of them would not fit in memory
    /// comfortably alongside their rendered scans.
    static let maxPixelDimension: CGFloat = 2400

    private static let context = CIContext()

    /// Upright pixels (orientation baked in) capped at `maxPixelDimension`,
    /// so detection, cropping and the crop editor all share one coordinate
    /// space and none of them has to read orientation metadata.
    static func normalized(_ image: UIImage) -> UIImage {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let longestSide = max(pixelSize.width, pixelSize.height)
        guard longestSide > 0 else { return image }
        let scale = min(1, maxPixelDimension / longestSide)
        let size = CGSize(width: (pixelSize.width * scale).rounded(), height: (pixelSize.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// The page inside `quad`, flattened to a rectangle and filtered.
    /// `image` must be upright (see `normalized`). Nil only if Core Image
    /// could not render.
    static func rectify(_ image: UIImage, quad: DocumentQuad, filter: ReceiptScanFilter) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let source = CIImage(cgImage: cgImage)
        let page = quad == .full ? source : perspectiveCorrected(source, quad: quad)
        guard let page else { return nil }
        let output = filter.apply(to: page)
        guard let rendered = context.createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: rendered)
    }

    private static func perspectiveCorrected(_ source: CIImage, quad: DocumentQuad) -> CIImage? {
        let extent = source.extent
        // Core Image's origin is bottom-left; the quad's is top-left.
        func pixelPoint(_ normalized: CGPoint) -> CGPoint {
            CGPoint(x: normalized.x * extent.width, y: (1 - normalized.y) * extent.height)
        }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = source
        filter.topLeft = pixelPoint(quad.topLeft)
        filter.topRight = pixelPoint(quad.topRight)
        filter.bottomRight = pixelPoint(quad.bottomRight)
        filter.bottomLeft = pixelPoint(quad.bottomLeft)
        return filter.outputImage
    }
}
