import XCTest
@testable import Arin

final class CleanupPresentationTests: XCTestCase {
    private func report(_ completion: ScanReport.Completion = .completed) -> ScanReport {
        ScanReport(sessionID: UUID(), items: ScanSample.items, issues: [], completion: completion, elapsed: .zero)
    }

    @MainActor func testExpertConsentAndProtection() async {
        let flow = CleanupPresentation()
        let sample = report()
        await flow.prepare(report: sample, request: ScanRequest(roots: []),
                           selection: Set(sample.items.map(\.id)), sample: true)
        XCTAssertNil(flow.plan)
        XCTAssertEqual(flow.estimatedBytes, 26_000_000_000)
        XCTAssertEqual(flow.entries.count, 4)
        XCTAssertTrue(flow.ready(expert: false))
        XCTAssertFalse(flow.ready(expert: true))
        for entry in flow.entries where entry.risk == .review { flow.approved.insert(entry.id) }
        XCTAssertTrue(flow.ready(expert: true))
    }

    @MainActor func testPartialReportCannotRun() async {
        let flow = CleanupPresentation()
        await flow.prepare(report: report(.cancelled), request: ScanRequest(roots: []),
                           selection: [ScanSample.items[0].id], sample: true)
        XCTAssertEqual(flow.stage, .failed)
        XCTAssertFalse(flow.ready(expert: false))
    }

    func testPartialDemoAndConflict() {
        var demo = CleanupDemo(items: Array(ScanSample.items.prefix(2)), ticks: 133)
        XCTAssertEqual(demo.completed.count, 1)
        XCTAssertTrue(demo.restoreTargets(conflict: .skip).isEmpty)
        XCTAssertEqual(demo.restoreTargets(conflict: .keepBoth).first?.lastPathComponent, "OrnekVideo (2)")
        demo.ticks = 160
        XCTAssertEqual(demo.restoreTargets(conflict: .skip), [ScanSample.items[1].location])
    }

    @MainActor func testStoppedDemoDoesNotAdvance() async {
        let flow = CleanupPresentation()
        flow.stage = .stopping
        await flow.animateDemo()
        XCTAssertEqual(flow.demo.ticks, 0)
        XCTAssertEqual(flow.stage, .stopping)
    }

    @MainActor func testRealRehearsalKeepsBothSetsOfSkips() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Tool.dmg")
        try Data([1,2,3]).write(to: file)
        let request = ScanRequest(roots: [folder])
        let scan = await FileScanEngine().start(request).report
        let item = try XCTUnwrap(scan.items.first)
        let flow = CleanupPresentation()
        await flow.prepare(report: scan, request: request, selection: [item.id, .init("unknown")], sample: false)
        XCTAssertEqual(flow.entries.count, 1)
        try Data([4,5,6,7]).write(to: file)
        flow.stage = .running
        await flow.rehearse(request: request)
        XCTAssertEqual(flow.stage, .summary)
        XCTAssertEqual(flow.result?.estimate.count, 0)
        XCTAssertEqual(flow.skipped.map(\.reason), [.notInReport, .modified])
        XCTAssertEqual(try Data(contentsOf: file), Data([4,5,6,7]))
    }
}
