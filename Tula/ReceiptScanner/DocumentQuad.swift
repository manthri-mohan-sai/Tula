//
//  DocumentQuad.swift
//  Tula
//
//  Geometry of a detected page. Pure value types, no camera or Vision, so
//  the stability and mapping rules are unit-tested without a device.
//

import CoreGraphics

/// Four corners of a page, normalised 0...1 with a **top-left** origin
/// (SwiftUI/UIKit space). Vision's bottom-left origin is converted once, at
/// the detector, so nothing downstream has to remember which way is up.
nonisolated struct DocumentQuad: Equatable, Sendable {
    enum Corner: CaseIterable, Sendable {
        case topLeft, topRight, bottomRight, bottomLeft
    }

    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomRight: CGPoint
    var bottomLeft: CGPoint

    /// The whole image: what a scan falls back to when no page was found,
    /// so the user still gets their photo and can crop it by hand.
    static let full = DocumentQuad(
        topLeft: CGPoint(x: 0, y: 0),
        topRight: CGPoint(x: 1, y: 0),
        bottomRight: CGPoint(x: 1, y: 1),
        bottomLeft: CGPoint(x: 0, y: 1)
    )

    /// Clockwise from top-left.
    var corners: [CGPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    subscript(corner: Corner) -> CGPoint {
        get {
            switch corner {
            case .topLeft: topLeft
            case .topRight: topRight
            case .bottomRight: bottomRight
            case .bottomLeft: bottomLeft
            }
        }
        set {
            switch corner {
            case .topLeft: topLeft = newValue
            case .topRight: topRight = newValue
            case .bottomRight: bottomRight = newValue
            case .bottomLeft: bottomLeft = newValue
            }
        }
    }

    /// Share of the frame the page covers (shoelace formula).
    var area: CGFloat {
        let points = corners
        var doubled: CGFloat = 0
        for index in points.indices {
            let next = points[(index + 1) % points.count]
            doubled += points[index].x * next.y - next.x * points[index].y
        }
        return abs(doubled) / 2
    }

    /// False for bow-ties and folded-over shapes, which perspective
    /// correction would turn into garbage.
    var isConvex: Bool {
        let points = corners
        var sign: CGFloat = 0
        for index in points.indices {
            let a = points[index]
            let b = points[(index + 1) % points.count]
            let c = points[(index + 2) % points.count]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            guard abs(cross) > Self.collinearityEpsilon else { return false }
            if sign == 0 {
                sign = cross
            } else if (cross > 0) != (sign > 0) {
                return false
            }
        }
        return true
    }

    /// Largest distance any one corner has moved relative to `other`.
    func maxCornerDistance(to other: DocumentQuad) -> CGFloat {
        zip(corners, other.corners)
            .map { hypot($0.x - $1.x, $0.y - $1.y) }
            .max() ?? 0
    }

    /// Moves every corner `weight` of the way towards `target`
    /// (0 keeps this quad, 1 returns the target).
    func interpolated(toward target: DocumentQuad, weight: CGFloat) -> DocumentQuad {
        func blend(_ from: CGPoint, _ to: CGPoint) -> CGPoint {
            CGPoint(x: from.x + (to.x - from.x) * weight, y: from.y + (to.y - from.y) * weight)
        }
        return DocumentQuad(
            topLeft: blend(topLeft, target.topLeft),
            topRight: blend(topRight, target.topRight),
            bottomRight: blend(bottomRight, target.bottomRight),
            bottomLeft: blend(bottomLeft, target.bottomLeft)
        )
    }

    /// The candidate outline that best matches this one, relabelled so its
    /// corners line up with ours, or nil if none is within `tolerance`.
    ///
    /// Candidates come from an edge detector that names corners relative
    /// to the rectangle's own rotation, so "top left" there need not be
    /// top left here; every rotation of the labels is tried.
    func closestMatch(among candidates: [DocumentQuad], tolerance: CGFloat) -> DocumentQuad? {
        candidates
            .flatMap(\.cornerRotations)
            .filter(\.isConvex)
            .map { (quad: $0, distance: maxCornerDistance(to: $0)) }
            .filter { $0.distance <= tolerance }
            .min { $0.distance < $1.distance }?
            .quad
    }

    /// The same outline with its corner labels rotated 0, 1, 2 and 3 steps.
    private var cornerRotations: [DocumentQuad] {
        let points = corners
        return points.indices.map { shift in
            DocumentQuad(
                topLeft: points[shift % 4],
                topRight: points[(shift + 1) % 4],
                bottomRight: points[(shift + 2) % 4],
                bottomLeft: points[(shift + 3) % 4]
            )
        }
    }

    private static let collinearityEpsilon: CGFloat = 1e-6
}

/// Where content of one size lands inside a container of another, for
/// aspect-fill (camera preview) and aspect-fit (crop editor).
///
/// Normalised corners can't be multiplied by the view size directly: a
/// 4:3 camera frame filling a 19.5:9 screen is cropped at the sides, so
/// the outline would sit off the paper.
nonisolated struct ContentMapping: Equatable, Sendable {
    enum Mode: Sendable { case fill, fit }

    /// The content's frame in container coordinates. Extends past the
    /// container for `.fill`, sits inside it for `.fit`.
    let contentRect: CGRect

    init(contentSize: CGSize, containerSize: CGSize, mode: Mode) {
        guard contentSize.width > 0, contentSize.height > 0 else {
            contentRect = CGRect(origin: .zero, size: containerSize)
            return
        }
        let widthScale = containerSize.width / contentSize.width
        let heightScale = containerSize.height / contentSize.height
        let scale = mode == .fill ? max(widthScale, heightScale) : min(widthScale, heightScale)
        let size = CGSize(width: contentSize.width * scale, height: contentSize.height * scale)
        contentRect = CGRect(
            x: (containerSize.width - size.width) / 2,
            y: (containerSize.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }

    func containerPoint(for normalized: CGPoint) -> CGPoint {
        CGPoint(
            x: contentRect.minX + normalized.x * contentRect.width,
            y: contentRect.minY + normalized.y * contentRect.height
        )
    }

    /// Inverse of `containerPoint(for:)`, clamped to the content.
    func normalizedPoint(for containerPoint: CGPoint) -> CGPoint {
        guard contentRect.width > 0, contentRect.height > 0 else { return .zero }
        return CGPoint(
            x: min(max((containerPoint.x - contentRect.minX) / contentRect.width, 0), 1),
            y: min(max((containerPoint.y - contentRect.minY) / contentRect.height, 0), 1)
        )
    }

    func containerPoints(for quad: DocumentQuad) -> [CGPoint] {
        quad.corners.map(containerPoint(for:))
    }
}
