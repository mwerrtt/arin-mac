import XCTest
@testable import Arin

/// Cleanup sessions and restore against a synthetic tree. A folder next to the
/// tree stands in for the Trash: the user's real Trash is never touched.
final class CleanupSessionTests: XCTestCase {
    private var root: URL!
    private var trashFolder: URL!
    private let threshold: Int64 = 5_000

    /// Moves into a plain folder, never replacing anything. Can be slowed down or
    /// made to fail for chosen names.
    private struct FolderTrash: TrashService {
        let folder: URL
        var delay: TimeInterval = 0
        var failing: Set<String> = []

        func moveToTrash(_ url: URL) throws -> URL {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            if failing.contains(url.lastPathComponent) { throw CocoaError(.fileWriteNoPermission) }
            for number in 1...99 {
                let target = number == 1 ? folder.appending(path: url.lastPathComponent)
                    : ExclusiveMove.numbered(folder.appending(path: url.lastPathComponent), number, isDirectory: false)
                switch ExclusiveMove.move(url, to: target) {
                case 0: return target
                case EEXIST, ENOTEMPTY: continue
                case let code: throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                }
            }
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private struct Apps: RunningApplications {
        var running: Set<String> = []
        func isRunning(_ bundleIdentifier: String) -> Bool { running.contains(bundleIdentifier) }
    }

    private actor Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ArinSession-\(UUID().uuidString)")
        root = base.appending(path: "tree", directoryHint: .isDirectory)
        trashFolder = base.appending(path: "trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        // Plan order follows discovery order: Downloads, Library…, big.bin last.
        try write("Downloads/Tool.dmg", 2_500)                                    // installer
        try write("Library/Caches/Homebrew/downloads/a.tar.gz", 1_500)            // cache, low
        try write("Library/Caches/com.example.video/v.cache", 3_000)              // cache, owner com.example.video
        try write("Library/Developer/Xcode/DerivedData/Proj/Build/app", 4_000)    // developer, owner Xcode
        try write("big.bin", 8_000)                                               // large file
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    // MARK: Helpers

    private func url(_ path: String) -> URL { root.appending(path: path, directoryHint: .notDirectory) }

    private func write(_ path: String, _ size: Int, byte: UInt8 = 0) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: size).write(to: file)
    }

    private var request: ScanRequest {
        ScanRequest(roots: [root], largeFileThreshold: threshold, discoverProjects: true)
    }

    private func makePlan(apps: Apps = Apps()) async throws -> CleanupPlan {
        let report = await FileScanEngine().start(request).report
        let selection = Set(ScanReport.countable(report.items).map(\.id))
        return try await CleanupPlanner(request: request, apps: apps).plan(report, selection: selection)
    }

    private func session(_ plan: CleanupPlan, mode: CleanupMode = .moveToTrash,
                         trash: FolderTrash? = nil, apps: Apps = Apps()) -> CleanupSession {
        CleanupSession(plan: plan, request: request, mode: mode, apps: apps,
                       trash: trash ?? FolderTrash(folder: trashFolder))
    }

    private func collect(_ session: CleanupSession) async -> [CleanupEvent] {
        var events: [CleanupEvent] = []
        for await event in session.events { events.append(event) }
        return events
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: url(path).path(percentEncoded: false))
    }

    private func name(_ outcome: CleanupOutcome) -> String { outcome.item.location.lastPathComponent }

    private func statuses(_ result: CleanupResult) -> [String: CleanupOutcome.Status] {
        Dictionary(result.outcomes.map { (name($0), $0.status) }, uniquingKeysWith: { a, _ in a })
    }

