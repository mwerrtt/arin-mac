import XCTest
@testable import Arin

/// Cleanups with saved records, the check at launch and restoring in a later launch. A new
/// store on the same folder stands for a relaunch. Fake key, synthetic tree, and a folder as
/// the Trash. The numbers are the scenarios in docs/architecture/restore-store.md.
final class RestoreRecordsTests: RestoreTestCase {
    private let keys = FakeRestoreKeys()
    private var history: URL { trashFolder.deletingLastPathComponent().appending(path: "History", directoryHint: .isDirectory) }

    private func open(_ faults: StoreFaults = StoreFaults(), days: Int = 90, now: @escaping @Sendable () -> Date = { Date() }) -> HistoryStore {
        HistoryStore(folder: history, retentionDays: { days }, closedDays: { 30 }, now: now, keys: keys, files: faults.files)
    }

    /// Lets a test act in the middle of a move.
    private struct HookedTrash: TrashService {
        struct Refused: Error {}
        let folder: URL
        var before: @Sendable (URL) throws -> Void = { _ in }
        var after: @Sendable (URL) throws -> Void = { _ in }
        func moveToTrash(_ url: URL) throws -> URL {
            try before(url)
            let target = try FolderTrash(folder: folder).moveToTrash(url)
            try after(url)
            return target
        }
    }

    @discardableResult
    private func clean(_ store: HistoryStore, trash: (any TrashService)? = nil,
                       beforeRun: () throws -> Void = {}) async throws -> CleanupResult {
        let request = ScanRequest(roots: [root], largeFileThreshold: 1_000_000, discoverProjects: true)
        let report = await FileScanEngine().start(request).report
        let plan = try await CleanupPlanner(request: request, apps: NoApps())
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        try beforeRun()
        return await CleanupSession(plan: plan, request: request, mode: .moveToTrash, apps: NoApps(),
                                    trash: trash ?? FolderTrash(folder: trashFolder), journal: CleanupJournal(store: store)).result
    }

    @discardableResult
    private func check(_ store: HistoryStore, connected: @escaping @Sendable () -> [MountedVolume] = { MountedVolume.connected() })
        async throws -> RestoreReconciliation {
        let trashFolder = trashFolder!
        let look = RestoreLook(connected: connected, trash: { _, _ in trashFolder })
        return try await RestoreReconciler(store: store, look: look, startup: { nil }).run()
    }

    private func states(_ store: HistoryStore) async -> [RestoreTicket.State] { await store.restoreTickets().map(\.state) }
    private func kinds(_ store: HistoryStore) async -> [HistoryStatus.Kind] { await store.runs().first?.items.map(\.status.kind) ?? [] }

    private func restore(_ store: HistoryStore, _ choice: RestoreDecision.Choice = .keepBoth, named name: String? = nil)
        async -> RestoreResult {
        let records = await store.restorableItems().filter { name == nil || $0.original.lastPathComponent == name }.compactMap(\.record)
        let session = RestoreSession(records: records, store: store)
        for await event in session.events {
            guard case let .question(question) = event else { continue }
            switch question.kind {
            case .folder: await session.answer(question.id, useFolder: true)
            case .conflict: await session.answer(question.id, with: RestoreDecision(choice: choice))
            }
        }
        return await session.result
    }

    // MARK: Moving

    func testEveryMovedItemHasATicketAndCanBeRestoredAfterARelaunch() async throws {
        var store: HistoryStore? = open()
        let result = try await clean(store!)
        XCTAssertEqual(result.trashed.count, 2)
        XCTAssertFalse(result.isSummaryBehind)
        var summary = await store!.runs().first
        XCTAssertEqual(summary?.state, .completed)
        XCTAssertEqual(summary?.moved.count, 2)
        store = nil

        let later = open()
        let same = try await check(later)
        XCTAssertEqual(same, .init(updated: 0, removed: 0, failed: 0, history: .init(completed: 0, unchanged: 2, conflicting: 0, missing: 0)))
        let items = await later.restorableItems()
        XCTAssertEqual(Set(items.map(\.ticket.kind)), [.file, .folder])
        XCTAssertTrue(items.allSatisfy { $0.summary != nil && $0.cleanedAt != nil })
        let restored = await restore(later)
        XCTAssertEqual(restored.restored.count, 2)
        XCTAssertEqual(try Data(contentsOf: url("Work/Downloads/Tool.dmg")).count, 2_500)
        let closed = await later.restoreTickets()
        XCTAssertEqual(closed.map(\.state), [.restored, .restored])
        XCTAssertTrue(closed.allSatisfy { $0.restoreStartedAt == nil && $0.closedAt != nil })
        summary = await later.runs().first
        XCTAssertEqual(summary?.moved.count, 2, "The cleanup itself is not rewritten")
        let left = await later.restorableItems()
        XCTAssertTrue(left.isEmpty)
    }

