//
//  DocumentDetector.swift
//  Tula
//
//  Finds the page outline in a camera frame or a still.
//

import CoreVideo
import OSLog
import Vision

/// Vision document segmentation, reduced to "a usable quad or nothing".
///
/// Segmentation looks for paper rather than four straight edges, so it
/// copes with a crumpled receipt or a thumb over one edge, which rectangle
/// detection does not.
nonisolated struct DocumentDetector: Sendable {
    /// Below this Vision is guessing; drawing those outlines makes the
    /// scanner look like it locks onto tables and keyboards.
    var minimumConfidence: VNConfidence = 0.5

    func detect(in pixelBuffer: CVPixelBuffer) -> DocumentQuad? {
        detect(using: VNImageRequestHandler(cvPixelBuffer: pixelBuffer, options: [:]))
    }

    /// For the captured still, where a few extra milliseconds are free:
    /// segmentation decides *which* shape is the page, then edge-based
    /// rectangle detection, which places corners more exactly, is used
    /// for *where* its corners are. The edge result only counts when it
    /// agrees with the segmentation; alone it happily picks a table or a
    /// logo box.
    ///
    /// `cgImage` must already be upright: orientation metadata is not read.
    func detectPrecisely(in cgImage: CGImage) -> DocumentQuad? {
        let segmentation = VNDetectDocumentSegmentationRequest()
        let rectangles = VNDetectRectanglesRequest()
        rectangles.maximumObservations = EdgeSearch.maximumCandidates
        rectangles.minimumConfidence = minimumConfidence
        rectangles.minimumSize = EdgeSearch.minimumSize
        rectangles.minimumAspectRatio = EdgeSearch.minimumAspectRatio
        rectangles.quadratureTolerance = EdgeSearch.quadratureTolerance
        guard perform([segmentation, rectangles], on: VNImageRequestHandler(cgImage: cgImage, options: [:])),
              let page = usableQuad(from: segmentation) else { return nil }
        let candidates = (rectangles.results ?? []).map(Self.quad(from:))
        return page.closestMatch(among: candidates, tolerance: EdgeSearch.agreementTolerance) ?? page
    }

    private func detect(using handler: VNImageRequestHandler) -> DocumentQuad? {
        let request = VNDetectDocumentSegmentationRequest()
        guard perform([request], on: handler) else { return nil }
        return usableQuad(from: request)
    }

    // Vision's perform is synchronous; results are read after it returns.
    private func perform(_ requests: [VNRequest], on handler: VNImageRequestHandler) -> Bool {
        do {
            try handler.perform(requests)
            return true
        } catch {
            Self.logger.error("Document detection failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func usableQuad(from request: VNDetectDocumentSegmentationRequest) -> DocumentQuad? {
        guard let observation = request.results?.first, observation.confidence >= minimumConfidence else {
            return nil
        }
        let quad = Self.quad(from: observation)
        return quad.isConvex ? quad : nil
    }

    private static func quad(from observation: VNRectangleObservation) -> DocumentQuad {
        DocumentQuad(
            topLeft: topLeftOrigin(observation.topLeft),
            topRight: topLeftOrigin(observation.topRight),
            bottomRight: topLeftOrigin(observation.bottomRight),
            bottomLeft: topLeftOrigin(observation.bottomLeft)
        )
    }

    private static func topLeftOrigin(_ visionPoint: CGPoint) -> CGPoint {
        CGPoint(x: visionPoint.x, y: 1 - visionPoint.y)
    }

    private enum EdgeSearch {
        static let maximumCandidates = 8
        /// Receipts are long and thin; Vision's default rejects them.
        static let minimumAspectRatio: VNAspectRatio = 0.1
        static let minimumSize: Float = 0.15
        /// Degrees a corner may be off square: paper curls.
        static let quadratureTolerance: VNDegrees = 25
        /// How far (share of the image) an edge rectangle's corners may sit
        /// from the segmentation's and still be the same page.
        static let agreementTolerance: CGFloat = 0.03
    }

    private static let logger = Logger(subsystem: "com.app.tula", category: "ReceiptScanner")
}
