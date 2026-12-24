import XCTest
@testable import Arin

/// The Restore Center with the real engine and store: fake key, synthetic tree, and a
/// folder as the Trash.
@MainActor
final class RestoreModelTests: RestoreTestCase {
    private let keys = FakeRestoreKeys()

    /// Counts what is opened, so that nothing stays open.
    private final class Scopes: ScopedAccess, @unchecked Sendable {
        private let lock = NSLock()
        private var open: [URL] = [], all: [URL] = []
        var stillOpen: [URL] { lock.withLock { open } }
        var started: [URL] { lock.withLock { all } }
        func start(_ url: URL) -> Bool { lock.withLock { open.append(url); all.append(url) }; return true }
        func stop(_ url: URL) { lock.withLock { if let index = open.firstIndex(of: url) { open.remove(at: index) } } }
    }

    private func store() -> HistoryStore {
        HistoryStore(folder: trashFolder.deletingLastPathComponent().appending(path: "History", directoryHint: .isDirectory), keys: keys)
    }

    /// Cleans the synthetic tree and lists what can be restored.
    private func model(_ store: HistoryStore, clean: Bool = true, isEnabled: Bool = true, access: any ScopedAccess = Scopes(),
                       restorer: TrashRestorer = TrashRestorer()) async throws -> RestoreModel {
        if clean {
            let request = ScanRequest(roots: [root], largeFileThreshold: 1_000_000, discoverProjects: true)
            let report = await FileScanEngine().start(request).report
            let plan = try await CleanupPlanner(request: request, apps: NoApps())
                .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
            let result = await CleanupSession(plan: plan, request: request, mode: .moveToTrash, apps: NoApps(),
                                              trash: FolderTrash(folder: trashFolder), journal: CleanupJournal(store: store)).result
            XCTAssertEqual(result.trashed.count, 2)
        }
        let trashFolder = trashFolder!
        let model = RestoreModel(store: store, look: RestoreLook(trash: { _, _ in trashFolder }), startup: { nil },
                                 restorer: restorer, access: access, isEnabled: isEnabled)
        await model.refresh()
        return model
    }

    private func wait(_ model: RestoreModel, for stage: RestoreStage, line: UInt = #line) async {
        for _ in 0..<1_000 where model.stage != stage { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.stage, stage, line: line)
    }

    private func selectAll(_ model: RestoreModel) { model.selected = Set(model.listings.map(\.id)) }
    private func id(_ model: RestoreModel, _ name: String = "Tool.dmg") throws -> RestoreTicket.ID {
        try XCTUnwrap((model.listings + model.items).first { $0.name == name }?.id)
    }

    func testRestoresTheChosenItems() async throws {
        let model = try await model(store())
        XCTAssertEqual(model.listings.count, 2)
        XCTAssertTrue(model.listings.allSatisfy { $0.canRestore && $0.disk != nil && $0.offer.note == nil })
        XCTAssertTrue(model.selected.isEmpty, "Nothing is chosen for the user")
        model.begin()
        XCTAssertEqual(model.stage, .select)
        selectAll(model)
        // A hidden item stays, even though it was chosen.
        model.filter.query = "Tool"
        model.begin()
        await wait(model, for: .result)
        XCTAssertEqual(model.results.count, 1)
        XCTAssertTrue(model.isComplete)
        XCTAssertEqual(try names("Work/Downloads"), ["Tool.dmg"])
        await model.reset()
        XCTAssertEqual(model.listings.map(\.name), ["com.example.video"])
        XCTAssertEqual(model.stage, .select)
    }