    /// Rewrites a file with other bytes of the same length and restores its
    /// modification time to the nanosecond.
    private func rewriteKeepingDate(_ path: String, byte: UInt8) throws {
        guard case let .success(before) = ScanEntry.read(url(path)) else { return XCTFail(path) }
        try Data(repeating: byte, count: Int(before.logicalSize)).write(to: url(path))
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(before.modifiedStamp / 1_000_000_000),
                              tv_nsec: Int(before.modifiedStamp % 1_000_000_000))]
        XCTAssertEqual(utimensat(AT_FDCWD, url(path).path, &times, AT_SYMLINK_NOFOLLOW), 0)
    }

    // MARK: Disk identity

    /// Answers for one item by name; everything else is on "disk".
    private final class Disks: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var odd: (name: String, answers: [String?])?
        init(_ name: String? = nil, _ answers: [String?] = []) { odd = name.map { ($0, answers) } }
        func volumeID(of url: URL) -> String? {
            lock.withLock {
                guard let odd, odd.name == url.lastPathComponent else { return "disk" }
                if odd.answers.count > 1 { return self.odd!.answers.removeFirst() }
                return odd.answers[0]
            }
        }
    }

    func testOnlyTheItemWithAnUncertainDiskStaysInPlace() async throws {
        let report = await FileScanEngine(volumes: Disks()).start(request).report
        let plan = try await CleanupPlanner(request: request, volumes: Disks(), apps: Apps())
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        XCTAssertEqual(plan.entries.count, 5)
        // Swapped while its content is measured: the first answer is still right.
        let session = CleanupSession(plan: plan, request: request, mode: .moveToTrash, apps: Apps(),
                                     trash: FolderTrash(folder: trashFolder), volumes: Disks("Tool.dmg", ["disk", "other"]))
        let result = await session.result
        XCTAssertEqual(statuses(result)["Tool.dmg"], .skipped(.volumeIdentityChanged))
        XCTAssertTrue(exists("Downloads/Tool.dmg"))
        XCTAssertEqual(result.trashed.count, 4)
        XCTAssertEqual(result.completion, .completed)
    }

    func testItemWithoutDiskIdentityIsNeverMoved() async throws {
        let report = await FileScanEngine(volumes: Disks()).start(request).report
        let plan = try await CleanupPlanner(request: request, volumes: Disks(), apps: Apps())
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        for answer in [nil, "", " "] as [String?] {
            let session = CleanupSession(plan: plan, request: request, mode: .moveToTrash, apps: Apps(),
                                         trash: FolderTrash(folder: trashFolder), volumes: Disks("big.bin", [answer]))
            let result = await session.result
            XCTAssertEqual(statuses(result)["big.bin"], .skipped(.volumeIdentityUnavailable))
            XCTAssertTrue(exists("big.bin"))
        }
    }

    // MARK: Moving

    func testMoveToTrashMovesEveryEntryAndReportsProgress() async throws {
        let plan = try await makePlan()
        XCTAssertEqual(plan.entries.count, 5)
        let session = session(plan)
        let events = await collect(session)
        let result = await session.result

        XCTAssertEqual(result.completion, .completed)
        XCTAssertEqual(result.trashed.count, 5)
        XCTAssertEqual(result.moved, plan.estimate, "Moved size matches the selection")
        XCTAssertNotNil(result.freeSpaceChange, "Free space change is measured separately")
        for record in result.trashed {
            XCTAssertFalse(FileManager.default.fileExists(atPath: record.original.path(percentEncoded: false)))
            XCTAssertTrue(FileManager.default.fileExists(atPath: record.trashed.path(percentEncoded: false)))
        }

        var started = 0
        var finished: [CleanupProgress] = []
        for event in events {
            switch event {
            case let .itemStarted(progress):
                started += 1
                XCTAssertNotNil(progress.activeItem)
                XCTAssertEqual(progress.completedItems, finished.count)
            case let .itemFinished(_, progress):
                finished.append(progress)
                XCTAssertNil(progress.activeItem)
            default: break
            }
        }
        XCTAssertEqual(started, 5)
        XCTAssertEqual(finished.map(\.completedItems), [1, 2, 3, 4, 5])
        XCTAssertEqual(finished.map(\.processed.logicalSize), finished.map(\.processed.logicalSize).sorted())
        XCTAssertEqual(finished.last?.processed, plan.estimate)
        XCTAssertEqual(finished.last?.total, plan.estimate)
        XCTAssertEqual(finished.last?.totalItems, 5)
        guard case let .finished(last)? = events.last else { return XCTFail("finished must be last") }
        XCTAssertEqual(last.trashed.count, 5)
    }

    func testDryRunSessionChangesNothing() async throws {
        let plan = try await makePlan()
        let result = await session(plan, mode: .dryRun).result
        XCTAssertTrue(result.outcomes.allSatisfy { $0.status == .wouldMoveToTrash })
        XCTAssertNil(result.freeSpaceChange)
        XCTAssertTrue(exists("Downloads/Tool.dmg") && exists("big.bin"))
        let trashed = try FileManager.default.contentsOfDirectory(atPath: trashFolder.path)
        XCTAssertTrue(trashed.isEmpty)
    }

    func testFailedMoveLeavesTheItemInPlace() async throws {
        let plan = try await makePlan()
        let result = await session(plan, trash: FolderTrash(folder: trashFolder, failing: ["Tool.dmg"])).result
        XCTAssertEqual(statuses(result)["Tool.dmg"], .failed(.permissionDenied))
        XCTAssertTrue(exists("Downloads/Tool.dmg"), "Never deleted as a fallback")
        XCTAssertEqual(result.trashed.count, 4)
        XCTAssertEqual(result.failed.count, 1)
    }

    // MARK: Pause, resume, stop

    func testPauseWaitsAndResumeChecksRemainingEntriesAgain() async throws {
        let plan = try await makePlan()
        let session = session(plan, trash: FolderTrash(folder: trashFolder, delay: 0.05))
        var started = 0
        var finished = 0
        var sawPaused = false
        for await event in session.events {
            switch event {
            case .itemStarted: started += 1
            case .itemFinished:
                finished += 1
                if finished == 1 { await session.pause() }
            case .paused:
                sawPaused = true
                // The current entry finishes, then nothing starts while paused.
                try await Task.sleep(for: .milliseconds(250))
                XCTAssertEqual(started, finished + (started > finished ? 1 : 0))
                let startedWhilePaused = started
                try await Task.sleep(for: .milliseconds(200))
                XCTAssertEqual(started, startedWhilePaused)
                // big.bin is last: change it while paused, keeping size and date.
                try rewriteKeepingDate("big.bin", byte: 5)
                await session.resume()
            case .resumed, .stopping, .finished: break
            }
        }
        XCTAssertTrue(sawPaused)
        let result = await session.result
        XCTAssertEqual(result.completion, .completed)
        XCTAssertEqual(statuses(result)["big.bin"], .skipped(.modified), "Checked again after resume")
        XCTAssertTrue(exists("big.bin"))
        XCTAssertEqual(result.trashed.count, 4)
    }

    func testStopWhilePausedCancelsTheRest() async throws {
        let plan = try await makePlan()
        let session = session(plan, trash: FolderTrash(folder: trashFolder, delay: 0.02))
        var kinds: [String] = []
        for await event in session.events {
            switch event {
            case .itemStarted: kinds.append("started")
            case .itemFinished(let outcome, _):
                kinds.append("finished")
                if outcome.id == plan.entries[0].id { await session.pause() }
            case .paused:
                kinds.append("paused")
                await session.stop()
            case .resumed: kinds.append("resumed")
            case .stopping: kinds.append("stopping")
            case .finished: kinds.append("result")
            }
        }
        let result = await session.result
        XCTAssertEqual(result.completion, .stopped)
        XCTAssertTrue(kinds.contains("paused") && kinds.contains("stopping"))
        XCTAssertEqual(kinds.last, "result")
        XCTAssertEqual(result.outcomes.count, 5, "Every entry has an outcome")
        let cancelled = result.outcomes.filter { $0.status == .skipped(.cancelled) }
        XCTAssertGreaterThanOrEqual(cancelled.count, 3)
        XCTAssertEqual(result.trashed.count + cancelled.count, 5)
        XCTAssertTrue(exists("big.bin"), "Cancelled entries stay in place")
    }

    // MARK: Safety checks

    func testOwnerAppRunningIsSkipped() async throws {
        let atPlan = try await makePlan(apps: Apps(running: [CleanupOwners.xcode]))
        XCTAssertEqual(atPlan.skipped.first { $0.location?.lastPathComponent == "Build" }?.reason, .ownerAppRunning)

        let plan = try await makePlan()
        let result = await session(plan, apps: Apps(running: ["com.example.video"])).result
        XCTAssertEqual(statuses(result)["com.example.video"], .skipped(.ownerAppRunning), "Opened after planning")
        XCTAssertTrue(exists("Library/Caches/com.example.video/v.cache"))
    }

    func testSameSizeChangeBetweenScanAndPlanIsCaught() async throws {
        let report = await FileScanEngine().start(request).report
        try rewriteKeepingDate("big.bin", byte: 3)
        let plan = try await CleanupPlanner(request: request, apps: Apps())
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        XCTAssertEqual(plan.skipped.first { $0.location?.lastPathComponent == "big.bin" }?.reason, .modified)
        XCTAssertEqual(plan.entries.count, 4)
    }

    func testScannedItemsCarryFingerprints() async throws {
        let report = await FileScanEngine().start(request).report
        XCTAssertTrue(report.items.allSatisfy { $0.fingerprint != nil })
        XCTAssertTrue(ScanSample.items.allSatisfy { $0.fingerprint == nil })
    }

    // MARK: Restore

    private func moveAll(expecting count: Int? = 5) async throws -> CleanupResult {
        let result = await session(try await makePlan()).result
        if let count { XCTAssertEqual(result.trashed.count, count) }
        return result
    }

    func testRestorePutsEveryItemBack() async throws {
        let result = try await moveAll()
        let asked = Counter()
        let restore = await TrashRestorer().restore(result.trashed) { _ in
            await asked.increment()
            return RestoreDecision(choice: .skip)
        }
        let askedCount = await asked.value
        XCTAssertEqual(askedCount, 0)
        XCTAssertEqual(restore.restored.count, 5)
        for outcome in restore.outcomes {
            XCTAssertEqual(outcome.status, .restored(outcome.record.original))
            guard case let .success(entry) = ScanEntry.read(outcome.record.original) else { return XCTFail() }
            XCTAssertEqual(entry.id, outcome.record.item.id, "Same file is back")
        }
    }

    func testConflictSkipLeavesBothUntouched() async throws {
        let result = try await moveAll()
        try write("Downloads/Tool.dmg", 10, byte: 1)
        let tool = try XCTUnwrap(result.trashed.first { $0.original.lastPathComponent == "Tool.dmg" })
        let restore = await TrashRestorer().restore([tool]) { conflict in
            XCTAssertEqual(conflict.existing, tool.original)
            return RestoreDecision(choice: .skip)
        }
        XCTAssertEqual(restore.outcomes.first?.status, .skipped(.conflictSkipped))
        XCTAssertEqual(try Data(contentsOf: url("Downloads/Tool.dmg")), Data(repeating: 1, count: 10), "Not overwritten")
        XCTAssertTrue(FileManager.default.fileExists(atPath: tool.trashed.path(percentEncoded: false)))
    }

    func testConflictKeepBothUsesAFreeName() async throws {
        let result = try await moveAll()
        try write("Downloads/Tool.dmg", 10, byte: 1)
        try write("Downloads/Tool 2.dmg", 20, byte: 2)
        try FileManager.default.createDirectory(at: url("Library/Caches/Homebrew"), withIntermediateDirectories: true)
        let records = result.trashed.filter { ["Tool.dmg", "Homebrew"].contains($0.original.lastPathComponent) }
        let restore = await TrashRestorer().restore(records) { _ in RestoreDecision(choice: .keepBoth) }
        let names = restore.outcomes.compactMap { outcome -> String? in
            if case let .restoredAsCopy(url) = outcome.status { return url.lastPathComponent }
            return nil
        }
        XCTAssertEqual(Set(names), ["Tool 3.dmg", "Homebrew 2"])
        XCTAssertEqual(try Data(contentsOf: url("Downloads/Tool.dmg")).count, 10)
        XCTAssertEqual(try Data(contentsOf: url("Downloads/Tool 2.dmg")).count, 20)
        XCTAssertEqual(try Data(contentsOf: url("Downloads/Tool 3.dmg")).count, 2_500)
    }

    func testApplyToAllAsksOncePerRestore() async throws {
        let result = try await moveAll()
        try write("Downloads/Tool.dmg", 10)
        try write("big.bin", 10)
        try FileManager.default.createDirectory(at: url("Library/Caches/Homebrew"), withIntermediateDirectories: true)
        let asked = Counter()
        let first = await TrashRestorer().restore(result.trashed) { _ in
            await asked.increment()
            return RestoreDecision(choice: .keepBoth, applyToAll: true)
        }
        let askedFirst = await asked.value
        XCTAssertEqual(askedFirst, 1, "One question for three conflicts")
        XCTAssertEqual(first.restored.count, 5)

        // A new restore asks again: the choice lasted for one restore only.
        // The tree now also holds the restored copies, so the count differs.
        let again = try await moveAll(expecting: nil)
        try write("Downloads/Tool.dmg", 10, byte: 9)
        _ = await TrashRestorer().restore(again.trashed.filter { $0.original.lastPathComponent == "Tool.dmg" }) { _ in
            await asked.increment()
            return RestoreDecision(choice: .skip)
        }
        let askedTotal = await asked.value
        XCTAssertEqual(askedTotal, 2)
    }

    func testRestoreChecksTheTrashAndTheOriginalFolder() async throws {
        let result = try await moveAll()
        let records = Dictionary(result.trashed.map { ($0.original.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        let tool = try XCTUnwrap(records["Tool.dmg"])
        let big = try XCTUnwrap(records["big.bin"])
        let cache = try XCTUnwrap(records["com.example.video"])
        try FileManager.default.removeItem(at: big.trashed)                          // emptied from the Trash
        try FileManager.default.removeItem(at: cache.trashed)
        try Data(count: 3_000).write(to: cache.trashed)                              // something else there now
        try FileManager.default.removeItem(at: url("Downloads"))                     // original folder gone

        let restore = await TrashRestorer().restore([tool, big, cache]) { _ in RestoreDecision(choice: .keepBoth) }
        let status = Dictionary(restore.outcomes.map { ($0.record.original.lastPathComponent, $0.status) },
                                uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(status["Tool.dmg"], .skipped(.originalFolderMissing))
        XCTAssertEqual(status["big.bin"], .skipped(.notInTrash))
        XCTAssertEqual(status["com.example.video"], .skipped(.identityChanged))
        XCTAssertFalse(exists("Downloads"), "The folder is not recreated")
    }

    // MARK: Changes while the user decides

    /// One disk for everything, which a test can swap or take away.
    private final class SwitchableDisk: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var id: String?
        init(_ id: String?) { self.id = id }
        func become(_ new: String?) { lock.withLock { id = new } }
        func volumeID(of url: URL) -> String? { lock.withLock { id } }
    }

    /// Restores Tool.dmg into a taken location and runs `change` before answering "keep both".
    private func restoreTool(choosing choice: RestoreDecision.Choice = .keepBoth,
                             change: @escaping @Sendable (TrashRecord, SwitchableDisk) throws -> Void)
        async throws -> (status: RestoreOutcome.Status, tool: TrashRecord) {
        let result = try await moveAll()
        let tool = try XCTUnwrap(result.trashed.first { $0.original.lastPathComponent == "Tool.dmg" })
        guard case let .identified(id) = tool.item.volume else { throw XCTSkip("no disk identity here") }
        try write("Downloads/Tool.dmg", 10, byte: 1)
        let disk = SwitchableDisk(id)
        let restore = await TrashRestorer(volumes: disk).restore([tool]) { _ in
            do { try change(tool, disk) } catch { XCTFail("\(error)") }
            return RestoreDecision(choice: choice)
        }
        return (try XCTUnwrap(restore.outcomes.first?.status), tool)
    }

    private func isInTrash(_ record: TrashRecord) -> Bool {
        guard case let .success(entry) = ScanEntry.read(record.trashed) else { return false }
        return entry.id == record.item.id
    }

    func testUnchangedAfterTheDecisionIsRestored() async throws {
        let (status, _) = try await restoreTool { _, _ in }
        XCTAssertEqual(status, .restoredAsCopy(url("Downloads/Tool 2.dmg")))
    }

    func testItemReplacedInTheTrashDuringTheDecisionIsLeftAlone() async throws {
        let (status, tool) = try await restoreTool { tool, _ in
            try FileManager.default.moveItem(at: tool.trashed, to: tool.trashed.appendingPathExtension("old"))
            try Data(count: 7).write(to: tool.trashed)
        }
        XCTAssertEqual(status, .skipped(.identityChanged))
        XCTAssertEqual(try Data(contentsOf: tool.trashed).count, 7)
        XCTAssertFalse(exists("Downloads/Tool 2.dmg"))
    }

    func testTrashEmptiedDuringTheDecision() async throws {
        let (status, _) = try await restoreTool { tool, _ in try FileManager.default.removeItem(at: tool.trashed) }
        XCTAssertEqual(status, .skipped(.notInTrash))
    }

    func testFolderReplacedDuringTheDecisionIsNotAccepted() async throws {
        let (status, tool) = try await restoreTool { tool, _ in
            let folder = tool.original.deletingLastPathComponent()
            try FileManager.default.moveItem(at: folder, to: folder.deletingLastPathComponent().appending(path: "Moved"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        XCTAssertEqual(status, .skipped(.originalFolderChanged))
        XCTAssertTrue(isInTrash(tool))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url("Downloads").path), [])
    }

    func testFolderRemovedDuringTheDecision() async throws {
        let (status, tool) = try await restoreTool { tool, _ in
            try FileManager.default.removeItem(at: tool.original.deletingLastPathComponent())
        }
        XCTAssertEqual(status, .skipped(.originalFolderMissing))
        XCTAssertTrue(isInTrash(tool))
        XCTAssertFalse(exists("Downloads"))
    }

    func testDiskChangedDuringTheDecision() async throws {
        let (swapped, tool) = try await restoreTool { _, disk in disk.become("other") }
        XCTAssertEqual(swapped, .skipped(.volumeIdentityChanged))
        XCTAssertTrue(isInTrash(tool))
        XCTAssertFalse(exists("Downloads/Tool 2.dmg"))
    }

    func testDisconnectedDiskIsNotReportedAsAnEmptiedTrash() async throws {
        let (status, _) = try await restoreTool { tool, disk in
            // Without the disk, its paths are gone as well.
            try FileManager.default.removeItem(at: tool.trashed)
            disk.become(nil)
        }
        XCTAssertEqual(status, .skipped(.volumeIdentityUnavailable))
    }

    func testRememberedChoiceIsCheckedForEveryItem() async throws {
        let result = try await moveAll()
        let records = ["Tool.dmg", "big.bin"].compactMap { name in
            result.trashed.first { $0.original.lastPathComponent == name }
        }
        XCTAssertEqual(records.count, 2)
        guard case let .identified(id) = records[0].item.volume else { throw XCTSkip("no disk identity here") }
        try write("Downloads/Tool.dmg", 10)
        try write("big.bin", 10)
        let disk = SwitchableDisk(id), asked = Counter()
        let restore = await TrashRestorer(volumes: disk).restore(records) { _ in
            await asked.increment()
            disk.become("other")
            return RestoreDecision(choice: .keepBoth, applyToAll: true)
        }
        let questions = await asked.value
        XCTAssertEqual(questions, 1)
        XCTAssertEqual(restore.outcomes.map(\.status), [.skipped(.volumeIdentityChanged), .skipped(.volumeIdentityChanged)])
        XCTAssertTrue(records.allSatisfy(isInTrash))
    }

    func testRestoreNeedsAKnownDiskFromTheStart() async throws {
        let result = try await moveAll()
        for (id, reason) in [(nil, .volumeIdentityUnavailable), (" ", .volumeIdentityUnavailable),
                             ("other", .volumeIdentityChanged)] as [(String?, RestoreSkipReason)] {
            let restore = await TrashRestorer(volumes: SwitchableDisk(id)).restore(result.trashed) { _ in
                RestoreDecision(choice: .keepBoth)
            }
            XCTAssertTrue(restore.outcomes.allSatisfy { $0.status == .skipped(reason) })
        }
        XCTAssertTrue(result.trashed.allSatisfy(isInTrash))
    }

    // MARK: Restoring under a chosen name

    /// Answers in turn and keeps the conflicts it was asked about.
    private actor Answers {
        private var next: [RestoreDecision]
        private(set) var conflicts: [RestoreConflict] = []
        init(_ next: [RestoreDecision]) { self.next = next }
        func answer(_ conflict: RestoreConflict) -> RestoreDecision {
            conflicts.append(conflict)
            return next.isEmpty ? RestoreDecision(choice: .skip) : next.removeFirst()
        }
    }

    private func names(in folder: String) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: url(folder).path))
    }

    private func toolInTheWay() async throws -> TrashRecord {
        let result = try await moveAll()
        try write("Downloads/Tool.dmg", 10, byte: 1)
        return try XCTUnwrap(result.trashed.first { $0.original.lastPathComponent == "Tool.dmg" })
    }

    func testRestoreUnderAChosenName() async throws {
        // Characters with a meaning in a URL or a shell are ordinary in a name.
        for name in ["Yeni araç.dmg", "~", "%2e%2e", "a#b?c.dmg", "👩‍🚀.dmg", ".gizli"] {
            let tool = try await toolInTheWay()
            let restore = await TrashRestorer().restore([tool]) { _ in RestoreDecision(choice: .rename(name)) }
            guard case let .restoredAsCopy(place)? = restore.outcomes.first?.status else { return XCTFail(name) }
            XCTAssertEqual(place.lastPathComponent, name)
            guard case let .success(entry) = ScanEntry.read(place) else { return XCTFail(name) }
            XCTAssertEqual(entry.id, tool.item.id, "The same file, under the chosen name")
            XCTAssertEqual(try Data(contentsOf: url("Downloads/Tool.dmg")).count, 10, "Not overwritten")
            XCTAssertEqual(try names(in: "Downloads"), ["Tool.dmg", name])
            try FileManager.default.removeItem(at: root)
            try write("Downloads/Tool.dmg", 2_500)
            try write("Library/Caches/Homebrew/downloads/a.tar.gz", 1_500)
            try write("Library/Caches/com.example.video/v.cache", 3_000)
            try write("Library/Developer/Xcode/DerivedData/Proj/Build/app", 4_000)
            try write("big.bin", 8_000)
        }
    }

    func testInvalidNamesAreRefusedAndAskedAboutAgain() async throws {
        let bad: [(String, RestoreName.Problem)] = [
            ("", .empty), (".", .reserved), ("..", .reserved),
            ("../kacti.dmg", .containsSeparator), ("/tmp/kacti.dmg", .containsSeparator), ("a:b", .containsSeparator),
            ("a\nb", .containsControlCharacter), ("a\0b", .containsControlCharacter), ("a\u{202E}gmd.exe", .containsControlCharacter),
            (" a", .surroundingWhitespace), ("a ", .surroundingWhitespace), ("   ", .surroundingWhitespace),
            (String(repeating: "ş", count: 128), .tooLong)
        ]
        for (name, problem) in bad { XCTAssertEqual(RestoreName.problem(in: name), problem, name.debugDescription) }
        XCTAssertNil(RestoreName.problem(in: String(repeating: "a", count: 255)))

        let tool = try await toolInTheWay()
        let before = try names(in: "Downloads"), outside = try names(in: "")
        let answers = Answers(bad.map { RestoreDecision(choice: .rename($0.0)) })
        let restore = await TrashRestorer().restore([tool]) { await answers.answer($0) }
        XCTAssertEqual(restore.outcomes.first?.status, .skipped(.conflictSkipped))
        let problems = await answers.conflicts.map(\.problem)
        XCTAssertEqual(problems, [nil] + bad.map { .invalidName($0.1) })
        XCTAssertTrue(isInTrash(tool))
        XCTAssertEqual(try names(in: "Downloads"), before)
        XCTAssertEqual(try names(in: ""), outside)
    }

    func testTakenNameRaisesTheConflictAgain() async throws {
        let tool = try await toolInTheWay()
        try write("Downloads/Dolu.dmg", 20, byte: 2)
        let answers = Answers([.init(choice: .rename("Dolu.dmg")), .init(choice: .rename("Boş.dmg"))])
        let restore = await TrashRestorer().restore([tool]) { await answers.answer($0) }
        let asked = await answers.conflicts
        XCTAssertEqual(asked.map(\.problem), [nil, .nameTaken])
        XCTAssertEqual(asked.map(\.existing.lastPathComponent), ["Tool.dmg", "Dolu.dmg"])
        XCTAssertEqual(restore.outcomes.first?.status, .restoredAsCopy(url("Downloads/Boş.dmg")))
        XCTAssertEqual(try Data(contentsOf: url("Downloads/Dolu.dmg")), Data(repeating: 2, count: 20), "Not overwritten")
    }

    func testNameTakenWhileTheUserTypesIsNotOverwritten() async throws {
        let late = Data(repeating: 7, count: 30)
        let (status, tool) = try await restoreTool(choosing: .rename("Yeni.dmg")) { tool, _ in
            let place = tool.original.deletingLastPathComponent().appending(path: "Yeni.dmg")
            if !FileManager.default.fileExists(atPath: place.path) { try late.write(to: place) }
        }
        XCTAssertEqual(status, .skipped(.conflictSkipped), "Asked until the limit, never moved")
        XCTAssertEqual(try Data(contentsOf: url("Downloads/Yeni.dmg")), late)
        XCTAssertTrue(isInTrash(tool))
    }

    func testChosenNameIsAlsoCheckedAgainAfterTheDecision() async throws {
        let (disk, _) = try await restoreTool(choosing: .rename("Yeni.dmg")) { _, disk in disk.become("other") }
        XCTAssertEqual(disk, .skipped(.volumeIdentityChanged))
        XCTAssertFalse(exists("Downloads/Yeni.dmg"))
    }

    func testChosenNameIsNeverAppliedToAll() async throws {
        let result = try await moveAll()
        try write("Downloads/Tool.dmg", 10)
        try write("big.bin", 10)
        let records = ["Tool.dmg", "big.bin"].compactMap { name in
            result.trashed.first { $0.original.lastPathComponent == name }
        }
        let answers = Answers([.init(choice: .rename("Yeni.dmg"), applyToAll: true), .init(choice: .skip)])
        let restore = await TrashRestorer().restore(records) { await answers.answer($0) }
        let asked = await answers.conflicts
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(restore.outcomes.map(\.status), [.restoredAsCopy(url("Downloads/Yeni.dmg")), .skipped(.conflictSkipped)])
        XCTAssertEqual(RestoreDecision(choice: .keepBoth, applyToAll: true).remembered, .keepBoth)
        XCTAssertNil(RestoreDecision(choice: .rename("a"), applyToAll: true).remembered)
    }
}
