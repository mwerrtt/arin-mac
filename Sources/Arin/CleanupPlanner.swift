import Foundation

/// Turns the user's selection into a cleanup plan. Every selected item is checked
/// again on disk, against its scan fingerprint; anything that changed since the
/// scan is left out with a reason.
struct CleanupPlanner: Sendable {
    /// The scan's request with the user's current protection list.
    let request: ScanRequest
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()
    var apps: any RunningApplications = WorkspaceApplications()

    func plan(_ report: ScanReport, selection: Set<ScanItem.ID>) async throws -> CleanupPlan {
        guard report.completion == .completed else { throw CleanupError.incompleteScan(report.completion) }
        var validator = CleanupValidator(request: request, apps: apps)
        validator.volumes = volumes
        let selectable = Set(ScanReport.countable(report.items).map(\.id))
        var skipped: [CleanupSkip] = []

        // Report order keeps the plan stable. Unknown IDs come last.
        let chosen = report.items.filter { selection.contains($0.id) }
        let known = Set(chosen.map(\.id))
        for id in selection.subtracting(known).sorted(by: { $0.rawValue < $1.rawValue }) {
            skipped.append(CleanupSkip(itemID: id, location: nil, reason: .notInReport))
        }

        // Selection checks: only selectable items, and nothing inside another selected item.
        var candidates: [ScanItem] = []
        for item in chosen {
            guard selectable.contains(item.id) else {
                let reason: CleanupSkipReason = item.risk != .protected && !item.isCleanable
                    ? .volumeIdentityUnavailable : .notSelectable
                skipped.append(CleanupSkip(itemID: item.id, location: item.location, reason: reason))
                continue
            }
            candidates.append(item)
        }
        let paths = candidates.map { ScanRules.path($0.location) }
        var entries: [CleanupEntry] = []
        let access = CleanupAccess.start(request)
        defer { CleanupAccess.stop(access) }
        for (index, item) in candidates.enumerated() {
            let path = paths[index]
            let covered = paths.indices.contains { other in
                other != index && paths[other] != path && ScanRules.contains(paths[other], path)
            }
            if covered {
                skipped.append(CleanupSkip(itemID: item.id, location: item.location, reason: .coveredBySelection))
                continue
            }
            try Task.checkCancellation()
            switch validator.check(item) {
            case let .passed(fingerprint):
                entries.append(CleanupEntry(item: item, fingerprint: fingerprint))
            case let .skipped(reason):
                skipped.append(CleanupSkip(itemID: item.id, location: item.location, reason: reason))
            }
            await Task.yield()
        }

        return CleanupPlan(id: UUID(), scanSessionID: report.sessionID, createdAt: Date(),
                           entries: entries, skipped: skipped)
    }
}

/// Runs a plan to the end without controls. Kept for the dry run screens.
struct CleanupRunner: Sendable {
    let request: ScanRequest
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()
    var apps: any RunningApplications = WorkspaceApplications()
    var trash: any TrashService = SystemTrash()

    func run(_ plan: CleanupPlan, mode: CleanupMode = .dryRun) async -> CleanupResult {
        if Task.isCancelled {
            return CleanupResult(planID: plan.id, mode: mode,
                                 outcomes: plan.entries.map { CleanupOutcome(item: $0.item, status: .skipped(.cancelled)) },
                                 completion: .stopped)
        }
        let session = CleanupSession(plan: plan, request: request, mode: mode, apps: apps, trash: trash, volumes: volumes)
        return await withTaskCancellationHandler {
            await session.result
        } onCancel: {
            Task { await session.stop() }
        }
    }
}

/// One cleanup run with progress, pause and stop. Every entry is checked once
/// more right before it is moved, against the plan's fingerprint.
///
/// - Pause lets the current entry finish and waits before the next one.
/// - Resume continues; each remaining entry is checked again right before its move.
/// - Stop lets the current entry finish and marks the rest `cancelled`.
/// - A failed move is reported as `failed`; nothing is ever deleted.
/// - With a journal, nothing is moved without a saved record to restore it from. The app
///   must always pass one; only `--trash-probe`, which restores at once, goes without.
final class CleanupSession: Identifiable, Sendable {
    let id = UUID()
    let plan: CleanupPlan
    let mode: CleanupMode
    let events: AsyncStream<CleanupEvent>
    private let control: CleanupControl
    private let task: Task<CleanupResult, Never>

