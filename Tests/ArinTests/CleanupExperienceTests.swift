import XCTest
import SwiftUI
@testable import Arin

final class CleanupExperienceTests: XCTestCase {
    func testPartialComparisonUsesLowerBound() {
        let receipt = CleanupReceipt(sample: false, stopped: false, count: 1, selected: 10, eligible: 10,
                                     daily: nil, previous: 2_000_000_000, lowerBound: true)
        XCTAssertTrue(receipt.comparison.contains("en az 2 GB"))
    }

    func testCustomNameRejectsPathAndExistingNames() {
        let original = "Arin.dmg"
        for bad in ["", ".", "..", "../a", "a:b", "x\n", "a/", "ARIN.dmg", " x", String(repeating: "ü", count: 128)] {
            XCTAssertFalse(RestoreDraft.valid(bad, original: original))
        }
        XCTAssertTrue(RestoreDraft.valid("Arın 2.dmg", original: original))
    }

    func testRestoreChoicesAndScope() {
        let items = Array(ScanSample.items.prefix(4))
        var draft = RestoreDraft(choice: .rename, name: "OrnekTarayici", applyAll: true)
        XCTAssertNil(draft.candidate(for: items[0], all: items))
        draft.name = "Yeni"
        draft.advance(items)
        XCTAssertEqual(draft.index, 1)
        XCTAssertEqual(draft.targets.first?.lastPathComponent, "Yeni")
        draft.choice = .skip
        draft.advance(items)
        draft.applyAll = true
        draft.advance(items)
        XCTAssertEqual(draft.targets.count, 3)
        XCTAssertEqual(draft.targets.last?.lastPathComponent, "Tasarim-Araci 2.dmg")
        XCTAssertEqual(draft.targets.last?.deletingLastPathComponent().path, items[3].location.deletingLastPathComponent().path)
    }

    @MainActor func testDemoSkipsAreNeverRestorable() async {
        let flow = CleanupPresentation()
        flow.demo = CleanupDemo(items: Array(ScanSample.items.prefix(4)), ticks: 160)
        XCTAssertEqual(flow.simulatedSkips.count, 1)
        XCTAssertEqual(flow.simulatedMoves.count, 3)
        XCTAssertFalse(flow.simulatedMoves.contains { $0.category == .developer })
    }

    @MainActor func testProtectionKeepsItemOutOfNextScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Tool.dmg")
        try Data([1,2,3]).write(to: file)
        let scan = Inspection()
        for pass in 0..<3 {
            scan.start(ScanRequest(roots: [folder]), sample: false)
            for _ in 0..<200 where scan.report == nil { try await Task.sleep(for: .milliseconds(10)) }
            let report = try XCTUnwrap(scan.report)
            if pass == 1 {
                XCTAssertTrue(report.items.isEmpty)
                scan.removeProtection(try XCTUnwrap(scan.protectedPaths.first), example: false)
            } else {
                let item = try XCTUnwrap(report.items.first)
                XCTAssertTrue(scan.canSelect(item))
                scan.toggle(item)
                scan.protect(item)
                XCTAssertFalse(scan.canSelect(item))
                XCTAssertTrue(scan.selected.isEmpty)
            }
        }
        XCTAssertEqual(try Data(contentsOf: file), Data([1,2,3]))
    }

    @MainActor func testReceiptFormatsAndUnknownGain() async throws {
        let receipt = CleanupReceipt(sample: false, stopped: false, count: 1, selected: 120, eligible: 120, daily: nil, previous: nil)
        XCTAssertEqual(receipt.metrics.last?.1, "Ölçülmedi")
        let card = ReceiptCard(receipt: receipt, golden: true, bee: true)
        XCTAssertNotNil(NSImage(data: try card.data(pdf: false)))
        let pdf = try card.data(pdf: true)
        XCTAssertEqual(CGDataProvider(data: pdf as CFData).flatMap { CGPDFDocument($0) }?.numberOfPages, 1)
    }
}
