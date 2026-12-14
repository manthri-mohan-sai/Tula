import Testing
import UIKit
@testable import Tula

@Suite("Receipt pages and duplicate fingerprints")
struct ReceiptPagesTests {
    private func image(_ color: UIColor, stripe: UIColor? = nil, size: CGSize = CGSize(width: 300, height: 600)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if let stripe {
                stripe.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
            }
        }
    }

    @Test("stitching stacks pages at one width")
    func stitch() throws {
        let pages = [image(.white), image(.gray, size: CGSize(width: 600, height: 600))]
        let stitched = try #require(ReceiptPages.stitch(pages))
        #expect(stitched.size.width == 600)
        #expect(stitched.size.height == CGFloat(1200 + 600))
        #expect(ReceiptPages.stitch([]) == nil)
    }

    @Test("the same receipt matches, a different one doesn't")
    func fingerprints() throws {
        let a = try #require(ReceiptFingerprint.hash(image(.white, stripe: .black)))
        let again = try #require(ReceiptFingerprint.hash(image(.white, stripe: .black, size: CGSize(width: 330, height: 660))))
        let other = try #require(ReceiptFingerprint.hash(image(.black, stripe: .white)))
        #expect(ReceiptFingerprint.distance(a, again) <= ReceiptFingerprintStore.matchThreshold)
        #expect(ReceiptFingerprint.distance(a, other) > ReceiptFingerprintStore.matchThreshold)

        let defaults = try #require(UserDefaults(suiteName: "ReceiptPagesTests"))
        defaults.removePersistentDomain(forName: "ReceiptPagesTests")
        let id = UUID()
        ReceiptFingerprintStore.record(a, expenseID: id, defaults: defaults)
        #expect(ReceiptFingerprintStore.matches(for: again, defaults: defaults) == [id])
        #expect(ReceiptFingerprintStore.matches(for: other, defaults: defaults).isEmpty)
    }
}
