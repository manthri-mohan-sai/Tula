import Foundation
import Testing
@testable import Tula

@Suite("Export manifest")
struct ExportManifestTests {

    private let exportedAt = TestCalendar.day(2026, 12, 11)

    @Test("lists README, records, CSV, server data and every receipt")
    func fullManifest() {
        let first = UUID()
        let second = UUID()
        let manifest = ExportManifest.make(
            includesRecords: true,
            receipts: [
                .init(id: first, date: TestCalendar.day(2026, 11, 2)),
                .init(id: second, date: TestCalendar.day(2026, 12, 1)),
            ],
            sharedReceiptFiles: ["share-1.jpg"],
            includesServerData: true,
            tulaID: "AB12-CD34",
            exportedAt: exportedAt
        )

        #expect(manifest.files.first == ExportManifest.readmeFile)
        #expect(manifest.files.contains(ExportManifest.recordsFile))
        #expect(manifest.files.contains(ExportManifest.csvFile))
        #expect(manifest.files.contains(ExportManifest.accountFile))
        #expect(manifest.files.contains("receipts/shared/share-1.jpg"))
        #expect(manifest.receiptFiles.count == 2)
        #expect(Set(manifest.files).count == manifest.files.count)
        #expect(manifest.readme.contains("AB12-CD34"))
        #expect(manifest.readme.contains("3 receipt image(s)"))
    }

    @Test("without a server account the README says so and account.json is absent")
    func offlineManifest() {
        let manifest = ExportManifest.make(
            includesRecords: false, receipts: [], sharedReceiptFiles: [],
            includesServerData: false, tulaID: nil, exportedAt: exportedAt
        )
        #expect(!manifest.files.contains(ExportManifest.accountFile))
        #expect(!manifest.files.contains(ExportManifest.recordsFile))
        #expect(manifest.files.contains(ExportManifest.csvFile))
        #expect(manifest.readme.contains("No server data"))
    }

    @Test("receipt names are dated, short and filesystem-safe")
    func receiptNames() throws {
        let id = try #require(UUID(uuidString: "1A2B3C4D-0000-0000-0000-000000000000"))
        let name = ExportManifest.receiptFileName(id: id, date: TestCalendar.day(2026, 3, 9))
        #expect(name == "receipts/2026-03-09_1A2B3C4D.jpg")
    }
}