    /// The switch for real moves: nothing happens while it is off, by any way.
    func testNothingMovesWhileSwitchedOff() async throws {
        XCTAssertFalse(RestoreModel.movesRealItems)
        XCTAssertFalse(RestoreModel.shared.isEnabled)
        let model = try await model(store(), isEnabled: false)
        selectAll(model)
        XCTAssertEqual(model.chosen.count, 2)
        model.begin()
        await model.retry(try id(model))
        await model.choose(url("Work/Downloads"), for: try id(model))
        XCTAssertEqual(model.stage, .select)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: trashFolder.path).count, 2)
    }

    func testListsNothingWithoutAKey() async throws {
        let locked = HistoryStore(folder: trashFolder.appending(path: "yok"), keys: nil)
        let model = try await model(locked, clean: false)
        XCTAssertFalse(model.isLoading)
        XCTAssertTrue(model.listings.isEmpty)
        XCTAssertEqual(model.store?.state, .keyUnavailable)
    }

    func testConflictWaitsAndNeverOverwrites() async throws {
        let model = try await model(store())
        try write("Work/Downloads/Tool.dmg", 5, byte: 9)
        await model.refresh()
        let tool = try id(model)
        XCTAssertNotNil(model.listings.first { $0.id == tool }?.offer.note)
        model.selected = [tool]
        model.begin()
        await wait(model, for: .conflict)
        for _ in 0..<200 where model.existing == nil { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(model.existing?.size, 5)
        model.draft.choice = .rename
        for name in ["", "a/b", "..", " a"] {
            model.draft.name = name
            XCTAssertNotNil(model.nameProblem)
            await model.decide()
            XCTAssertEqual(model.stage, .conflict)
        }
        model.draft.name = "Araç.dmg"
        await model.decide()
        await wait(model, for: .result)
        XCTAssertEqual(try names("Work/Downloads"), ["Tool.dmg", "Araç.dmg"])
        XCTAssertEqual(try Data(contentsOf: url("Work/Downloads/Tool.dmg")).count, 5)
        XCTAssertEqual(model.results[tool]?.title, "Yeni adla geri alındı")
    }

    /// Both items of a conflict can be looked at, and only exactly these.
    func testLooksAtBothItemsOfAConflict() async throws {
        let scopes = Scopes(), disk = Disk()
        let model = try await model(store(), access: scopes, restorer: TrashRestorer(volumes: disk))
        func refused(_ side: RestoreModel.Side, _ expected: ItemAccess.Refusal, line: UInt = #line) async {
            for purpose in [ItemAccess.Purpose.reveal, .preview] {
                do {
                    _ = try await model.look(at: side, for: purpose)
                    XCTFail("Reddedilmeliydi", line: line)
                } catch { XCTAssertEqual(error as? ItemAccess.Refusal, expected, line: line) }
            }
        }
        await refused(.trashed, .missing)
        let taken = url("Work/Downloads/Tool.dmg"), trashed = trashFolder.appending(path: "Tool.dmg")
        try write("Work/Downloads/Tool.dmg", 5, byte: 9)
        await model.refresh()
        model.selected = [try id(model)]
        model.begin()
        await wait(model, for: .conflict)
        for _ in 0..<200 where model.existing == nil { try? await Task.sleep(for: .milliseconds(5)) }
        for purpose in [ItemAccess.Purpose.reveal, .preview] {
            let existing = try await model.look(at: .existing, for: purpose), other = try await model.look(at: .trashed, for: purpose)
            XCTAssertEqual(try Data(contentsOf: existing.url).count, 5)
            XCTAssertEqual(try Data(contentsOf: other.url).count, 2_500)
            existing.close()
            other.close()
        }
        XCTAssertEqual(model.stage, .conflict, "Looking is no answer")

        // Another disk at the same place.
        disk.become { _ in UUID().uuidString }
        await refused(.existing, .volumeIdentityChanged)
        await refused(.trashed, .volumeIdentityChanged)
        disk.become { SystemVolumeIdentity().volumeID(of: $0) }
        // Other items under the same names. The old ones stay, so that no number is used again.
        for item in [taken, trashed] {
            try FileManager.default.moveItem(at: item, to: item.appendingPathExtension("eski"))
            try Data([1]).write(to: item)
        }
        await refused(.existing, .changed)
        await refused(.trashed, .changed)
        await model.stopAndWait()
        await wait(model, for: .result)
        await refused(.existing, .missing)
        XCTAssertEqual(scopes.stillOpen, [])
    }

    /// The next conflict never starts with the item of the one before.
    func testNextConflictForgetsTheItemBefore() async throws {
        let model = try await model(store())
        try write("Work/Downloads/Tool.dmg", 5)
        try write("Work/Library/Caches/com.example.video/v.cache", 5)
        await model.refresh()
        selectAll(model)
        var atStart: [Bool] = []
        let watch = model.$stage.sink { if $0 == .conflict { atStart.append(model.existing == nil) } }
        defer { watch.cancel() }
        model.begin()
        for count in 1...2 {
            for _ in 0..<1_000 where atStart.count < count || model.existing == nil { try? await Task.sleep(for: .milliseconds(5)) }
            guard case let .conflict(conflict) = model.question?.kind else { return XCTFail("Asks about the name") }
            XCTAssertEqual(model.existing?.target.location, conflict.existing)
            model.draft.choice = .skip
            await model.decide()
        }
        await wait(model, for: .result)
        XCTAssertEqual(atStart, [true, true])
    }

    func testStopLeavesTheRestAndRetryBringsThemBack() async throws {
        let model = try await model(store())
        try write("Work/Downloads/Tool.dmg", 5)
        await model.refresh()
        model.selected = [try id(model)]
        model.begin()
        await wait(model, for: .conflict)
        await model.stopAndWait()
        await wait(model, for: .result)
        let tool = try id(model)
        XCTAssertEqual(model.results[tool], .skipped(.cancelled))
        XCTAssertFalse(model.isStopping)
        try FileManager.default.removeItem(at: url("Work/Downloads/Tool.dmg"))
        await model.retry(tool)
        await wait(model, for: .result)
        XCTAssertEqual(model.results[tool]?.isRestored, true)
        // Done: there is nothing to try again.
        await model.retry(tool)
        XCTAssertEqual(model.stage, .result)
    }

    /// The app quits only once the item that is being moved is in its place and recorded.
    func testQuittingWaitsForTheCurrentItem() async throws {
        let slow = Disk(), store = store()
        let model = try await model(store, restorer: TrashRestorer(volumes: slow))
        slow.become { url in
            Thread.sleep(forTimeInterval: 0.03)
            return SystemVolumeIdentity().volumeID(of: url)
        }
        selectAll(model)
        model.begin()
        for _ in 0..<1_000 where model.active == nil { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(model.isRunning)
        await model.stopAndWait()
        // Refused while anything is still being restored.
        _ = try await store.previewDeletion(of: .day)
        let states = await store.restoreTickets().map(\.state)
        XCTAssertEqual(states.filter { $0 == .restored }.count, 1)
        await wait(model, for: .result)
        XCTAssertEqual(model.successes, 1)
        XCTAssertEqual(model.results.values.filter { $0 == .skipped(.cancelled) }.count, 1)
    }

    func testMovedFolderCanBeChosenAgain() async throws {
        let scopes = Scopes(), model = try await model(store(), access: scopes)
        let tool = try id(model)
        model.selected = [tool]
        // Taken away between the list and the restore.
        try FileManager.default.moveItem(at: url("Work/Downloads"), to: url("Work/Yeni"))
        model.begin()
        await wait(model, for: .result)
        XCTAssertEqual(model.results[tool], .skipped(.originalFolderMissing))
        XCTAssertEqual(model.results[tool]?.asksForFolder, true)

        await model.choose(url("Work/Library"), for: tool)
        XCTAssertEqual(model.refusal[tool], .otherFolder)
        XCTAssertEqual(model.stage, .result, "Not tried with the wrong folder")

        await model.choose(url("Work/Yeni"), for: tool)
        await wait(model, for: .result)
        XCTAssertNil(model.refusal[tool])
        XCTAssertEqual(model.results[tool]?.isRestored, true)
        XCTAssertEqual(try names("Work/Yeni"), ["Tool.dmg"])
        XCTAssertEqual(scopes.started.filter { $0 == url("Work/Yeni") }.count, 2, "For the check and for the restore")
        XCTAssertEqual(scopes.stillOpen, [])
    }

    func testRecreatedFolderNeedsAnAnswer() async throws {
        for agrees in [false, true] {
            if agrees { try tearDownWithError(); try setUpWithError() }
            let model = try await model(store())
            let tool = try id(model)
            model.selected = [tool]
            try recreateDownloads()
            model.begin()
            await wait(model, for: .conflict)
            guard case .folder = model.question?.kind else { return XCTFail("Asks about the folder") }
            // The other kind of answer does nothing.
            await model.decide()
            XCTAssertEqual(model.stage, .conflict)
            await model.answer(useFolder: agrees)
            await wait(model, for: .result)
            XCTAssertEqual(model.results[tool]?.isRestored, agrees)
            XCTAssertEqual(try names("Work/Downloads"), agrees ? ["Tool.dmg"] : [])
        }
    }

    func testItemThatCannotBeRestoredCannotBeChosen() async throws {
        let model = try await model(store())
        XCTAssertEqual(chmod(trashFolder.path, 0), 0)
        defer { chmod(trashFolder.path, 0o700) }
        selectAll(model)
        await model.refresh()
        XCTAssertTrue(model.listings.allSatisfy { !$0.canRestore && $0.offer == .finder })
        XCTAssertTrue(model.selected.isEmpty)
        selectAll(model)
        model.begin()
        XCTAssertEqual(model.stage, .select)
    }

    func testFilter() async throws {
        let model = try await model(store())
        let list = model.listings
        let volume = try XCTUnwrap(list.first?.item.ticket.identity.volumeID)
        XCTAssertEqual(RestoreListFilter(day: Calendar.current.startOfDay(for: Date())).visible(list).count, 2)
        XCTAssertEqual(RestoreListFilter(day: .distantPast).visible(list).count, 0)
        XCTAssertEqual(RestoreListFilter(category: .cache).visible(list).map(\.name), ["com.example.video"])
        XCTAssertEqual(RestoreListFilter(disk: volume).visible(list).count, 2)
        XCTAssertEqual(RestoreListFilter(disk: "başka").visible(list).count, 0)
        XCTAssertEqual(RestoreListFilter(query: "downloads").visible(list).map(\.name), ["Tool.dmg"])
    }

    /// Every answer of the engine has its own text, and none claims a deletion.
    func testEveryReasonHasAText() {
        XCTAssertEqual(Set(RestoreSkipReason.allCases.map(\.title)).count, RestoreSkipReason.allCases.count)
        XCTAssertEqual(Set(RestoreSkipReason.allCases.map(\.detail)).count, RestoreSkipReason.allCases.count)
        for reason in RestoreSkipReason.allCases { XCTAssertFalse(reason.detail.contains("silindi"), reason.rawValue) }
        let refusals: [ItemAccess.Refusal] = [.missing, .changed, .permissionDenied, .unreadable, .volumeIdentityUnavailable,
                                              .volumeIdentityChanged, .notDownloaded]
        XCTAssertEqual(Set(refusals.map(\.message)).count, refusals.count)
        XCTAssertEqual(Set(FolderComparison.Result.allCases.map(\.message)).count, FolderComparison.Result.allCases.count)
    }
}
