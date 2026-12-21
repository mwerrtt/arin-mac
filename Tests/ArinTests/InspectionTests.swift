import XCTest
@testable import Arin

final class InspectionTests: XCTestCase {
    @MainActor
    private func waitForReport(_ scan: Inspection) async throws -> ScanReport {
        for _ in 0..<250 {
            if let report = scan.report { return report }
            try await Task.sleep(for: .milliseconds(25))
        }
        return try XCTUnwrap(scan.report)
    }

    @MainActor
    func testSampleReviewAndProtection() async throws {
        let scan = Inspection()
        scan.start(ScanRequest(roots: []), sample: true)
        let report = try await waitForReport(scan)
        XCTAssertEqual(report.completion, .completed)
        XCTAssertEqual(scan.selected.count, 2)
        XCTAssertEqual(scan.bytes, 10_400_000_000)
        let protected = try XCTUnwrap(report.items.first { $0.risk == .protected })
        scan.toggle(protected)
        XCTAssertFalse(scan.selected.contains(protected.id))
        scan.reset()
        XCTAssertTrue(scan.choices.isEmpty)
    }

    @MainActor
    func testActualFolderIsReadOnlyAndUnknownCacheNotPreselected() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = folder.appending(path: "Library/Caches/testapp/test.bin")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let data = Data(repeating: 1, count: 4096)
        try data.write(to: url)
        let scan = Inspection()
        scan.start(ScanRequest(roots: [folder]), sample: false)
        let report = try await waitForReport(scan)
        XCTAssertEqual(report.completion, .completed)
        XCTAssertTrue(scan.selected.isEmpty)
        scan.toggle(try XCTUnwrap(report.items.first))
        XCTAssertEqual(scan.bytes, 4096)
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    @MainActor
    func testKnownCacheIsSuggested() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = folder.appending(path: "Library/Caches/Homebrew/file.bin")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(count: 512).write(to: url)
        let scan = Inspection()
        scan.start(ScanRequest(roots: [folder]), sample: false)
        _ = try await waitForReport(scan)
        XCTAssertEqual(scan.bytes, 512)
    }

    @MainActor
    func testPauseAndCancel() async throws {
        let scan = Inspection()
        scan.start(ScanRequest(roots: []), sample: true)
        scan.togglePause()
        for _ in 0..<80 {
            if scan.paused { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(scan.paused)
        scan.stop()
        let report = try await waitForReport(scan)
        XCTAssertEqual(report.completion, .cancelled)
        XCTAssertTrue(scan.selected.isEmpty)
    }
}
