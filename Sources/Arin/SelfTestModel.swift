import Foundation

// Data contract between the self-test service and the SwiftUI layer.
// The checks run the app's own services on made-up files in a temporary folder.
// They never look at the user's files, history or Trash. Results hold only codes
// and fixed texts from the source, never a path or a file name.

enum SelfTestArea: String, CaseIterable, Hashable, Sendable {
    case scan, cleanup, history, diskMap
}

/// Every check, in the order it runs.
enum SelfTestID: String, CaseIterable, Hashable, Sendable {
    // Scan
    case scanFindsCandidates
    case scanProtectsItems
    case scanIgnoresLinks
    case scanStopsOnCancel
    // Cleanup. Plans and dry runs only: nothing is moved.
    case dryRunChangesNothing
    case planSkipsChangedItems
    case planHonoursNewProtection
    case planRefusesPartialScan
    case runSkipsLateChanges
    case cleanupSkipsUnverifiedDisk
    // History
    case historySurvivesRelaunch
    case historyMarksInterruptedRun
    case historySetsDamagedFileAside
    case historyHoldsNoNames
    // Disk map
    case mapFillsCapacity
    case mapHidesProtectedContents

    var area: SelfTestArea {
        switch self {
        case .scanFindsCandidates, .scanProtectsItems, .scanIgnoresLinks, .scanStopsOnCancel: .scan
        case .dryRunChangesNothing, .planSkipsChangedItems, .planHonoursNewProtection, .planRefusesPartialScan,
             .runSkipsLateChanges, .cleanupSkipsUnverifiedDisk: .cleanup
        case .historySurvivesRelaunch, .historyMarksInterruptedRun, .historySetsDamagedFileAside,
             .historyHoldsNoNames: .history
        case .mapFillsCapacity, .mapHidesProtectedContents: .diskMap
        }
    }
}

struct SelfTestFailure: Error, Hashable, Sendable {
    enum Reason: String, Hashable, Sendable {
        /// The service answered, but not as it should: a fault in the app.
        case unexpectedResult
        /// The temporary folder could not be prepared, so nothing was checked.
        case workspaceUnavailable
        /// The system refused something in the middle of a check.
        case systemError
    }

    let reason: Reason
    /// For a bug report, in English: the expectation that was not met, or an error code.
    let detail: String

    /// Takes a `StaticString`, so a path or a file name cannot end up in a result.
    static func unexpected(_ expectation: StaticString) -> SelfTestFailure {
        SelfTestFailure(reason: .unexpectedResult, detail: "\(expectation)")
    }

    /// Keeps the error's code and drops its text, which often holds a path.
    init(_ error: Error, reason: Reason = .systemError) {
        if let failure = error as? SelfTestFailure {
            self = failure
        } else {
            let error = error as NSError
            self.init(reason: reason, detail: "\(error.domain) \(error.code)")
        }
    }

    private init(reason: Reason, detail: String) {
        self.reason = reason
        self.detail = detail
    }
}

struct SelfTestResult: Identifiable, Hashable, Sendable {
    enum Outcome: Hashable, Sendable {
        case passed
        case failed(SelfTestFailure)
        /// The user stopped the run before this check was done.
        case cancelled
    }

    let id: SelfTestID
    let outcome: Outcome
    let duration: Duration
}

struct SelfTestReport: Sendable {
    let startedAt: Date
    let duration: Duration
    /// One result per requested check, in order.
    let results: [SelfTestResult]
    /// False when a temporary folder could not be removed. It holds made-up files only.
    let cleanedUp: Bool

    var failed: [SelfTestResult] {
        results.filter { if case .failed = $0.outcome { true } else { false } }
    }
    var isCancelled: Bool { results.contains { $0.outcome == .cancelled } }
    /// True only when every requested check ran and passed.
    var allPassed: Bool { !results.isEmpty && results.allSatisfy { $0.outcome == .passed } }
}

enum SelfTestEvent: Sendable {
    case started([SelfTestID])
    case checkStarted(SelfTestID)
    case checkFinished(SelfTestResult)
    /// Always the last event, after a cancel as well.
    case finished(SelfTestReport)
}
