import Foundation

/// Asked while a restore waits. The restore goes on only after an answer or `stop()`.
struct RestoreQuestion: Identifiable, Sendable {
    enum Kind: Sendable {
        /// Another folder is at the original place. Answer with `answer(_:useFolder:)`.
        case folder(RestoreFolderQuestion)
        /// The name is taken. Answer with `answer(_:with:)`.
        case conflict(RestoreConflict)
    }

    let id = UUID()
    let kind: Kind
}

enum RestoreEvent: Sendable {
    case itemStarted(CleanupProgress)
    /// Waits, for as long as it takes. No other item is restored meanwhile.
    case question(RestoreQuestion)
    /// The question is settled, by an answer or by `stop()`.
    case answered(RestoreQuestion.ID)
    case itemFinished(RestoreOutcome, CleanupProgress)
    /// The current item finishes, the rest stay in the Trash as `cancelled`.
    case stopping
    /// Always the last event.
    case finished(RestoreResult)
}

/// One restore with progress, questions and stop, on top of `TrashRestorer`.
///
/// - Stop lets the item that is being moved finish; a rename cannot be left half done. An
///   item that waits for an answer is not moved.
/// - Runs on its own, whether or not a window shows it. It stops when the last reference
///   goes away, so an owner that lives as long as the app must keep it.
/// - To try one item again, start a new session with its record.
final class RestoreSession: Identifiable, Sendable {
    let id = UUID()
    let records: [TrashRecord]
    /// For one reader. Everything is delivered, also what happened before reading started.
    let events: AsyncStream<RestoreEvent>
    private let control: RestoreControl
    private let task: Task<RestoreResult, Never>

    /// - Parameters:
    ///   - store: Holds the saved records. Without it, items that have one stay in the Trash.
    ///   - scopes: Locations the user gave access to. Held until the restore ends.
    init(records: [TrashRecord], store: HistoryStore? = nil, scopes: [URL] = [], restorer: TrashRestorer = TrashRestorer(),
         access: any ScopedAccess = SystemScopedAccess()) {
        let (events, continuation) = AsyncStream<RestoreEvent>.makeStream()
        let control = RestoreControl(continuation: continuation)
        self.records = records
        self.events = events
        self.control = control
        task = Task.detached(priority: .userInitiated) {
            // macOS must neither slow down the app nor end it without asking.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .suddenTerminationDisabled, .automaticTerminationDisabled],
                reason: "Restoring items from the Trash")
            let granted = scopes.filter(access.start)
            defer {
                granted.forEach(access.stop)
                ProcessInfo.processInfo.endActivity(activity)
            }
            let marker = UUID()
            await store?.restoreBegan(marker)
            var restorer = restorer
            if let store {
                restorer.beforeMove = { record in
                    guard let ticket = record.ticket else { return true }
                    return await store.startRestore(ticket)
                }
            }
            let folders = FolderAuthorizer(volumes: restorer.volumes, connected: restorer.connected)
            var progress = CleanupProgress(completedItems: 0, totalItems: records.count, processed: .zero,
                                           total: records.reduce(into: .zero) { $0.add($1.item) }, activeItem: nil)
            var remembered: RestoreDecision.Choice?
            var outcomes: [RestoreOutcome] = []
            for record in records {
                let status: RestoreOutcome.Status
                if await control.isStopping {
                    status = .skipped(.cancelled)
                } else {
                    progress.activeItem = record.item
                    continuation.yield(.itemStarted(progress))
                    status = await restorer.restore(record, folders: folders, remembered: &remembered,
                                                    confirmFolder: { await control.ask($0) }, decide: { await control.ask($0) })
                }
                if let store, let ticket = record.ticket { await store.endRestore(ticket, status) }
                let outcome = RestoreOutcome(record: record, status: status)
                outcomes.append(outcome)
                progress.completedItems += 1
                progress.processed.add(record.item)
                progress.activeItem = nil
                continuation.yield(.itemFinished(outcome, progress))
            }
            let isStopped = outcomes.contains { $0.status == .skipped(.cancelled) }
            let result = RestoreResult(outcomes: outcomes, completion: isStopped ? .stopped : .completed)
            await store?.restoreEnded(marker)
            await control.finish(result)
            return result
        }
    }

    deinit { task.cancel() }

    var result: RestoreResult {
        get async { await task.value }
    }

    /// - Returns: False when the question is not open any more, or is of the other kind.
    @discardableResult
    func answer(_ question: RestoreQuestion.ID, with decision: RestoreDecision) async -> Bool {
        await control.answer(question, .conflict(decision))
    }

    /// Agrees, for this one item, to exactly the folder that the question shows.
    @discardableResult
    func answer(_ question: RestoreQuestion.ID, useFolder: Bool) async -> Bool {
        await control.answer(question, .folder(useFolder))
    }

    func stop() async { await control.stop() }
}

/// The open question and the stop state of one restore.
private actor RestoreControl {
    enum Answer {
        case folder(Bool)
        case conflict(RestoreDecision)
    }

    private struct Waiting {
        let question: RestoreQuestion
        let continuation: CheckedContinuation<Answer?, Never>
    }

    private let continuation: AsyncStream<RestoreEvent>.Continuation
    private var waiting: Waiting?
    private var stopping = false
    private var finished = false

    init(continuation: AsyncStream<RestoreEvent>.Continuation) {
        self.continuation = continuation
    }

    var isStopping: Bool {
        if Task.isCancelled { stop() }
        return stopping
    }

    func ask(_ question: RestoreFolderQuestion) async -> Bool? {
        guard case let .folder(agreed)? = await ask(.folder(question)) else { return nil }
        return agreed
    }

    func ask(_ conflict: RestoreConflict) async -> RestoreDecision? {
        guard case let .conflict(decision)? = await ask(.conflict(conflict)) else { return nil }
        return decision
    }

    /// Nil once the restore is stopping: then nobody is asked any more.
    private func ask(_ kind: RestoreQuestion.Kind) async -> Answer? {
        if isStopping { return nil }
        let question = RestoreQuestion(kind: kind)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { answer in
                guard !stopping else { return answer.resume(returning: nil) }
                waiting = Waiting(question: question, continuation: answer)
                continuation.yield(.question(question))
            }
        } onCancel: {
            Task { await self.stop() }
        }
    }

    func answer(_ id: RestoreQuestion.ID, _ answer: Answer) -> Bool {
        guard let open = waiting, open.question.id == id else { return false }
        switch (open.question.kind, answer) {
        case (.folder, .folder), (.conflict, .conflict): settle(answer)
        case (.folder, .conflict), (.conflict, .folder): return false
        }
        return true
    }

    func stop() {
        guard !finished, !stopping else { return }
        stopping = true
        continuation.yield(.stopping)
        settle(nil)
    }

    func finish(_ result: RestoreResult) {
        finished = true
        continuation.yield(.finished(result))
        continuation.finish()
    }

    private func settle(_ answer: Answer?) {
        guard let open = waiting else { return }
        waiting = nil
        continuation.yield(.answered(open.question.id))
        open.continuation.resume(returning: answer)
    }
}
