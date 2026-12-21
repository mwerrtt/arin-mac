import XCTest
@testable import Arin

final class ScanModelTests: XCTestCase {
    private func item(_ id: String, parent: String? = nil, _ category: ScanCategory = .cache,
                      size: Int64 = 100, risk: ScanRisk = .low) -> ScanItem {
        ScanItem(id: .init(id), location: URL(fileURLWithPath: "/tmp/ornek/\(id)"),
                 parentID: parent.map(ScanItem.ID.init), category: category, logicalSize: size,
                 allocatedSize: size + 4, modified: nil, risk: risk, reason: .regenerableCache)
    }

    func testSampleTotalsMatchTheResultsDesign() {
        let report = ScanReport(sessionID: UUID(), items: ScanSample.items, issues: ScanSample.issues,
                                completion: .completed, elapsed: .zero)
        XCTAssertEqual(report.total.logicalSize, 26_000_000_000)
        XCTAssertEqual(report.total.count, 4)
        XCTAssertEqual(report.recommended.logicalSize, 10_400_000_000)
        XCTAssertEqual(report.recommended.count, 2)
        XCTAssertEqual(Volume.format(report.total.logicalSize), "26 GB")
        XCTAssertEqual(Volume.format(report.recommended.logicalSize), "10,4 GB")
        XCTAssertEqual(report.totals[.cache]?.logicalSize, 10_400_000_000)
        XCTAssertEqual(report.totals[.developer]?.logicalSize, 12_400_000_000)
        XCTAssertEqual(report.totals[.installer]?.logicalSize, 3_200_000_000)
        XCTAssertNil(report.totals[.other], "Protected items stay out of totals")
        XCTAssertTrue(report.items.contains { $0.risk == .protected }, "but are still listed")
        XCTAssertEqual(report.issues.map(\.kind), [.permissionDenied])
    }

    func testSampleDataHasNoRealPaths() {
        for item in ScanSample.items {
            XCTAssertTrue(item.location.path.hasPrefix("/Users/ornek/"), item.location.path)
        }
    }

    func testSameIdentityIsCountedOnce() {
        // Hard links and overlapping roots resolve to the same identity.
        let report = ScanReport(sessionID: UUID(), items: [item("a"), item("a"), item("b")],
                                issues: [], completion: .completed, elapsed: .zero)
        XCTAssertEqual(report.items.count, 2)
        XCTAssertEqual(report.total.logicalSize, 200)
        XCTAssertEqual(report.total.allocatedSize, 208)
    }

    func testChildrenOfListedItemsAreNotCountedTwice() {
        let report = ScanReport(sessionID: UUID(),
                                items: [item("parent", size: 1_000), item("child", parent: "parent", size: 400),
                                        item("orphan", parent: "unlisted", size: 50)],
                                issues: [], completion: .completed, elapsed: .zero)
        XCTAssertEqual(report.total.logicalSize, 1_050)
        XCTAssertEqual(report.items.count, 3, "The hierarchy is still reported")
    }

    func testProtectionCoversChildren() {
        let report = ScanReport(sessionID: UUID(),
                                items: [item("vm", .other, size: 9_000, risk: .protected),
                                        item("inside", parent: "vm", size: 300)],
                                issues: [], completion: .completed, elapsed: .zero)
        XCTAssertEqual(report.total, .zero)
        XCTAssertEqual(report.recommended, .zero)
    }

    func testSelfReferenceDoesNotHideAnItem() {
        let report = ScanReport(sessionID: UUID(), items: [item("loop", parent: "loop")],
                                issues: [], completion: .completed, elapsed: .zero)
        XCTAssertEqual(report.total.count, 1)
    }

    func testReviewItemsAreNeverRecommended() {
        let report = ScanReport(sessionID: UUID(), items: [item("r", risk: .review)],
                                issues: [], completion: .completed, elapsed: .zero)
        XCTAssertEqual(report.total.count, 1)
        XCTAssertEqual(report.recommended, .zero)
    }

    func testNoPercentageWithoutKnownTotal() {
        XCTAssertNil(ScanProgress(processedItems: 40, elapsed: .seconds(2), totalItems: nil).fractionCompleted)
        XCTAssertNil(ScanProgress(processedItems: 0, elapsed: .zero, totalItems: 0).fractionCompleted)
        XCTAssertEqual(ScanProgress(processedItems: 3, elapsed: .zero, totalItems: 4).fractionCompleted, 0.75)
    }

    func testRequestCategoryFilter() {
        XCTAssertTrue(ScanRequest(roots: []).includes(.developer))
        let request = ScanRequest(roots: [], categories: [.cache])
        XCTAssertTrue(request.includes(.cache))
        XCTAssertFalse(request.includes(.developer))
    }
}
