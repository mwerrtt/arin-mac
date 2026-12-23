import XCTest
@testable import Arin

/// Progress, questions and stop of a restore.
final class RestoreSessionTests: RestoreTestCase {
    /// Three files from Downloads, in a fixed order.
    private func three() async throws -> [TrashRecord] {
        try write("Work/Downloads/A.dmg", 1_000)
        try write("Work/Downloads/B.dmg", 1_200)
        let moved = try await moveToTrash().trashed
        return try ["A.dmg", "B.dmg", "Tool.dmg"].map { name in
            try XCTUnwrap(moved.first { $0.original.lastPathComponent == name })
        }
    }

    /// A restore that never ends would otherwise block the whole test run.
    private func timeLimit() -> Task<Void, Error> {
        Task.detached {
            try await Task.sleep(for: .seconds(20))
            fatalError("The restore did not end")
        }
    }

    /// Reads all events; `react` may answer or stop.
    private func run(_ session: RestoreSession, react: (RestoreEvent) async -> Void = { _ in }) async -> [String] {
        let limit = timeLimit()
        defer { limit.cancel() }
        var log: [String] = []
        for await event in session.events {
            switch event {
            case let .itemStarted(progress):
                log.append("started \(progress.activeItem?.location.lastPathComponent ?? "-") \(progress.completedItems)/\(progress.totalItems)")
            case let .question(question):
                switch question.kind {
                case .folder: log.append("folder?")
                case let .conflict(conflict): log.append(conflict.problem == nil ? "name?" : "name again?")
                }
            case .answered: log.append("answered")
            case let .itemFinished(outcome, progress):
                log.append("finished \(outcome.record.original.lastPathComponent) \(progress.completedItems)/\(progress.totalItems)")
            case .stopping: log.append("stopping")
            case .finished: log.append("end")
            }
            await react(event)
        }
        return log
    }

    func testEveryItemIsReportedInOrder() async throws {
        let records = try await three()
        let session = RestoreSession(records: records)
        var last: CleanupProgress?
        let log = await run(session) { if case let .itemFinished(_, progress) = $0 { last = progress } }
        XCTAssertEqual(log, ["started A.dmg 0/3", "finished A.dmg 1/3", "started B.dmg 1/3", "finished B.dmg 2/3",
                             "started Tool.dmg 2/3", "finished Tool.dmg 3/3", "end"])
        XCTAssertEqual(last?.processed, last?.total)
        XCTAssertEqual(last?.total.logicalSize, 4_700)
        XCTAssertEqual(last?.fractionCompleted, 1)
        let result = await session.result
        XCTAssertEqual(result.completion, .completed)
        XCTAssertEqual(result.outcomes.map(\.status), records.map { .restored($0.original) })
    }

    func testNothingToRestoreEndsAtOnce() async {
        let session = RestoreSession(records: [])
        let log = await run(session)
        XCTAssertEqual(log, ["end"])
        let result = await session.result
        XCTAssertEqual(result.completion, .completed)
    }

    func testQuestionsWaitForTheirAnswers() async throws {
        let records = try await three()
        try recreateDownloads()
        try write("Work/Downloads/A.dmg", 10, byte: 1)
        let session = RestoreSession(records: [records[0]])
        var wrong: [Bool] = []
        let log = await run(session) { event in
            guard case let .question(question) = event else { return }
            switch question.kind {
            case let .folder(asked):
                XCTAssertEqual(asked.comparison.result, .recreated)
                // Neither the other kind of answer nor one to another question counts.
                wrong.append(await session.answer(question.id, with: RestoreDecision(choice: .keepBoth)))
                wrong.append(await session.answer(UUID(), useFolder: true))
                let accepted = await session.answer(question.id, useFolder: true)
                XCTAssertTrue(accepted)
                wrong.append(await session.answer(question.id, useFolder: true))
            case let .conflict(conflict):
                let existing = await conflict.readExisting()
                XCTAssertEqual(existing?.size, 10)
                XCTAssertEqual(existing?.isDirectory, false)
                let taken = conflict.problem == nil
                let accepted = await session.answer(question.id, with: RestoreDecision(choice: .rename(taken ? "A.dmg" : "Yeni.dmg")))
                XCTAssertTrue(accepted)
            }
        }
        XCTAssertEqual(wrong, [false, false, false])
        XCTAssertEqual(log, ["started A.dmg 0/1", "folder?", "answered", "name?", "answered", "name again?", "answered",
                             "finished A.dmg 1/1", "end"])
        let status = await session.result.outcomes.first?.status
        XCTAssertEqual(status, .restoredAsCopy(url("Work/Downloads/Yeni.dmg")))
        XCTAssertEqual(try Data(contentsOf: url("Work/Downloads/A.dmg")), Data(repeating: 1, count: 10), "Not overwritten")
    }

