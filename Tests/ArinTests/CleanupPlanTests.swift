import XCTest
@testable import Arin

/// Scans a synthetic tree, changes it, then checks that planning and the dry run
/// catch every change. Only a temporary folder is used, and nothing is moved.
final class CleanupPlanTests: XCTestCase {
    private var root: URL!
    private let threshold: Int64 = 5_000

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "ArinCleanupTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try write("Library/Caches/Homebrew/downloads/a.tar.gz", 1_500)        // cache, low
        try FileManager.default.createDirectory(at: url("Library/Caches/Homebrew/empty"),
                                                withIntermediateDirectories: true)
        try write("Library/Caches/com.example.video/v.cache", 3_000)          // cache, review
        try write("Downloads/Tool.dmg", 2_500)                                // installer
        try write("Downloads/Other.pkg", 700)                                 // installer
        try write("Projects/web/package.json", 20)
        try write("Projects/web/node_modules/x.js", 1_200)                    // developer
        try write("VMs/Box.utm/disk", 6_000)                                  // protected
        try write("big.bin", 8_000)                                           // large file
    }

    override func tearDownWithError() throws {
        for path in ["big.bin", "Downloads"] { _ = chflags(url(path).path, 0) }
        for path in ["Downloads", "Library/Caches/Homebrew", "Library/Caches/Homebrew/empty",
                     "Library/Caches/Homebrew/downloads", "Library/Caches/com.example.video"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url(path).path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    private func url(_ path: String) -> URL { root.appending(path: path, directoryHint: .notDirectory) }

    private func write(_ path: String, _ size: Int) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: file)
    }

    private func request(excluded: [URL] = []) -> ScanRequest {
        ScanRequest(roots: [root], excluded: excluded, largeFileThreshold: threshold, discoverProjects: true)
    }

    private func scan() async -> ScanReport {
        await FileScanEngine().start(request()).report
    }

    private func item(_ name: String, in report: ScanReport) throws -> ScanItem {
        try XCTUnwrap(report.items.first { $0.location.lastPathComponent == name }, name)
    }

    private func allSelectable(_ report: ScanReport) -> Set<ScanItem.ID> {
        Set(ScanReport.countable(report.items).map(\.id))
    }

    private func plan(_ report: ScanReport, _ selection: Set<ScanItem.ID>,
                      excluded: [URL] = []) async throws -> CleanupPlan {
        try await CleanupPlanner(request: request(excluded: excluded)).plan(report, selection: selection)
    }

    private func reasons(_ plan: CleanupPlan) -> [String: CleanupSkipReason] {
        Dictionary(plan.skipped.map { ($0.location?.lastPathComponent ?? $0.itemID.rawValue, $0.reason) },
                   uniquingKeysWith: { a, _ in a })
    }

    /// Relative path, size and modification date of everything under `root`.
    private func snapshot() throws -> [String: String] {
        var result: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        for case let item as URL in FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)! {
            let values = try item.resourceValues(forKeys: Set(keys))
            result[item.path.replacingOccurrences(of: root.path, with: "")] =
                "\(values.fileSize ?? -1) \(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return result
    }

    // MARK: Plan

    func testUnchangedSelectionIsPlannedWithEstimateAndNothingChanges() async throws {
        let report = await scan()
        let before = try snapshot()
        let plan = try await plan(report, allSelectable(report))

        XCTAssertEqual(plan.scanSessionID, report.sessionID)
        XCTAssertEqual(plan.entries.count, 6)
        XCTAssertTrue(plan.skipped.isEmpty, "\(plan.skipped)")
        XCTAssertEqual(plan.estimate.count, 6)
        XCTAssertEqual(plan.estimate.logicalSize, 1_500 + 3_000 + 2_500 + 700 + 1_200 + 8_000)
        XCTAssertEqual(plan.estimate.allocatedSize, plan.entries.reduce(0) { $0 + $1.item.allocatedSize })
        XCTAssertFalse(plan.entries.contains { $0.item.risk == .protected })
        XCTAssertEqual(try snapshot(), before, "Planning must not change any file")
    }

    func testIncompleteScanCannotBePlanned() async throws {
        let report = await scan()
        for completion in [ScanReport.Completion.cancelled, .failed] {
            let partial = ScanReport(sessionID: report.sessionID, items: report.items, issues: [],
                                     completion: completion, elapsed: .zero)
            do {
                _ = try await plan(partial, allSelectable(partial))
                XCTFail("A \(completion) scan must not be planned")
            } catch {
                XCTAssertEqual(error as? CleanupError, .incompleteScan(completion))
            }
        }
    }

    func testSelectionChecks() async throws {
        let report = await scan()
        let vm = try item("Box.utm", in: report)
        let cache = try item("com.example.video", in: report)
        // A file inside a selected folder, listed separately.
        let inner = ScanItem(id: .init("test:inner"), location: url("Library/Caches/com.example.video/v.cache"),
                             parentID: nil, category: .largeFile, logicalSize: 3_000, allocatedSize: 3_000,
                             modified: nil, risk: .review, reason: .largeFile)
        let extended = ScanReport(sessionID: report.sessionID, items: report.items + [inner], issues: [],
                                  completion: .completed, elapsed: .zero)

        let plan = try await plan(extended, [vm.id, cache.id, inner.id, .init("test:unknown")])
        let skipped = reasons(plan)
        XCTAssertEqual(skipped["Box.utm"], .notSelectable)
        XCTAssertEqual(skipped["v.cache"], .coveredBySelection)
        XCTAssertEqual(skipped["test:unknown"], .notInReport)
        XCTAssertEqual(plan.entries.map(\.item.location.lastPathComponent), ["com.example.video"])
    }

    func testEmptySelectionGivesEmptyPlan() async throws {
        let plan = try await plan(await scan(), [])
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.estimate, .zero)
    }

    // MARK: Changes after the scan

    func testModifiedFilesAreSkipped() async throws {
        let report = await scan()
        let handle = try FileHandle(forWritingTo: url("Downloads/Tool.dmg"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(count: 10))
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)],
                                              ofItemAtPath: url("Downloads/Other.pkg").path)

        let skipped = reasons(try await plan(report, allSelectable(report)))
        XCTAssertEqual(skipped["Tool.dmg"], .modified)
        XCTAssertEqual(skipped["Other.pkg"], .modified, "Same size, new date")
        XCTAssertNil(skipped["big.bin"])
    }

    func testFolderContentChangeIsSkipped() async throws {
        let report = await scan()
        try write("Library/Caches/Homebrew/downloads/new.tar.gz", 100)
        let skipped = reasons(try await plan(report, allSelectable(report)))
        XCTAssertEqual(skipped["Homebrew"], .modified)
        XCTAssertNil(skipped["com.example.video"])
    }

    func testMissingReplacedAndRetypedItemsAreSkipped() async throws {
        let report = await scan()
        try FileManager.default.removeItem(at: url("Downloads/Tool.dmg"))
        try FileManager.default.removeItem(at: url("Downloads/Other.pkg"))
        try write("Downloads/Other.pkg", 700)
        try FileManager.default.removeItem(at: url("big.bin"))
        try FileManager.default.createSymbolicLink(at: url("big.bin"), withDestinationURL: url("VMs/Box.utm/disk"))

        let skipped = reasons(try await plan(report, allSelectable(report)))
        XCTAssertEqual(skipped["Tool.dmg"], .missing)
        XCTAssertEqual(skipped["Other.pkg"], .identityChanged)
        XCTAssertEqual(skipped["big.bin"], .typeChanged)
    }

    func testProtectionAddedAfterScanIsHonoured() async throws {
        let report = await scan()
        try write("Library/Caches/Homebrew/repo/.git/HEAD", 10)
        let skipped = reasons(try await plan(report, allSelectable(report),
                                             excluded: [url("Downloads"), url("Library/Caches/com.example.video")]))
        XCTAssertEqual(skipped["Tool.dmg"], .nowExcluded, "Excluded parent folder")
        XCTAssertEqual(skipped["Other.pkg"], .nowExcluded)
        XCTAssertEqual(skipped["com.example.video"], .nowExcluded)
        XCTAssertEqual(skipped["Homebrew"], .containsProtectedContent)
        XCTAssertNil(skipped["big.bin"])
    }

    func testExcludedSubfolderMakesFolderUnsafe() async throws {
        let report = await scan()
        let skipped = reasons(try await plan(report, allSelectable(report),
                                             excluded: [url("Library/Caches/Homebrew/downloads")]))
        XCTAssertEqual(skipped["Homebrew"], .containsProtectedContent)
    }

    func testRuleNoLongerMatching() async throws {
        let report = await scan()
        try FileManager.default.removeItem(at: url("Projects/web/package.json"))
        let skipped = reasons(try await plan(report, allSelectable(report)))
        XCTAssertEqual(skipped["node_modules"], .noLongerCandidate)
    }

    // MARK: Permissions

    func testReadOnlyFolderIsSkipped() async throws {
        let report = await scan()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: url("Downloads").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555],
                                              ofItemAtPath: url("Library/Caches/Homebrew").path)
        let skipped = reasons(try await plan(report, allSelectable(report)))
        XCTAssertEqual(skipped["Tool.dmg"], .permissionDenied, "Parent folder is not writable")
        XCTAssertEqual(skipped["Homebrew"], .permissionDenied, "A folder that moves must be writable itself")
    }

    func testLockedItemsAreSkipped() async throws {
        let report = await scan()
        XCTAssertEqual(chflags(url("big.bin").path, UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual(chflags(url("Downloads").path, UInt32(UF_IMMUTABLE)), 0)
        let skipped = reasons(try await plan(report, allSelectable(report)))
        XCTAssertEqual(skipped["big.bin"], .locked)
        XCTAssertEqual(skipped["Tool.dmg"], .locked, "Locked parent folder")
    }

    // MARK: Unreadable content (regression)

    func testUnreadableFolderInsideCandidateIsSkipped() async throws {
        let report = await scan()
        // An empty folder becomes unreadable: the size stays the same, so a silent
        // skip would approve the candidate.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url("Library/Caches/Homebrew/empty").path)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url("Library/Caches/com.example.video").path)
        let plan = try await plan(report, allSelectable(report))
        let skipped = reasons(plan)
        XCTAssertEqual(skipped["Homebrew"], .permissionDenied)
        XCTAssertEqual(skipped["com.example.video"], .permissionDenied, "The candidate itself is unreadable")
        XCTAssertFalse(plan.entries.contains { $0.item.category == .cache })
    }

    func testFolderBecomingUnreadableBeforeRunIsSkipped() async throws {
        let report = await scan()
        let plan = try await plan(report, allSelectable(report))
        XCTAssertTrue(plan.entries.contains { $0.item.location.lastPathComponent == "Homebrew" })
        try FileManager.default.setAttributes([.posixPermissions: 0],
                                              ofItemAtPath: url("Library/Caches/Homebrew/downloads").path)
        let result = await CleanupRunner(request: request()).run(plan)
        XCTAssertEqual(result.skipped.map(\.reason), [.permissionDenied])
        XCTAssertEqual(result.skipped.first?.location?.lastPathComponent, "Homebrew")
    }

    // MARK: Same-size changes before the action

    /// Rewrites a file with different bytes of the same length and sets its
    /// modification time back to the exact nanosecond.
    private func rewriteKeepingDate(_ path: String, _ change: () throws -> Void) throws {
        let target = url(path)
        guard case let .success(before) = ScanEntry.read(target) else { return XCTFail(path) }
        try change()
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(before.modifiedStamp / 1_000_000_000),
                              tv_nsec: Int(before.modifiedStamp % 1_000_000_000))]
        XCTAssertEqual(utimensat(AT_FDCWD, target.path, &times, AT_SYMLINK_NOFOLLOW), 0)
        guard case let .success(after) = ScanEntry.read(target) else { return XCTFail(path) }
        XCTAssertEqual(after.modifiedStamp, before.modifiedStamp, "Date restored exactly")
        XCTAssertEqual(after.logicalSize, before.logicalSize, "Same size")
    }

    func testSameSizeChangesAreCaughtBeforeTheAction() async throws {
        let report = await scan()
        let plan = try await plan(report, allSelectable(report))
        XCTAssertEqual(plan.entries.count, 6)

        try rewriteKeepingDate("big.bin") {
            try Data(repeating: 7, count: 8_000).write(to: url("big.bin"))
        }
        try rewriteKeepingDate("Library/Caches/Homebrew/downloads/a.tar.gz") {
            let handle = try FileHandle(forWritingTo: url("Library/Caches/Homebrew/downloads/a.tar.gz"))
            try handle.write(contentsOf: Data(repeating: 9, count: 10))
            try handle.close()
        }
        // A rename inside a folder: same total size, folder date restored.
        try rewriteKeepingDate("Library/Caches/com.example.video") {
            try FileManager.default.moveItem(at: url("Library/Caches/com.example.video/v.cache"),
                                             to: url("Library/Caches/com.example.video/w.cache"))
        }

        let result = await CleanupRunner(request: request()).run(plan)
        let skipped = Dictionary(result.skipped.map { ($0.location?.lastPathComponent ?? "", $0.reason) },
                                 uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(skipped, ["big.bin": .modified, "Homebrew": .modified, "com.example.video": .modified])
        XCTAssertEqual(result.outcomes.filter { $0.status == .wouldMoveToTrash }.count, 3)
    }

    func testFingerprintIsStableWhenNothingChanges() async throws {
        let report = await scan()
        let first = try await plan(report, allSelectable(report))
        let second = try await plan(report, allSelectable(report))
        XCTAssertEqual(first.entries.map(\.fingerprint), second.entries.map(\.fingerprint))
        let result = await CleanupRunner(request: request()).run(first)
        XCTAssertTrue(result.skipped.isEmpty, "\(result.skipped)")
    }

    // MARK: Dry run

    func testDryRunChecksAgainAndChangesNothing() async throws {
        let report = await scan()
        let plan = try await plan(report, allSelectable(report))
        XCTAssertEqual(plan.entries.count, 6)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)],
                                              ofItemAtPath: url("big.bin").path)
        let before = try snapshot()

        let result = await CleanupRunner(request: request()).run(plan, mode: .dryRun)
        XCTAssertEqual(try snapshot(), before, "A dry run must not change any file")
        XCTAssertEqual(result.planID, plan.id)
        XCTAssertEqual(result.mode, .dryRun)
        XCTAssertEqual(result.outcomes.map(\.id), plan.entries.map(\.id))
        XCTAssertEqual(result.skipped.map(\.reason), [.modified])
        XCTAssertEqual(result.skipped.first?.location?.lastPathComponent, "big.bin")
        XCTAssertEqual(result.outcomes.filter { $0.status == .wouldMoveToTrash }.count, 5)
        XCTAssertEqual(result.estimate.logicalSize, plan.estimate.logicalSize - 8_000)
    }

    func testCancelledDryRunMarksRemainingEntries() async throws {
        let report = await scan()
        let plan = try await plan(report, allSelectable(report))
        let runner = CleanupRunner(request: request())
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await runner.run(plan)
        }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.outcomes.count, plan.entries.count)
        XCTAssertTrue(result.outcomes.allSatisfy { $0.status == .skipped(.cancelled) })
        XCTAssertEqual(result.estimate, .zero)
    }

    func testSampleDataCannotBeCleaned() async throws {
        let report = await SampleScanEngine(stepDelay: .zero).start(ScanRequest(roots: [])).report
        let plan = try await CleanupPlanner(request: ScanRequest(roots: []))
            .plan(report, selection: allSelectable(report))
        XCTAssertTrue(plan.isEmpty, "Sample paths do not exist on disk")
        XCTAssertTrue(plan.skipped.allSatisfy { $0.reason == .missing })
    }
}
