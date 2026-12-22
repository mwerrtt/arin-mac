import Foundation

/// Starts self-tests. Every call returns a new, independent session.
protocol SelfTestEngine: Sendable {
    /// Checks run one after the other, in the order of `SelfTestID`.
    func start(_ checks: Set<SelfTestID>) -> SelfTestSession
}

extension SelfTestEngine {
    func start() -> SelfTestSession { start(Set(SelfTestID.allCases)) }
}

/// One run. Keep a reference while it runs: releasing the session stops it.
final class SelfTestSession: Identifiable, Sendable {
    typealias Check = @Sendable (SelfTestID) async -> (outcome: SelfTestResult.Outcome, cleanedUp: Bool)

    let id = UUID()
    /// For a single listener.
    let events: AsyncStream<SelfTestEvent>
    private let task: Task<SelfTestReport, Never>

    init(_ checks: Set<SelfTestID>, perform: @escaping Check) {
        let (events, continuation) = AsyncStream<SelfTestEvent>.makeStream()
        self.events = events
        let ordered = SelfTestID.allCases.filter(checks.contains)
        task = Task.detached(priority: .utility) {
            let clock = ContinuousClock()
            let date = Date(), started = clock.now
            var results: [SelfTestResult] = []
            var cleanedUp = true
            continuation.yield(.started(ordered))
            for check in ordered {
                var result = SelfTestResult(id: check, outcome: .cancelled, duration: .zero)
                if !Task.isCancelled {
                    continuation.yield(.checkStarted(check))
                    let start = clock.now
                    var (outcome, removed) = await perform(check)
                    cleanedUp = cleanedUp && removed
                    // A check that was cut short says nothing about the app.
                    if Task.isCancelled, outcome != .passed { outcome = .cancelled }
                    result = SelfTestResult(id: check, outcome: outcome, duration: clock.now - start)
                }
                results.append(result)
                continuation.yield(.checkFinished(result))
            }
            let report = SelfTestReport(startedAt: date, duration: clock.now - started,
                                        results: results, cleanedUp: cleanedUp)
            continuation.yield(.finished(report))
            continuation.finish()
            return report
        }
    }

    deinit { task.cancel() }

    var report: SelfTestReport {
        get async { await task.value }
    }

    /// The current check ends first; the rest is reported as `cancelled`.
    func cancel() { task.cancel() }
}

/// Runs the real services, each check in a temporary folder of its own.
struct LocalSelfTestEngine: SelfTestEngine {
    var base = FileManager.default.temporaryDirectory
    /// Replaced in tests, to prove that a faulty scanner is noticed.
    var scanner: SelfTestChecks.Scanner = { FileScanEngine(didList: $1, volumes: $0) }

    func start(_ checks: Set<SelfTestID>) -> SelfTestSession {
        let base = base, scanner = scanner
        return SelfTestSession(checks) { check in
            let workspace: SelfTestWorkspace
            do { workspace = try SelfTestWorkspace(in: base) } catch {
                return (.failed(SelfTestFailure(error, reason: .workspaceUnavailable)), true)
            }
            let outcome: SelfTestResult.Outcome
            do {
                try await SelfTestChecks(files: workspace, scanner: scanner).run(check)
                outcome = .passed
            } catch {
                outcome = .failed(SelfTestFailure(error))
            }
            return (outcome, workspace.remove())
        }
    }
}

/// Made-up results for building the interface. Touches no file.
struct SampleSelfTestEngine: SelfTestEngine {
    var stepDelay: Duration = .milliseconds(350)
    var failing: Set<SelfTestID> = []

    func start(_ checks: Set<SelfTestID>) -> SelfTestSession {
        let delay = stepDelay, failing = failing
        return SelfTestSession(checks) { check in
            do { try await Task.sleep(for: delay) } catch { return (.cancelled, true) }
            return (failing.contains(check) ? .failed(.unexpected("sample failure")) : .passed, true)
        }
    }
}