    func testStopEndsAnOpenQuestionAndKeepsTheRestInTheTrash() async throws {
        let records = try await three()
        try write("Work/Downloads/B.dmg", 10)
        let session = RestoreSession(records: records)
        var late: Bool?
        let log = await run(session) { event in
            guard case let .question(question) = event else { return }
            await session.stop()
            late = await session.answer(question.id, with: RestoreDecision(choice: .keepBoth))
        }
        XCTAssertEqual(late, false, "An answer after the stop moves nothing")
        XCTAssertEqual(log, ["started A.dmg 0/3", "finished A.dmg 1/3", "started B.dmg 1/3", "name?", "stopping", "answered",
                             "finished B.dmg 2/3", "finished Tool.dmg 3/3", "end"])
        let result = await session.result
        XCTAssertEqual(result.completion, .stopped)
        XCTAssertEqual(result.outcomes.map(\.status), [.restored(records[0].original), .skipped(.cancelled), .skipped(.cancelled)])
        XCTAssertTrue(records.dropFirst().allSatisfy(isInTrash))
        XCTAssertEqual(try names("Work/Downloads"), ["A.dmg", "B.dmg"])
    }

    func testStopEndsAnOpenFolderQuestion() async throws {
        let records = try await three()
        try recreateDownloads()
        let session = RestoreSession(records: records)
        _ = await run(session) { if case .question = $0 { await session.stop() } }
        let result = await session.result
        XCTAssertTrue(result.outcomes.allSatisfy { $0.status == .skipped(.cancelled) })
        XCTAssertEqual(try names("Work/Downloads"), [])
    }

    /// Stops while an item is being checked, before it is moved.
    private func stopDuring(_ record: TrashRecord, of records: [TrashRecord]) async -> (RestoreSession, [String]) {
        final class Box: @unchecked Sendable { var session: RestoreSession?; var done = false }
        let disk = Disk(), box = Box(), ready = DispatchSemaphore(value: 0)
        disk.become { url in
            if url == record.trashed, !box.done {
                box.done = true
                ready.wait()
                let stopped = DispatchSemaphore(value: 0)
                Task.detached { await box.session?.stop(); stopped.signal() }
                stopped.wait()
            }
            return SystemVolumeIdentity().volumeID(of: url)
        }
        let session = RestoreSession(records: records, restorer: TrashRestorer(volumes: disk))
        box.session = session
        ready.signal()
        let log = await run(session)
        box.session = nil
        return (session, log)
    }

    func testItemInProgressFinishesAfterStop() async throws {
        let records = try await three()
        let (session, log) = await stopDuring(records[1], of: records)
        XCTAssertEqual(log, ["started A.dmg 0/3", "finished A.dmg 1/3", "started B.dmg 1/3", "stopping",
                             "finished B.dmg 2/3", "finished Tool.dmg 3/3", "end"])
        let result = await session.result
        XCTAssertEqual(result.outcomes.map(\.status),
                       [.restored(records[0].original), .restored(records[1].original), .skipped(.cancelled)])
        XCTAssertTrue(isInTrash(records[2]))
    }

