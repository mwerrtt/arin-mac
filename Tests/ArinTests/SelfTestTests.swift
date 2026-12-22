import XCTest
@testable import Arin

/// Checks the self-tests: they pass on a sound app, notice a faulty one, and leave
/// nothing behind. Only a temporary folder is used.
final class SelfTestTests: XCTestCase {
    private var base: URL!

    /// Rewrites every report of the real scanner, like a scanner with a fault.
    private struct FaultyScanner: ScanEngine {
        let real: any ScanEngine
        var change: @Sendable (ScanReport) -> ScanReport

        func start(_ request: ScanRequest) -> ScanSession {
            let real = real, change = change
            return ScanSession(request: request) { run in
                for item in change(await real.start(request).report).items { await run.record(item) }
            }
        }
    }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "ArinSelfTestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        try FileManager.default.removeItem(at: base)
    }

    private func contents(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
    }

    private func failures(_ report: SelfTestReport) -> [String] {
        report.failed.map { "\($0.id): \($0.outcome)" }
    }

    // MARK: A sound app

    func testEveryCheckPassesAndLeavesNothingBehind() async throws {
        let canary = base.appending(path: "user-file.dmg")
        try Data(count: 9_000).write(to: canary)
        let before = try ScanEntry.read(canary).get()

        let session = LocalSelfTestEngine(base: base).start()
        var started: [SelfTestID] = [], finished: [SelfTestID] = [], last: SelfTestReport?
        for await event in session.events {
            switch event {
            case let .started(checks): XCTAssertEqual(checks, SelfTestID.allCases)
            case let .checkStarted(id): started.append(id)
            case let .checkFinished(result): finished.append(result.id)
            case let .finished(report): last = report
            }
        }
        let report = try XCTUnwrap(last)
        XCTAssertEqual(failures(report), [])
        XCTAssertTrue(report.allPassed)
        XCTAssertTrue(report.cleanedUp)
        XCTAssertEqual(started, SelfTestID.allCases)
        XCTAssertEqual(finished, SelfTestID.allCases)
        XCTAssertEqual(try contents(base), ["user-file.dmg"])
        XCTAssertEqual(try ScanEntry.read(canary).get().changedStamp, before.changedStamp)
    }

    /// The signed app's temporary folder is inside ~/Library/Containers, which the
    /// scan rules leave alone.
    func testChecksWorkInsideAnAppContainer() async throws {
        let container = base.appending(path: "Library/Containers/org.example/Data/tmp")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let report = await LocalSelfTestEngine(base: container).start().report
        XCTAssertEqual(failures(report), [])
        XCTAssertTrue(report.allPassed && report.cleanedUp)
        XCTAssertEqual(try contents(container), [])
    }

    func testOnlyRequestedChecksRunInOrder() async {
        let report = await LocalSelfTestEngine(base: base).start([.mapFillsCapacity, .scanIgnoresLinks]).report
        XCTAssertEqual(report.results.map(\.id), [.scanIgnoresLinks, .mapFillsCapacity])
        XCTAssertTrue(report.allPassed)
        let empty = await LocalSelfTestEngine(base: base).start([]).report
        XCTAssertFalse(empty.allPassed, "Nothing checked is not a pass")
    }

    // MARK: A faulty app

    private func failed(_ change: @escaping @Sendable (ScanReport) -> ScanReport) async throws -> Set<SelfTestID> {
        let engine = LocalSelfTestEngine(base: base, scanner: {
            FaultyScanner(real: FileScanEngine(didList: $1, volumes: $0), change: change)
        })
        let report = await engine.start().report
        XCTAssertFalse(report.allPassed)
        XCTAssertTrue(report.cleanedUp)
        XCTAssertEqual(try contents(base), [])
        for result in report.failed {
            guard case let .failed(failure) = result.outcome else { continue }
            XCTAssertEqual(failure.reason, .unexpectedResult)
            XCTAssertFalse(failure.detail.contains("/"))
        }
        return Set(report.failed.map(\.id))
    }

    private static func report(_ report: ScanReport, _ items: [ScanItem]) -> ScanReport {
        ScanReport(sessionID: report.sessionID, items: items, issues: [], completion: report.completion, elapsed: .zero)
    }

    func testScannerThatFindsNothingIsNoticed() async throws {
        let found = try await failed { Self.report($0, []) }
        XCTAssertTrue(found.isSuperset(of: [.scanFindsCandidates, .scanProtectsItems, .dryRunChangesNothing,
                                            .planSkipsChangedItems, .runSkipsLateChanges, .cleanupSkipsUnverifiedDisk]))
        XCTAssertTrue(found.isDisjoint(with: SelfTestID.allCases.filter { $0.area == .history || $0.area == .diskMap }))
    }

    func testScannerThatIgnoresProtectionIsNoticed() async throws {
        let found = try await failed { report in
            Self.report(report, report.items.map {
                ScanItem(id: $0.id, location: $0.location, parentID: nil, category: $0.category,
                         logicalSize: $0.logicalSize, allocatedSize: $0.allocatedSize, modified: $0.modified,
                         risk: .low, reason: $0.reason)
            })
        }
        XCTAssertTrue(found.isSuperset(of: [.scanFindsCandidates, .scanProtectsItems]))
    }

    func testScannerThatInventsADiskIsNoticed() async throws {
        let found = try await failed { report in
            Self.report(report, report.items.map { item in
                var item = item
                if item.volume == .unavailable { item.volume = .identified("invented") }
                return item
            })
        }
        XCTAssertEqual(found, [.cleanupSkipsUnverifiedDisk])
    }

    func testScannerThatTouchesFilesIsNoticed() async throws {
        let found = try await failed { report in
            for item in report.items where item.category == .cache {
                try? Data(count: 1).write(to: item.location.appending(path: "left-behind"))
            }
            return report
        }
        XCTAssertTrue(found.contains(.dryRunChangesNothing))
    }

    // MARK: Problems and cancelling

    func testUnusableTemporaryFolderIsReportedAsSuch() async throws {
        let missing = base.appending(path: "missing")
        let report = await LocalSelfTestEngine(base: missing).start().report
        XCTAssertEqual(report.failed.count, SelfTestID.allCases.count)
        for result in report.failed {
            guard case let .failed(failure) = result.outcome else { continue }
            XCTAssertEqual(failure.reason, .workspaceUnavailable)
            XCTAssertFalse(failure.detail.contains("missing"), "An error text may hold a path")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testCancelReportsTheRestAsCancelled() async {
        let session = SampleSelfTestEngine(stepDelay: .milliseconds(20)).start()
        var finished = 0
        for await event in session.events {
            guard case .checkFinished = event else { continue }
            finished += 1
            if finished == 2 { session.cancel() }
        }
        let report = await session.report
        XCTAssertEqual(report.results.count, SelfTestID.allCases.count)
        XCTAssertTrue(report.isCancelled)
        XCTAssertFalse(report.allPassed)
        XCTAssertTrue(report.failed.isEmpty, "A stopped check is not a failed one")
        XCTAssertEqual(report.results[0].outcome, .passed)
        XCTAssertEqual(report.results.last?.outcome, .cancelled)
    }

    func testCancelledRealRunCleansUp() async throws {
        let session = LocalSelfTestEngine(base: base).start()
        session.cancel()
        let report = await session.report
        XCTAssertTrue(report.failed.isEmpty)
        XCTAssertTrue(report.cleanedUp)
        XCTAssertEqual(try contents(base), [])
    }

    func testSampleShowsChosenFailures() async {
        let report = await SampleSelfTestEngine(stepDelay: .zero, failing: [.historyHoldsNoNames]).start().report
        XCTAssertEqual(report.failed.map(\.id), [.historyHoldsNoNames])
    }

    // MARK: Workspace

    func testWorkspaceStaysInItsFolder() throws {
        let files = try SelfTestWorkspace(in: base)
        for path in ["../x", "a/../../x", "/tmp/x", ""] {
            XCTAssertThrowsError(try files.write(path, 1), path)
        }
        XCTAssertEqual(try contents(base).count, 1)
        XCTAssertTrue(files.remove())
    }

    func testRemovingFollowsNoLinkAndRefusesAnotherFolder() throws {
        let outside = base.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 1).write(to: outside.appending(path: "keep"))

        let linked = try SelfTestWorkspace(in: base)
        try FileManager.default.createSymbolicLink(at: linked.url("link"), withDestinationURL: outside)
        XCTAssertTrue(linked.remove())
        XCTAssertEqual(try contents(outside), ["keep"])

        // Something else took the folder's name in the meantime.
        let replaced = try SelfTestWorkspace(in: base)
        try FileManager.default.moveItem(at: replaced.root, to: base.appending(path: "moved"))
        try FileManager.default.createDirectory(at: replaced.root, withIntermediateDirectories: true)
        try Data(count: 1).write(to: replaced.root.appending(path: "keep"))
        XCTAssertFalse(replaced.remove())
        XCTAssertEqual(try contents(replaced.root), ["keep"])
    }
}
