import CoreGraphics
import Testing
@testable import Tula

@Suite("Scanner page geometry")
struct DocumentQuadTests {
    private let page = DocumentQuad(
        topLeft: CGPoint(x: 0.2, y: 0.1),
        topRight: CGPoint(x: 0.8, y: 0.1),
        bottomRight: CGPoint(x: 0.8, y: 0.9),
        bottomLeft: CGPoint(x: 0.2, y: 0.9)
    )

    @Test("area is the share of the frame the page covers")
    func area() {
        #expect(abs(page.area - 0.48) < 1e-9)
        #expect(abs(DocumentQuad.full.area - 1) < 1e-9)
    }

    @Test("a tilted page is convex, a bow-tie and a flat line are not")
    func convexity() {
        var tilted = page
        tilted.topRight = CGPoint(x: 0.75, y: 0.2)
        #expect(tilted.isConvex)

        var bowTie = page
        bowTie.topRight = page.bottomRight
        bowTie.bottomRight = page.topRight
        #expect(!bowTie.isConvex)

        var flat = page
        flat.bottomRight = CGPoint(x: 0.8, y: 0.1)
        flat.bottomLeft = CGPoint(x: 0.5, y: 0.1)
        #expect(!flat.isConvex)
    }

    @Test("corner distance reports the corner that moved most")
    func cornerDistance() {
        var moved = page
        moved.topLeft.x += 0.03
        moved.bottomRight.y -= 0.04
        #expect(abs(page.maxCornerDistance(to: moved) - 0.04) < 1e-9)
    }

    @Test("interpolation moves corners part of the way")
    func interpolation() {
        let halfway = page.interpolated(toward: .full, weight: 0.5)
        #expect(abs(halfway.topLeft.x - 0.1) < 1e-9)
        #expect(abs(halfway.bottomRight.y - 0.95) < 1e-9)
        #expect(page.interpolated(toward: .full, weight: 0) == page)
    }

    @Test("corners can be read and replaced by name")
    func cornerSubscript() {
        var edited = page
        edited[.bottomLeft] = CGPoint(x: 0.25, y: 0.85)
        #expect(edited.bottomLeft == CGPoint(x: 0.25, y: 0.85))
        #expect(edited[.topLeft] == page.topLeft)
    }

    @Test("refinement takes the nearby candidate, relabelled, and ignores others")
    func closestMatch() throws {
        // The same page found by the edge detector, 1% off and with its
        // corner labels rotated by one step.
        let edges = DocumentQuad(
            topLeft: CGPoint(x: 0.81, y: 0.1),
            topRight: CGPoint(x: 0.8, y: 0.91),
            bottomRight: CGPoint(x: 0.21, y: 0.9),
            bottomLeft: CGPoint(x: 0.2, y: 0.11)
        )
        let innerTable = DocumentQuad(
            topLeft: CGPoint(x: 0.3, y: 0.3),
            topRight: CGPoint(x: 0.7, y: 0.3),
            bottomRight: CGPoint(x: 0.7, y: 0.6),
            bottomLeft: CGPoint(x: 0.3, y: 0.6)
        )
        let match = try #require(page.closestMatch(among: [innerTable, edges], tolerance: 0.03))
        #expect(match.topLeft == CGPoint(x: 0.2, y: 0.11))
        #expect(match.topRight == CGPoint(x: 0.81, y: 0.1))
        #expect(match.bottomRight == CGPoint(x: 0.8, y: 0.91))
        #expect(page.closestMatch(among: [innerTable], tolerance: 0.03) == nil)
        #expect(page.closestMatch(among: [], tolerance: 0.03) == nil)
    }

    @Test("a 4:3 frame filling a tall screen is cropped at the sides")
    func fillMapping() {
        let mapping = ContentMapping(
            contentSize: CGSize(width: 1080, height: 1440),
            containerSize: CGSize(width: 390, height: 844),
            mode: .fill
        )
        #expect(abs(mapping.contentRect.height - 844) < 1e-6)
        #expect(abs(mapping.contentRect.width - 633) < 1e-6)
        #expect(abs(mapping.contentRect.minX + 121.5) < 1e-6)
        // The frame's centre stays at the screen's centre.
        let centre = mapping.containerPoint(for: CGPoint(x: 0.5, y: 0.5))
        #expect(abs(centre.x - 195) < 1e-6 && abs(centre.y - 422) < 1e-6)
    }

    @Test("fit mapping letterboxes and round-trips points")
    func fitMapping() {
        let mapping = ContentMapping(
            contentSize: CGSize(width: 1000, height: 2000),
            containerSize: CGSize(width: 400, height: 400),
            mode: .fit
        )
        #expect(mapping.contentRect == CGRect(x: 100, y: 0, width: 200, height: 400))
        let point = mapping.containerPoint(for: CGPoint(x: 0.25, y: 0.75))
        #expect(point == CGPoint(x: 150, y: 300))
        #expect(mapping.normalizedPoint(for: point) == CGPoint(x: 0.25, y: 0.75))
        // Touches in the letterbox clamp to the image edge.
        #expect(mapping.normalizedPoint(for: CGPoint(x: 20, y: 500)) == CGPoint(x: 0, y: 1))
    }
}