    func testNothingIsAskedAfterStop() async throws {
        let records = try await three()
        try write("Work/Downloads/B.dmg", 10)
        let (session, log) = await stopDuring(records[1], of: records)
        XCTAssertFalse(log.contains("name?"))
        let result = await session.result
        XCTAssertEqual(result.outcomes[1].status, .skipped(.cancelled))
        XCTAssertTrue(isInTrash(records[1]))
    }

    func testLosingTheLastReferenceStopsIt() async throws {
        let records = try await three()
        try write("Work/Downloads/A.dmg", 10)
        var session: RestoreSession? = RestoreSession(records: records)
        let limit = timeLimit()
        defer { limit.cancel() }
        let events = try XCTUnwrap(session).events
        var result: RestoreResult?
        for await event in events {
            if case .question = event { session = nil }
            if case let .finished(value) = event { result = value }
        }
        XCTAssertNil(session)
        XCTAssertEqual(result?.completion, .stopped)
        XCTAssertTrue(records.allSatisfy(isInTrash))
    }

    func testOneItemCanBeTriedAgain() async throws {
        let records = try await three()
        try write("Work/Downloads/A.dmg", 10)
        try write("Work/Downloads/B.dmg", 10)
        let first = RestoreSession(records: records)
        _ = await run(first) { event in
            guard case let .question(question) = event else { return }
            await first.answer(question.id, with: RestoreDecision(choice: .skip, applyToAll: true))
        }
        let skipped = await first.result.outcomes[1]
        XCTAssertEqual(skipped.status, .skipped(.conflictSkipped))
        XCTAssertTrue(skipped.status.canRetry)

        // The earlier "apply to all" is over: the item is asked about again.
        let second = RestoreSession(records: [skipped.record])
        let log = await run(second) { event in
            guard case let .question(question) = event else { return }
            await second.answer(question.id, with: RestoreDecision(choice: .keepBoth))
        }
        XCTAssertTrue(log.contains("name?"))
        let result = await second.result
        XCTAssertEqual(result.outcomes.map(\.status), [.restoredAsCopy(url("Work/Downloads/B 2.dmg"))])
        XCTAssertTrue(isInTrash(records[0]), "Only the chosen item")
    }

    func testOnlyHopelessItemsCannotBeTriedAgain() {
        let hopeless: Set<RestoreSkipReason> = [.notInTrash, .identityChanged, .modified, .fingerprintUnavailable]
        for reason in RestoreSkipReason.allCases {
            XCTAssertEqual(RestoreOutcome.Status.skipped(reason).canRetry, !hopeless.contains(reason), reason.rawValue)
        }
        XCTAssertTrue(RestoreOutcome.Status.failed(.other).canRetry)
        XCTAssertFalse(RestoreOutcome.Status.restored(url("a")).canRetry)
    }

    func testGrantedLocationsAreHeldUntilTheEnd() async throws {
        final class Access: ScopedAccess, @unchecked Sendable {
            private let lock = NSLock()
            private var log: [String] = []
            var calls: [String] { lock.withLock { log } }
            func start(_ url: URL) -> Bool { lock.withLock { log.append("start " + url.lastPathComponent) }; return url.lastPathComponent != "no" }
            func stop(_ url: URL) { lock.withLock { log.append("stop " + url.lastPathComponent) } }
        }
        let records = try await three(), access = Access()
        let session = RestoreSession(records: records, scopes: [url("Work"), url("no")], access: access)
        _ = await session.result
        XCTAssertEqual(access.calls, ["start Work", "start no", "stop Work"])
    }

    /// The simple call without a session honours cancellation, too.
    func testCancelledTaskLeavesTheRestInTheTrash() async throws {
        let records = try await three()
        try write("Work/Downloads/A.dmg", 10)
        let result = await Task {
            await TrashRestorer().restore(records) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return RestoreDecision(choice: .keepBoth)
            }
        }.value
        XCTAssertEqual(result.outcomes.map(\.status),
                       [.restoredAsCopy(url("Work/Downloads/A 2.dmg")), .skipped(.cancelled), .skipped(.cancelled)])
        XCTAssertEqual(result.completion, .stopped)
    }
}