    init(plan: CleanupPlan, request: ScanRequest, mode: CleanupMode,
         apps: any RunningApplications = WorkspaceApplications(),
         trash: any TrashService = SystemTrash(),
         volumes: any VolumeIdentifying = SystemVolumeIdentity(),
         journal: CleanupJournal? = nil) {
        let (events, continuation) = AsyncStream<CleanupEvent>.makeStream()
        let control = CleanupControl(continuation: continuation)
        self.plan = plan
        self.mode = mode
        self.events = events
        self.control = control
        var checks = CleanupValidator(request: request, apps: apps)
        checks.volumes = volumes
        let validator = checks
        let folders = FolderAuthorizer(volumes: volumes)
        task = Task.detached(priority: .utility) {
            let access = CleanupAccess.start(request)
            defer { CleanupAccess.stop(access) }
            let before = mode == .moveToTrash ? FreeSpace.measure(plan.entries.map(\.item)) : nil
            var progress = CleanupProgress(completedItems: 0, totalItems: plan.entries.count,
                                           processed: .zero, total: plan.estimate, activeItem: nil)
            var outcomes: [CleanupOutcome] = []
            var stopped = false
            // A dry run leaves no trace.
            let journal = mode == .moveToTrash ? journal : nil
            var canRecord = await journal?.begin(plan.entries) ?? true

            for entry in plan.entries {
                if canRecord, !stopped, await !control.waitIfPaused() { stopped = true }
                let status: CleanupOutcome.Status
                if stopped {
                    status = .skipped(.cancelled)
                } else if !canRecord {
                    status = .skipped(.restoreRecordUnavailable)
                } else {
                    progress.activeItem = entry.item
                    continuation.yield(.itemStarted(progress))
                    status = await Self.perform(entry, mode: mode, validator: validator, folders: folders, trash: trash,
                                                journal: journal)
                    canRecord = await journal?.canContinue ?? true
                }
                await journal?.record(status, for: entry.item)
                let outcome = CleanupOutcome(item: entry.item, status: status)
                outcomes.append(outcome)
                progress.completedItems += 1
                progress.processed.add(entry.item)
                progress.activeItem = nil
                continuation.yield(.itemFinished(outcome, progress))
            }

            let after = mode == .moveToTrash ? FreeSpace.measure(plan.entries.map(\.item)) : nil
            let change = FreeSpace.change(from: before, to: after)
            let isPartial = stopped || !canRecord
            await journal?.finish(stopped: isPartial, freeSpaceChange: change)
            let result = CleanupResult(planID: plan.id, mode: mode, outcomes: outcomes,
                                       completion: isPartial ? .stopped : .completed, freeSpaceChange: change,
                                       isSummaryBehind: await journal?.isSummaryBehind ?? false)
            await control.finish(result)
            return result
        }
    }

    deinit { task.cancel() }

    var result: CleanupResult {
        get async { await task.value }
    }

    func pause() async { await control.pause() }
    func resume() async { await control.resume() }
    /// Works while paused, too.
    func stop() async { await control.stop() }

    private static func perform(_ entry: CleanupEntry, mode: CleanupMode, validator: CleanupValidator,
                                folders: FolderAuthorizer, trash: any TrashService,
                                journal: CleanupJournal?) async -> CleanupOutcome.Status {
        // No record for an item that would not be moved anyway.
        if journal != nil, let reason = validator.check(entry.item, expected: entry.fingerprint).reason {
            return .skipped(reason)
        }
        // Before the final check, so that nothing comes between that check and the move. If
        // the folder is replaced in between, a restore finds another folder and asks.
        let folder = await folders.place(of: entry.item.location.deletingLastPathComponent())
        if let journal, let folder, await !journal.willMove(entry.item, from: folder) {
            return .skipped(.restoreRecordUnavailable)
        }
        // Complete again: writing the record took time. Against the plan, not the check above,
        // or a change between the two would pass.
        if let reason = validator.check(entry.item, expected: entry.fingerprint).reason {
            await journal?.wasNotMoved(entry.item)
            return .skipped(reason)
        }
        // Without it, a restore could not tell the folder from another one at its place.
        guard let folder else { return .skipped(.readFailed) }
        switch mode {
        case .dryRun:
            return .wouldMoveToTrash
        case .moveToTrash:
            do {
                let trashed = try trash.moveToTrash(entry.item.location)
                var record = TrashRecord(item: entry.item, original: entry.item.location,
                                         trashed: trashed, movedAt: Date(), folder: folder,
                                         fingerprint: try? ItemFingerprint.ofTrashed(trashed).get())
                record.ticket = await journal?.didMove(record)
                return .movedToTrash(record)
            } catch {
                // Never fall back to deleting: the item stays where it is.
                await journal?.moveFailed(entry.item)
                return .failed(CleanupFailure(error))
            }
        }
    }
}

/// Pause and stop state of one cleanup session.
actor CleanupControl {
    private let continuation: AsyncStream<CleanupEvent>.Continuation
    private var paused = false
    private var stopping = false
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(continuation: AsyncStream<CleanupEvent>.Continuation) {
        self.continuation = continuation
    }

    func pause() {
        guard !finished, !stopping, !paused else { return }
        paused = true
        continuation.yield(.paused)
    }

    func resume() {
        guard !finished, !stopping, paused else { return }
        paused = false
        continuation.yield(.resumed)
        wake()
    }

    func stop() {
        guard !finished, !stopping else { return }
        stopping = true
        paused = false
        continuation.yield(.stopping)
        wake()
    }

    /// Waits while paused. False once the session is stopping or its task is cancelled.
    func waitIfPaused() async -> Bool {
        while paused, !stopping, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters.append($0) }
            } onCancel: {
                Task { await self.stop() }
            }
        }
        if Task.isCancelled { stop() }
        return !stopping
    }

    func finish(_ result: CleanupResult) {
        guard !finished else { return }
        finished = true
        continuation.yield(.finished(result))
        continuation.finish()
        wake()
    }

    private func wake() {
        let waiting = waiters
        waiters.removeAll()
        waiting.forEach { $0.resume() }
    }
}

/// Holds security-scoped access to the scanned locations while cleanup runs.
enum CleanupAccess {
    static func start(_ request: ScanRequest) -> [URL] {
        (request.roots + request.projects).filter { $0.startAccessingSecurityScopedResource() }
    }

    static func stop(_ granted: [URL]) {
        granted.forEach { $0.stopAccessingSecurityScopedResource() }
    }
}
