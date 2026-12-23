import XCTest
@testable import Arin

/// The checks before an item leaves the Trash. Works on a synthetic tree with a folder
/// next to it as the Trash: the user's real Trash and folders are never touched.
final class RestoreSafetyTests: XCTestCase {
    private var root: URL!
    private var trashFolder: URL!

    private struct FolderTrash: TrashService {
        let folder: URL
        func moveToTrash(_ url: URL) throws -> URL {
            let target = folder.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    private struct NoApps: RunningApplications {
        func isRunning(_ bundleIdentifier: String) -> Bool { false }
    }

    private actor Log<Value: Sendable> {
        private(set) var values: [Value] = []
        func add(_ value: Value) { values.append(value) }
    }

    /// The real answers, until a test changes them.
    private final class Disk: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var answer: ((URL) -> String?)?
        func become(_ answer: @escaping (URL) -> String?) { lock.withLock { self.answer = answer } }
        func volumeID(of url: URL) -> String? {
            guard let answer = lock.withLock({ answer }) else { return SystemVolumeIdentity().volumeID(of: url) }
            return answer(url)
        }
    }

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ArinSafety-\(UUID().uuidString)")
        root = base.appending(path: "tree", directoryHint: .isDirectory)
        trashFolder = base.appending(path: "trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        try write("Work/Downloads/Tool.dmg", 2_500)
        try write("Work/Library/Caches/com.example.video/deep/v.cache", 3_000)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    // MARK: Helpers

    private func url(_ path: String) -> URL { root.appending(path: path, directoryHint: .notDirectory) }

    private func write(_ path: String, _ size: Int, byte: UInt8 = 0) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: size).write(to: url(path))
    }

