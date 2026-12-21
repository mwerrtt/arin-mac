import Foundation

/// Starts scans. Every call returns a new, independent session: sessions never
/// share events or results.
protocol ScanEngine: Sendable {
    func start(_ request: ScanRequest) -> ScanSession
}

enum ScanEvent: Sendable {
    /// Counts only. The growing item list arrives once, in `finished`.
    case progress(ScanProgress)
    case issue(ScanIssue)
    case paused
    case resumed
    /// Always the last event of a session.
    case finished(ScanReport)
}

/// One scan. Read `events` for progress, or await `report` for the result.
final class ScanSession: Identifiable, Sendable {
    let id: UUID
    let request: ScanRequest
    let events: AsyncStream<ScanEvent>
    private let run: ScanRun
    private let task: Task<ScanReport, Never>

    /// - Parameter work: The scanner. It reports through `ScanRun` and calls
    ///   `checkpoint()` between items so that pause and cancel take effect.
    init(request: ScanRequest, totalItems: Int? = nil,
         progressInterval: Duration = .milliseconds(100),
         work: @escaping @Sendable (ScanRun) async throws -> Void) {
        let id = UUID()
        let (events, continuation) = AsyncStream<ScanEvent>.makeStream()
        let run = ScanRun(sessionID: id, totalItems: totalItems,
                          progressInterval: progressInterval, continuation: continuation)
        self.id = id
        self.request = request
        self.events = events
        self.run = run
        task = Task.detached(priority: .utility) {
            let completion: ScanReport.Completion
            do {
                try await work(run)
                completion = await run.isCancelled ? .cancelled : .completed
            } catch {
                let cancelled = await run.isCancelled
                completion = (cancelled || error is CancellationError) ? .cancelled : .failed
            }
            return await run.finish(completion)
        }
    }

    deinit { task.cancel() }

    /// The final report. A cancelled scan reports `.cancelled`, never `.completed`.
    var report: ScanReport {
        get async { await task.value }
    }

    func pause() async { await run.pause() }
    func resume() async { await run.resume() }
    /// Works while paused, too.
    func cancel() async {
        await run.cancel()
        task.cancel()
    }
}

/// The state of one running session, shared with its scanner.
actor ScanRun {
    let sessionID: UUID
    private let totalItems: Int?
    private let progressInterval: Duration
    private let continuation: AsyncStream<ScanEvent>.Continuation
    private let clock = ContinuousClock()
    private let started: ContinuousClock.Instant
    private var pausedAt: ContinuousClock.Instant?
    private var pausedTotal = Duration.zero
    private var lastProgress: ContinuousClock.Instant?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var items: [ScanItem] = []
    private var issues: [ScanIssue] = []
    private var processed = 0
    private var category: ScanCategory?
    private var finished = false
    private(set) var isCancelled = false

    init(sessionID: UUID, totalItems: Int?, progressInterval: Duration,
         continuation: AsyncStream<ScanEvent>.Continuation) {
        self.sessionID = sessionID
        self.totalItems = totalItems
        self.progressInterval = progressInterval
        self.continuation = continuation
        started = clock.now
    }

    var isPaused: Bool { pausedAt != nil }

    private var elapsed: Duration {
        (pausedAt ?? clock.now) - started - pausedTotal
    }

    // MARK: Control

    func pause() {
        guard !finished, !isCancelled, pausedAt == nil else { return }
        pausedAt = clock.now
        continuation.yield(.paused)
    }

    func resume() {
        guard !finished, !isCancelled, let pausedAt else { return }
        pausedTotal += clock.now - pausedAt
        self.pausedAt = nil
        continuation.yield(.resumed)
        wakeWaiters()
    }

    func cancel() {
        guard !finished, !isCancelled else { return }
        isCancelled = true
        if let pausedAt {
            pausedTotal += clock.now - pausedAt
            self.pausedAt = nil
        }
        wakeWaiters()
    }

    private func wakeWaiters() {
        let waiting = waiters
        waiters.removeAll()
        waiting.forEach { $0.resume() }
    }

    // MARK: Scanner side

    /// Call between items. Suspends while paused and throws once cancelled.
    func checkpoint() async throws {
        while pausedAt != nil, !isCancelled, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters.append($0) }
            } onCancel: {
                Task { await self.cancel() }
            }
        }
        if Task.isCancelled { cancel() }
        if isCancelled { throw CancellationError() }
    }

    func begin(_ category: ScanCategory?) {
        self.category = category
        emitProgress(force: true)
    }

    func record(_ item: ScanItem) {
        guard !isCancelled, !finished else { return }
        items.append(item)
        processed += 1
        emitProgress()
    }

    func record(_ issue: ScanIssue) {
        guard !isCancelled, !finished else { return }
        issues.append(issue)
        processed += 1
        continuation.yield(.issue(issue))
        emitProgress()
    }

    /// Counts inspected entries that produced no item, such as ignored files.
    func skip(_ count: Int = 1) {
        guard !isCancelled, !finished, count > 0 else { return }
        processed += count
        emitProgress()
    }

    private func emitProgress(force: Bool = false) {
        let now = clock.now
        if !force, let lastProgress, now - lastProgress < progressInterval { return }
        lastProgress = now
        continuation.yield(.progress(ScanProgress(processedItems: processed, activeCategory: category,
                                                  elapsed: elapsed, totalItems: totalItems)))
    }

    func finish(_ completion: ScanReport.Completion) -> ScanReport {
        if let pausedAt {
            pausedTotal += clock.now - pausedAt
            self.pausedAt = nil
        }
        let report = ScanReport(sessionID: sessionID, items: items, issues: issues,
                                completion: completion, elapsed: elapsed)
        if !finished {
            finished = true
            if completion == .completed { emitProgress(force: true) }
            continuation.yield(.finished(report))
            continuation.finish()
            wakeWaiters()
        }
        return report
    }
}