    /// G91, and every other reason why records cannot be kept.
    func testNothingMovesWithoutASummaryOrAKey() async throws {
        let full = StoreFaults(), refused = FakeRestoreKeys()
        full.fail([.create])
        refused.refuse(true)
        let stores = [open(full), HistoryStore(folder: history, keys: refused), HistoryStore(folder: history, keys: nil)]
        for store in stores {
            let result = try await clean(store)
            XCTAssertEqual(result.outcomes.count, 2)
            XCTAssertTrue(result.outcomes.allSatisfy { $0.status == .skipped(.restoreRecordUnavailable) })
            XCTAssertEqual(result.completion, .stopped)
            let runs = await store.runs()
            XCTAssertTrue(runs.isEmpty)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashFolder.path), [])
    }

    /// G78: written, but perhaps not permanent.
    func testUncertainTicketStopsTheWholeCleanup() async throws {
        let faults = StoreFaults(), store = open(faults)
        _ = await store.status()
        let result = try await clean(store) { [history] in
            // The summary is saved, then the tickets are not.
            faults.onStep { step in
                if step == .create, FileManager.default.fileExists(atPath: history.appending(path: "Restore").path) { faults.fail([.syncFolder]) }
            }
        }
        faults.onStep(nil)
        XCTAssertTrue(result.outcomes.allSatisfy { $0.status == .skipped(.restoreRecordUnavailable) })
        XCTAssertTrue(result.trashed.isEmpty)
        XCTAssertEqual(try names("Work/Downloads"), ["Tool.dmg"])
        faults.fail([])
        await store.retry()
        let kept = await states(store)
        XCTAssertEqual(kept, [.pending], "It is not known to be gone, so it stays")
        try await check(store)
        let left = await states(store), run = await store.runs().first
        XCTAssertEqual(left, [])
        XCTAssertEqual(run?.state, .stopped, "Ended, although that could not be saved at first")
        _ = try await store.previewDeletion(of: .all)
    }

    /// G49, G81: the item changed while its ticket was written.
    func testChangeAfterTheTicketStopsTheMove() async throws {
        let faults = StoreFaults(), store = open(faults), file = url("Work/Library/Caches/com.example.video/deep/new.cache")
        let restoreFolder = history.appending(path: "Restore").path
        let result = try await clean(store) {
            faults.onStep { step in
                if step == .create, FileManager.default.fileExists(atPath: restoreFolder) { try? Data([1]).write(to: file) }
            }
        }
        faults.onStep(nil)
        XCTAssertEqual(result.trashed.map(\.original.lastPathComponent), ["Tool.dmg"], "The others go on")
        XCTAssertEqual(result.skipped.map(\.reason), [.modified])
        let left = await states(store)
        XCTAssertEqual(left, [.inTrash], "No ticket for what stayed")
    }

    /// The same with nothing before it, so that only the check after the ticket can notice.
    func testChangeRightAfterTheFirstTicketStopsTheMove() async throws {
        try FileManager.default.removeItem(at: url("Work/Downloads/Tool.dmg"))
        let faults = StoreFaults(), store = open(faults), file = url("Work/Library/Caches/com.example.video/deep/new.cache")
        let restoreFolder = history.appending(path: "Restore").path
        let result = try await clean(store) {
            faults.onStep { step in
                if step == .create, FileManager.default.fileExists(atPath: restoreFolder) { try? Data([1]).write(to: file) }
            }
        }
        faults.onStep(nil)
        XCTAssertEqual(result.skipped.map(\.reason), [.modified])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        let left = await states(store)
        XCTAssertEqual(left, [])
    }

    func testFailedMoveKeepsNoTicketUnlessTheItemIsGone() async throws {
        let store = open()
        let refusing = HookedTrash(folder: trashFolder, before: { _ in throw HookedTrash.Refused() })
        let refused = try await clean(store, trash: refusing)
        XCTAssertEqual(refused.failed.count, 2)
        let none = await states(store), failed = await kinds(store)
        XCTAssertEqual(none, [])
        XCTAssertEqual(failed, [.failed, .failed])

        // G51: an error, but the item did leave.
        let lying = HookedTrash(folder: trashFolder, after: { _ in throw HookedTrash.Refused() })
        let gone = try await clean(store, trash: lying)
        XCTAssertEqual(gone.failed.count, 2)
        let pending = await states(store), unknown = await kinds(store)
        XCTAssertEqual(pending, [.pending, .pending])
        XCTAssertEqual(unknown, [.unknown, .unknown])
        try await check(store)
        let found = await states(store), moved = await kinds(store)
        XCTAssertEqual(found, [.inTrash, .inTrash])
        XCTAssertEqual(moved, [.movedToTrash, .movedToTrash])
    }

    /// G50, G79: the app cannot save what it has just done.
    func testUnsavedResultStopsAndIsFoundLater() async throws {
        let faults = StoreFaults()
        var store: HistoryStore? = open(faults)
        let trash = HookedTrash(folder: trashFolder, after: { _ in faults.fail([.create]) })
        let result = try await clean(store!, trash: trash)
        XCTAssertEqual(result.trashed.count, 1)
        XCTAssertEqual(result.skipped.map(\.reason), [.restoreRecordUnavailable])
        XCTAssertTrue(result.isSummaryBehind)
        store = nil

        let later = open()
        let before = await states(later), unknown = await kinds(later)
        XCTAssertEqual(before, [.pending])
        XCTAssertEqual(unknown, [.unknown, .unknown])
        let first = try await check(later)
        XCTAssertEqual(first.history?.completed, 1)
        let after = await states(later), known = await kinds(later), run = await later.runs().first
        XCTAssertEqual(after, [.inTrash])
        XCTAssertEqual(known.filter { $0 == .movedToTrash }.count, 1)
        XCTAssertEqual(run?.state, .interrupted, "Not turned into a completed one")
        XCTAssertNil(run?.finishedAt)
        let restored = await restore(later)
        XCTAssertEqual(restored.restored.count, 1)
    }

    /// G92: the ticket is what counts.
    func testSummaryThatCannotBeUpdatedIsCompletedLater() async throws {
        let faults = StoreFaults(), store = open(faults), summary = history.appending(path: "summary.json").path
        let result = try await clean(store) {
            faults.onStep { _ in
                // Once saved, the summary can neither be replaced nor read again.
                if FileManager.default.fileExists(atPath: summary) { chflags(summary, UInt32(UF_IMMUTABLE)) }
            }
        }
        faults.onStep(nil)
        chflags(summary, 0)
        XCTAssertEqual(result.trashed.count, 2)
        XCTAssertTrue(result.isSummaryBehind)
        let later = open()
        try await check(later)
        let moved = await kinds(later)
        XCTAssertEqual(moved, [.movedToTrash, .movedToTrash])
    }

    // MARK: The check at launch

    /// A ticket and its summary as a crash leaves them.
    private func crashed(_ store: HistoryStore, _ file: String = "Work/Downloads/Tool.dmg") async throws -> RestoreTicket {
        let entry = try ScanEntry.read(url(file)).get()
        let volume = try XCTUnwrap(SystemVolumeIdentity().volumeID(of: url(file)))
        let found = await FolderAuthorizer().place(of: url(file).deletingLastPathComponent())
        let folder = try XCTUnwrap(found)
        let item = ScanItem(id: entry.id, location: url(file), volume: .identified(volume), parentID: nil, category: .installer,
                            logicalSize: 2_500, allocatedSize: 4_096, modified: nil, risk: .review, reason: .installerImage)
        let run = try await store.begin([item], volumes: [volume])
        let ticket = RestoreTicket(runID: run.id, itemID: run.items[0].id, kind: .file,
                                   identity: .init(volumeID: volume, inode: entry.inode), original: url(file).path,
                                   folderIdentity: folder.identity, at: Date())
        try await store.save(ticket)
        return ticket
    }

    func testCrashBeforeAndAfterTheMove() async throws {
        for hasMoved in [false, true] {
            var store: HistoryStore? = open()
            _ = try await crashed(store!)
            let running = try await check(store!)
            XCTAssertEqual(running.updated + running.removed, 0, "A running cleanup is left alone")
            store = nil
            // macOS may have renamed it in the Trash.
            if hasMoved { try FileManager.default.moveItem(at: url("Work/Downloads/Tool.dmg"), to: trashFolder.appending(path: "Tool 12.04.dmg")) }
            let later = open()
            try await check(later)
            let left = await states(later), items = await later.runs().first?.items.map(\.status)
            XCTAssertEqual(left, hasMoved ? [.inTrash] : [])
            XCTAssertEqual(items, [hasMoved ? .movedToTrash : .notMoved])
            // G71, G72: again changes nothing.
            let file = try Data(contentsOf: history.appending(path: "summary.json"))
            let again = try await check(later)
            XCTAssertEqual(again.updated + again.removed + again.failed + (again.history?.completed ?? -1), 0)
            XCTAssertEqual(try Data(contentsOf: history.appending(path: "summary.json")), file)
            if hasMoved {
                let restored = await restore(later)
                XCTAssertEqual(restored.outcomes.map(\.status), [.restored(url("Work/Downloads/Tool.dmg"))])
            }
        }
    }

    func testTicketIsKeptWhenItsSummaryCannotBeSaved() async throws {
        _ = try await crashed(open())
        let faults = StoreFaults(), later = open(faults)
        _ = await later.runs()
        // The interrupted run is closed in memory; now nothing can be written.
        faults.fail([.create])
        let result = try await check(later)
        XCTAssertNil(result.history)
        let kept = await states(later)
        XCTAssertEqual(kept, [.pending])
        faults.fail([])
        try await check(later)
        let left = await states(later)
        XCTAssertEqual(left, [])
    }

    func testDiskThatIsAwayKeepsEverythingWaiting() async throws {
        let store = open()
        try await clean(store)
        try await check(store, connected: { [] })
        let away = await states(store)
        XCTAssertEqual(away, [.volumeOffline, .volumeOffline])
        let summary = await kinds(store)
        XCTAssertEqual(summary, [.movedToTrash, .movedToTrash])
        try await check(store)
        let back = await states(store)
        XCTAssertEqual(back, [.inTrash, .inTrash])
    }

    func testFinderAndEmptiedTrashAreNoticed() async throws {
        let store = open()
        let moved = try await clean(store).trashed
        let tool = try XCTUnwrap(moved.first { $0.original.lastPathComponent == "Tool.dmg" })
        let cache = try XCTUnwrap(moved.first { $0.original.lastPathComponent != "Tool.dmg" })
        try FileManager.default.moveItem(at: tool.trashed, to: tool.original)
        try FileManager.default.removeItem(at: cache.trashed)
        // Another item with the same name is not it.
        try Data([1]).write(to: cache.trashed)
        try await check(store)
        let states = await store.restoreTickets().reduce(into: [:]) { $0[$1.id] = $1.state }
        XCTAssertEqual(states[try XCTUnwrap(tool.ticket)], .restored)
        XCTAssertEqual(states[try XCTUnwrap(cache.ticket)], .notInTrash)
    }

    func testUnreadableTrashIsNotAnEmptyOne() async throws {
        let store = open()
        try await clean(store)
        XCTAssertEqual(chmod(trashFolder.path, 0), 0)
        defer { chmod(trashFolder.path, 0o700) }
        try await check(store)
        let denied = await states(store)
        XCTAssertEqual(denied, [.accessDenied, .accessDenied])
        chmod(trashFolder.path, 0o700)
        try await check(store)
        let back = await states(store)
        XCTAssertEqual(back, [.inTrash, .inTrash])
    }

    /// As in the sandbox: a known item may be read, but the Trash not listed. An item that was
    /// renamed there is not to be taken for deleted.
    func testRenamedItemInATrashThatCannotBeListed() async throws {
        let store = open()
        let moved = try await clean(store).trashed
        let tool = try XCTUnwrap(moved.first { $0.original.lastPathComponent == "Tool.dmg" })
        try FileManager.default.moveItem(at: tool.trashed, to: trashFolder.appending(path: "Başka.dmg"))
        XCTAssertEqual(chmod(trashFolder.path, 0o300), 0)
        defer { chmod(trashFolder.path, 0o700) }
        try await check(store)
        let states = await store.restoreTickets().reduce(into: [:]) { $0[$1.id] = $1.state }
        XCTAssertEqual(states[try XCTUnwrap(tool.ticket)], .accessDenied)
        XCTAssertEqual(states.values.filter { $0 == .inTrash }.count, 1)
        chmod(trashFolder.path, 0o700)
        try await check(store)
        let found = await store.restoreTickets().first { $0.id == tool.ticket }
        XCTAssertEqual(found?.state, .inTrash)
        XCTAssertEqual(found?.trashed?.path.hasSuffix("Başka.dmg"), true)
    }

    /// A Trash that is not where it was guessed says nothing about the item.
    func testUnknownTrashIsNotAnEmptyOne() async throws {
        _ = try await crashed(open())
        try FileManager.default.removeItem(at: url("Work/Downloads/Tool.dmg"))
        let later = open(), nowhere = trashFolder.appending(path: "yok")
        _ = try await RestoreReconciler(store: later, look: RestoreLook(trash: { _, _ in nowhere }), startup: { nil }).run()
        let state = await states(later), summary = await kinds(later)
        XCTAssertEqual(state, [.accessDenied])
        XCTAssertEqual(summary, [.unknown], "Nobody has seen it move")
    }

    // MARK: Restoring

    /// G56.
    func testCrashAfterRestoringUnderAnotherName() async throws {
        let store = open()
        try await clean(store)
        try write("Work/Downloads/Tool.dmg", 5, byte: 9)
        let all = await store.restoreTickets()
        let ticket = try XCTUnwrap(all.first { $0.original.hasSuffix("Tool.dmg") })
        let started = await store.startRestore(ticket.id)
        XCTAssertTrue(started)
        try FileManager.default.moveItem(atPath: XCTUnwrap(ticket.trashed).path, toPath: url("Work/Downloads/Tool 2.dmg").path)
        let later = open()
        try await check(later)
        let tickets = await later.restoreTickets()
        let result = try XCTUnwrap(tickets.first { $0.id == ticket.id })
        XCTAssertEqual(result.state, .restoredAsCopy)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("Tool 2"))
    }

    func testNothingIsRestoredWithoutItsRecord() async throws {
        let faults = StoreFaults(), store = open(faults)
        let moved = try await clean(store).trashed
        // Without the store, by either way.
        let plain = await TrashRestorer().restore(moved) { _ in RestoreDecision(choice: .keepBoth) }
        let session = await RestoreSession(records: moved).result
        // The store cannot save that a restore begins.
        faults.fail([.create])
        let unsaved = await RestoreSession(records: moved, store: store).result
        faults.fail([])
        for result in [plain, session, unsaved] {
            XCTAssertTrue(result.outcomes.allSatisfy { $0.status == .skipped(.recordUnavailable) })
        }
        XCTAssertTrue(moved.allSatisfy(isInTrash))
        await store.retry()
        let restored = await RestoreSession(records: moved, store: store).result
        XCTAssertEqual(restored.restored.count, 2)
    }

    func testSkippedItemStaysOpenAndCopyIsClosed() async throws {
        let store = open()
        try await clean(store)
        try write("Work/Downloads/Tool.dmg", 5, byte: 9)
        let skipped = await restore(store, .skip, named: "Tool.dmg")
        XCTAssertEqual(skipped.outcomes.map(\.status), [.skipped(.conflictSkipped)])
        var tickets = await store.restoreTickets()
        XCTAssertTrue(tickets.allSatisfy { $0.state == .inTrash && $0.restoreStartedAt == nil })
        _ = await restore(store, .keepBoth, named: "Tool.dmg")
        tickets = await store.restoreTickets()
        XCTAssertEqual(tickets.filter { $0.state == .restoredAsCopy }.count, 1)
        XCTAssertEqual(try Data(contentsOf: url("Work/Downloads/Tool.dmg")).count, 5)
    }

    func testChangedItemIsRefusedAfterARelaunch() async throws {
        try await clean(open())
        try Data([1]).write(to: trashFolder.appending(path: "com.example.video/deep/new.cache"))
        let later = open()
        try await check(later)
        let result = await restore(later, named: "com.example.video")
        XCTAssertEqual(result.outcomes.map(\.status), [.skipped(.modified)])
        let states = await states(later)
        XCTAssertEqual(states, [.inTrash, .inTrash])
    }

    func testHistoryCannotBeDeletedDuringARestore() async throws {
        let store = open()
        try await clean(store)
        try write("Work/Downloads/Tool.dmg", 5)
        let preview = try await store.previewDeletion(of: .all)
        let records = await store.restorableItems().compactMap(\.record)
        let session = RestoreSession(records: records, store: store)
        for await event in session.events {
            guard case let .question(question) = event else { continue }
            for attempt in [{ _ = try await store.previewDeletion(of: .day) },
                            { _ = try await store.delete(preview, givesUpRestoring: true) },
                            { _ = try await self.check(store) }] as [() async throws -> Void] {
                do {
                    try await attempt()
                    XCTFail("Refused while restoring")
                } catch { XCTAssertEqual(error as? HistoryError, .restoreRunning) }
            }
            await session.answer(question.id, with: RestoreDecision(choice: .skip))
        }
        _ = try await store.previewDeletion(of: .day)
    }

    // MARK: Retention

    /// G77 and the rule that an open ticket keeps its summary.
    func testSummariesWithOpenTicketsDoNotExpire() async throws {
        try await clean(open())
        let later = Date().addingTimeInterval(400 * 86_400)
        let kept = await open(now: { later }).runs().count
        XCTAssertEqual(kept, 1)
        keys.refuse(true)
        let locked = await open(now: { later }).runs().count
        XCTAssertEqual(locked, 1, "Nobody can tell which summaries are needed")
        keys.refuse(false)
        let store = open()
        _ = await restore(store)
        let expired = open(now: { later })
        let runs = await expired.runs().count
        XCTAssertEqual(runs, 0)
        let removed = try await check(expired).removed
        XCTAssertEqual(removed, 2, "Closed tickets go after 30 days")
        let left = await expired.restoreTickets()
        XCTAssertTrue(left.isEmpty)
    }

    func testRecoveryNeverReplacesOrInventsAnything() async throws {
        let store = open()
        try await clean(store)
        let first = await store.runs().first
        let run = try XCTUnwrap(first)
        let result = try await store.recover([
            .init(runID: run.id, itemID: run.items[0].id, result: .moved),
            .init(runID: run.id, itemID: run.items[1].id, result: .notMoved),
            .init(runID: UUID(), itemID: UUID(), result: .moved)
        ])
        XCTAssertEqual(result, .init(completed: 0, unchanged: 1, conflicting: 1, missing: 1))
        let runs = await store.runs()
        XCTAssertEqual(runs, [run])
    }

    /// G66.
    func testClosedTicketGivesUpItsAccess() {
        var ticket = RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file, identity: .init(volumeID: "V", inode: 1),
                                   original: "/a/b", folderBookmark: Data([1]), at: Date())
        ticket.found(in: .init(path: "/t/b", movedAt: Date(), fingerprint: nil, bookmark: Data([2])), at: Date())
        XCTAssertNotNil(ticket.folderBookmark)
        ticket.change(to: .restored, at: Date())
        XCTAssertNil(ticket.folderBookmark)
        XCTAssertNil(ticket.trashed?.bookmark)
    }

    /// G67.
    func testNoPathInTheHistoryFolder() async throws {
        let store = open()
        try await clean(store)
        for path in FileManager.default.subpaths(atPath: history.path) ?? [] {
            guard let data = try? Data(contentsOf: history.appending(path: path)) else { continue }
            for secret in ["Tool.dmg", "Downloads", "com.example.video"] { XCTAssertNil(data.range(of: Data(secret.utf8)), path) }
        }
    }
}