    private func names(_ folder: String) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: url(folder).path))
    }

    private func moveToTrash(volumes: any VolumeIdentifying = SystemVolumeIdentity()) async throws -> CleanupResult {
        let request = ScanRequest(roots: [root], largeFileThreshold: 1_000_000, discoverProjects: true)
        let report = await FileScanEngine().start(request).report
        let plan = try await CleanupPlanner(request: request, apps: NoApps())
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        return await CleanupSession(plan: plan, request: request, mode: .moveToTrash, apps: NoApps(),
                                    trash: FolderTrash(folder: trashFolder), volumes: volumes).result
    }

    /// "Tool.dmg" is a file, "com.example.video" a folder.
    private func trashed(_ name: String = "Tool.dmg") async throws -> TrashRecord {
        let moved = try await moveToTrash().trashed
        return try XCTUnwrap(moved.first { $0.original.lastPathComponent == name })
    }

    private func isInTrash(_ record: TrashRecord) -> Bool {
        guard case let .success(entry) = ScanEntry.read(record.trashed) else { return false }
        return entry.inode == UInt64(record.item.id.rawValue.split(separator: ":").last ?? "")
    }

    private func restore(_ record: TrashRecord, _ choice: RestoreDecision.Choice = .keepBoth) async -> RestoreOutcome.Status? {
        await TrashRestorer().restore([record]) { _ in RestoreDecision(choice: choice) }.outcomes.first?.status
    }

    /// Another folder takes the place of Downloads; the old one stays elsewhere.
    private func recreateDownloads() throws {
        try FileManager.default.moveItem(at: url("Work/Downloads"), to: url("Work/Eski"))
        try FileManager.default.createDirectory(at: url("Work/Downloads"), withIntermediateDirectories: false)
    }

    /// The record as it is after its disk was connected again: macOS gave it a new device
    /// number, while the volume UUID and the file number stayed the same.
    private func reconnected(_ record: TrashRecord) -> TrashRecord {
        let old = record.item
        var item = ScanItem(id: .init("99999:" + old.id.rawValue.split(separator: ":")[1]), location: old.location,
                            parentID: old.parentID, category: old.category, logicalSize: old.logicalSize,
                            allocatedSize: old.allocatedSize, modified: old.modified, risk: old.risk, reason: old.reason)
        item.volume = old.volume
        return TrashRecord(item: item, original: record.original, trashed: record.trashed, movedAt: record.movedAt,
                           folder: record.folder, fingerprint: record.fingerprint)
    }

    // MARK: Regressions

    /// Gap 1: only a change during a question was noticed, not one before it.
    func testGap1FolderRecreatedBeforeTheRestoreIsNotAccepted() async throws {
        let tool = try await trashed()
        try recreateDownloads()
        let status = await restore(tool)
        XCTAssertEqual(status, .skipped(.originalFolderChanged))
        XCTAssertTrue(isInTrash(tool))
        XCTAssertEqual(try names("Work/Downloads"), [])
    }

    /// Gap 2: the path still led to a folder with the right name, in another place.
    func testGap2ParentTurnedIntoALinkDoesNotRedirectTheItem() async throws {
        let tool = try await trashed()
        try FileManager.default.createDirectory(at: url("Baska/Downloads"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url("Work"), to: url("EskiWork"))
        try FileManager.default.createSymbolicLink(at: url("Work"), withDestinationURL: url("Baska"))
        let status = await restore(tool)
        XCTAssertEqual(status, .skipped(.originalFolderChanged))
        XCTAssertTrue(isInTrash(tool))
        XCTAssertEqual(try names("Baska/Downloads"), [])
    }

    /// Gap 3: the same item on the same disk was taken for another one.
    func testGap3NewDeviceNumberOfTheSameDiskIsAccepted() async throws {
        for name in ["Tool.dmg", "com.example.video"] {
            let record = reconnected(try await trashed(name))
            let status = await restore(record)
            XCTAssertEqual(status, .restored(record.original), name)
            XCTAssertFalse(isInTrash(record), name)
            try FileManager.default.removeItem(at: root)
            try FileManager.default.removeItem(at: trashFolder)
            try setUpAgain()
        }
    }

    private func setUpAgain() throws {
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        try write("Work/Downloads/Tool.dmg", 2_500)
        try write("Work/Library/Caches/com.example.video/deep/v.cache", 3_000)
    }

    // MARK: A recreated folder

    func testRecordKnowsTheFolderAndTheStateInTheTrash() async throws {
        for record in try await moveToTrash().trashed {
            guard case let .success(folder) = ScanEntry.read(record.original.deletingLastPathComponent()) else { return XCTFail() }
            XCTAssertEqual(record.folder.identity.inode, folder.inode)
            XCTAssertEqual(ScanVolume(record.folder.identity.volumeID), record.item.volume)
            XCTAssertEqual(record.fingerprint, try ItemFingerprint.ofTrashed(record.trashed).get())
        }
    }

    func testItemStaysWhenItsFolderCannotBeIdentified() async throws {
        let disk = Disk()
        // The item's own disk is known, only its folder's is not.
        disk.become { $0.lastPathComponent == "Downloads" ? nil : SystemVolumeIdentity().volumeID(of: $0) }
        let result = await moveQuietly(disk)
        let status = try XCTUnwrap(result?.outcomes.first { $0.item.location.lastPathComponent == "Tool.dmg" }?.status)
        XCTAssertEqual(status, .skipped(.readFailed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("Work/Downloads/Tool.dmg").path))
    }

    private func moveQuietly(_ disk: Disk) async -> CleanupResult? { try? await moveToTrash(volumes: disk) }

    func testRecreatedFolderNeedsConsentToExactlyThatFolder() async throws {
        let tool = try await trashed()
        try recreateDownloads()
        let asked = Log<RestoreFolderQuestion>()
        for answer in [false, true] {
            let result = await TrashRestorer().restore([tool], confirmFolder: { question in
                await asked.add(question)
                return answer
            }, decide: { _ in RestoreDecision(choice: .skip) })
            XCTAssertEqual(result.outcomes.first?.status, answer ? .restored(tool.original) : .skipped(.originalFolderChanged))
            XCTAssertEqual(isInTrash(tool), !answer)
        }
        let questions = await asked.values
        XCTAssertEqual(questions.count, 2, "An answer is not remembered")
        XCTAssertEqual(questions[0].comparison.result, .recreated)
        XCTAssertEqual(questions[0].comparison.previous, tool.folder)
        XCTAssertNotEqual(questions[0].comparison.selected, tool.folder)
        XCTAssertEqual(try names("Work/Downloads"), ["Tool.dmg"])
        XCTAssertEqual(try names("Work/Eski"), [])
    }

    func testConsentEndsWhenTheFolderChangesAgain() async throws {
        let tool = try await trashed()
        try recreateDownloads()
        let downloads = url("Work/Downloads"), away = url("Work/Eski 2")
        let result = await TrashRestorer().restore([tool], confirmFolder: { _ in
            try? FileManager.default.moveItem(at: downloads, to: away)
            try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
            return true
        }, decide: { _ in RestoreDecision(choice: .keepBoth) })
        XCTAssertEqual(result.outcomes.first?.status, .skipped(.originalFolderChanged))
        XCTAssertTrue(isInTrash(tool))
        XCTAssertEqual(try names("Work/Downloads"), [])
        XCTAssertEqual(try names("Work/Eski 2"), [])
    }

    func testConsentAndANameConflictAreAskedOneAfterTheOther() async throws {
        let tool = try await trashed()
        try recreateDownloads()
        try write("Work/Downloads/Tool.dmg", 10, byte: 1)
        let order = Log<String>()
        let result = await TrashRestorer().restore([tool], confirmFolder: { _ in await order.add("folder"); return true },
                                                   decide: { _ in
            await order.add("name")
            return RestoreDecision(choice: .rename("Yeni.dmg"))
        })
        XCTAssertEqual(result.outcomes.first?.status, .restoredAsCopy(url("Work/Downloads/Yeni.dmg")))
        let asked = await order.values
        XCTAssertEqual(asked, ["folder", "name"])
        XCTAssertEqual(try Data(contentsOf: url("Work/Downloads/Tool.dmg")), Data(repeating: 1, count: 10), "Not overwritten")
    }

    func testApplyToAllDoesNotAnswerForAFolder() async throws {
        try write("Work/Downloads/Other.dmg", 1_500)
        let records = try await moveToTrash().trashed.filter { $0.original.pathExtension == "dmg" }
        XCTAssertEqual(records.count, 2)
        try recreateDownloads()
        try write("Work/Downloads/Tool.dmg", 10)
        try write("Work/Downloads/Other.dmg", 10)
        let folders = Log<URL>(), conflicts = Log<URL>()
        let result = await TrashRestorer().restore(records, confirmFolder: { question in
            await folders.add(question.record.original)
            return true
        }, decide: { conflict in
            await conflicts.add(conflict.existing)
            return RestoreDecision(choice: .keepBoth, applyToAll: true)
        })
        XCTAssertEqual(result.restored.count, 2)
        let askedFolders = await folders.values.count, askedNames = await conflicts.values.count
        XCTAssertEqual(askedFolders, 2)
        XCTAssertEqual(askedNames, 1)
    }

    func testNothingIsAskedAboutAnItemThatCannotBeRestored() async throws {
        let tool = try await trashed()
        try recreateDownloads()
        try FileManager.default.removeItem(at: tool.trashed)
        let asked = Log<String>()
        let result = await TrashRestorer().restore([tool], confirmFolder: { _ in await asked.add("folder"); return true },
                                                   decide: { _ in await asked.add("name"); return RestoreDecision(choice: .skip) })
        XCTAssertEqual(result.outcomes.first?.status, .skipped(.notInTrash))
        let questions = await asked.values
        XCTAssertEqual(questions, [])
    }

    // MARK: Changes while the user decides

    /// Tool.dmg meets a taken name; `change` runs before the answer.
    private func restoreAfterQuestion(_ choice: RestoreDecision.Choice, volumes: any VolumeIdentifying = SystemVolumeIdentity(),
                                      change: @escaping @Sendable (TrashRecord) throws -> Void)
        async throws -> (status: RestoreOutcome.Status?, tool: TrashRecord) {
        let tool = try await trashed()
        try write("Work/Downloads/Tool.dmg", 10, byte: 1)
        let result = await TrashRestorer(volumes: volumes).restore([tool]) { _ in
            do { try change(tool) } catch { XCTFail("\(error)") }
            return RestoreDecision(choice: choice)
        }
        return (result.outcomes.first?.status, tool)
    }

    func testParentTurnedIntoALinkDuringTheQuestion() async throws {
        try FileManager.default.createDirectory(at: url("Baska/Downloads"), withIntermediateDirectories: true)
        let work = url("Work"), old = url("EskiWork"), other = url("Baska")
        for choice in [RestoreDecision.Choice.keepBoth, .rename("Yeni.dmg")] {
            let (status, tool) = try await restoreAfterQuestion(choice) { _ in
                try FileManager.default.moveItem(at: work, to: old)
                try FileManager.default.createSymbolicLink(at: work, withDestinationURL: other)
            }
            XCTAssertEqual(status, .skipped(.originalFolderChanged))
            XCTAssertTrue(isInTrash(tool))
            XCTAssertEqual(try names("Baska/Downloads"), [])
            try FileManager.default.removeItem(at: work)
            try FileManager.default.moveItem(at: old, to: work)
            try FileManager.default.removeItem(at: url("Work/Downloads/Tool.dmg"))
            try FileManager.default.moveItem(at: tool.trashed, to: url("Work/Downloads/Tool.dmg"))
        }
    }

    func testDiskOfTheFolderAloneIsCheckedToo() async throws {
        for (id, reason) in [("other", .volumeIdentityChanged), (nil, .volumeIdentityUnavailable)] as [(String?, RestoreSkipReason)] {
            let disk = Disk()
            let (status, tool) = try await restoreAfterQuestion(.keepBoth, volumes: disk) { _ in
                disk.become { $0.lastPathComponent == "Downloads" ? id : SystemVolumeIdentity().volumeID(of: $0) }
            }
            XCTAssertEqual(status, .skipped(reason))
            XCTAssertTrue(isInTrash(tool))
            XCTAssertEqual(try names("Work/Downloads"), ["Tool.dmg"])
            try FileManager.default.removeItem(at: tool.trashed)
        }
    }

    func testItemChangedInTheTrashDuringTheQuestion() async throws {
        for choice in [RestoreDecision.Choice.keepBoth, .rename("Yeni.dmg")] {
            let (status, tool) = try await restoreAfterQuestion(choice) { tool in
                let handle = try FileHandle(forWritingTo: tool.trashed)
                try handle.write(contentsOf: Data(repeating: 9, count: 2_500))
                try handle.close()
            }
            XCTAssertEqual(status, .skipped(.modified))
            XCTAssertTrue(isInTrash(tool))
            XCTAssertEqual(try names("Work/Downloads"), ["Tool.dmg"])
            try FileManager.default.removeItem(at: tool.trashed)
        }
    }

    // MARK: The state in the Trash

    func testChangeDeepInsideAFolderInTheTrashIsNoticed() async throws {
        let cache = try await trashed("com.example.video")
        let file = cache.trashed.appending(path: "deep/v.cache")
        guard case let .success(before) = ScanEntry.read(file) else { return XCTFail() }
        // Same size, and the modification date is put back.
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(repeating: 9, count: 3_000))
        try handle.close()
        var times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(before.modifiedStamp / 1_000_000_000), tv_nsec: Int(before.modifiedStamp % 1_000_000_000))]
        XCTAssertEqual(utimensat(AT_FDCWD, file.path, &times, AT_SYMLINK_NOFOLLOW), 0)
        let status = await restore(cache)
        XCTAssertEqual(status, .skipped(.modified))
        XCTAssertTrue(isInTrash(cache))
    }

    func testAddedRemovedAndRenamedContentIsNoticed() async throws {
        let cache = try await trashed("com.example.video")
        let deep = cache.trashed.appending(path: "deep"), files = FileManager.default
        let known = try ItemFingerprint.ofTrashed(cache.trashed).get()
        XCTAssertEqual(known, cache.fingerprint, "Looking changes nothing")
        try files.moveItem(at: deep.appending(path: "v.cache"), to: deep.appending(path: "w.cache"))
        XCTAssertNotEqual(try ItemFingerprint.ofTrashed(cache.trashed).get(), known)
        try Data(count: 1).write(to: deep.appending(path: "new"))
        let status = await restore(cache)
        XCTAssertEqual(status, .skipped(.modified))
        guard case .failure(.vanished) = ItemFingerprint.ofTrashed(cache.trashed.appending(path: "yok")) else { return XCTFail() }
    }

    func testDiskSwappedWhileTheContentIsRead() async throws {
        let tool = try await trashed()
        let disk = Disk(), id = SystemVolumeIdentity().volumeID(of: tool.trashed)
        // Asked before and after reading, once ahead of any question and once ahead of the
        // move: only the very last answer differs.
        nonisolated(unsafe) var asked = 0
        disk.become { url in
            guard url == tool.trashed else { return id }
            asked += 1
            return asked < 4 ? id : "other"
        }
        let result = await TrashRestorer(volumes: disk).restore([tool]) { _ in RestoreDecision(choice: .skip) }
        XCTAssertEqual(result.outcomes.first?.status, .skipped(.volumeIdentityChanged))
        XCTAssertTrue(isInTrash(tool))
    }

    /// A scan's digest holds the device number, which the same disk does not keep.
    func testStateInTheTrashDoesNotDependOnTheDeviceNumber() async throws {
        let tool = try await trashed()
        let entry = try ScanEntry.read(tool.trashed).get()
        XCTAssertNotEqual(tool.fingerprint, FingerprintBuilder.single(entry))
    }

    func testItemWithoutARecordedStateIsNotRestored() async throws {
        let tool = try await trashed()
        let unknown = TrashRecord(item: tool.item, original: tool.original, trashed: tool.trashed, movedAt: tool.movedAt,
                                  folder: tool.folder, fingerprint: nil)
        let status = await restore(unknown)
        XCTAssertEqual(status, .skipped(.fingerprintUnavailable))
        XCTAssertTrue(isInTrash(tool))
    }

    // MARK: The move itself

    func testMoveUsesOnlyTheIdentifiedFolderAndNeverReplaces() async throws {
        let place = await FolderAuthorizer().place(of: url("Work/Downloads"))
        let folder = try XCTUnwrap(place)
        try write("a", 1)
        XCTAssertEqual(ExclusiveMove.move(url("a"), into: folder, as: "Tool.dmg"), EEXIST)
        XCTAssertEqual(try Data(contentsOf: url("Work/Downloads/Tool.dmg")).count, 2_500, "Not overwritten")

        // Same path, other folder: nothing happens there.
        try recreateDownloads()
        XCTAssertEqual(ExclusiveMove.move(url("a"), into: folder, as: "a"), ESTALE)
        try FileManager.default.removeItem(at: url("Work/Downloads"))
        try FileManager.default.createDirectory(at: url("Baska"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: url("Work/Downloads"), withDestinationURL: url("Baska"))
        XCTAssertEqual(ExclusiveMove.move(url("a"), into: folder, as: "a"), ESTALE)
        XCTAssertEqual(try names("Baska"), [])
        XCTAssertEqual(try names("Work/Eski"), ["Tool.dmg"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("a").path))
    }

    /// "ü" can be stored as one character or as two. The name must come back unchanged.
    func testNamesComeBackByteForByte() async throws {
        for name in ["\u{FC}.dmg", "u\u{308}.dmg"] {
            try write("Work/Downloads/" + name, 1_200)
            let stored = try names("Work/Downloads").filter { $0 != "Tool.dmg" }.map { Array($0.utf8) }
            let record = try await trashed(name)
            let status = await restore(record)
            XCTAssertEqual(status, .restored(record.original))
            XCTAssertEqual(try names("Work/Downloads").filter { $0 != "Tool.dmg" }.map { Array($0.utf8) }, stored)
            try FileManager.default.removeItem(at: root)
            try FileManager.default.removeItem(at: trashFolder)
            try setUpAgain()
        }
    }
}
