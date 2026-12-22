import Foundation

/// Turns the user's selection into a cleanup plan. Every selected item is checked
/// again on disk; anything that changed since the scan is left out with a reason.
struct CleanupPlanner: Sendable {
    /// The scan's request with the user's current protection list.
    let request: ScanRequest
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()

    func plan(_ report: ScanReport, selection: Set<ScanItem.ID>) async throws -> CleanupPlan {
        guard report.completion == .completed else { throw CleanupError.incompleteScan(report.completion) }
        var validator = CleanupValidator(request: request)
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
            switch CleanupAccess.with(request, { validator.check(item) }) {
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

/// Carries out a plan. Every entry is checked once more right before its action,
/// against the fingerprint taken for the plan. Only `dryRun` exists in this
/// release: nothing is moved or deleted.
struct CleanupRunner: Sendable {
    let request: ScanRequest
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()

    func run(_ plan: CleanupPlan, mode: CleanupMode = .dryRun) async -> CleanupResult {
        var validator = CleanupValidator(request: request)
        validator.volumes = volumes
        var outcomes: [CleanupOutcome] = []
        for entry in plan.entries {
            guard !Task.isCancelled else {
                outcomes.append(CleanupOutcome(item: entry.item, status: .skipped(.cancelled)))
                continue
            }
            if let reason = CleanupAccess.with(request, {
                validator.check(entry.item, expected: entry.fingerprint).reason
            }) {
                outcomes.append(CleanupOutcome(item: entry.item, status: .skipped(reason)))
                continue
            }
            switch mode {
            case .dryRun:
                outcomes.append(CleanupOutcome(item: entry.item, status: .wouldMoveToTrash))
            }
            await Task.yield()
        }
        return CleanupResult(planID: plan.id, mode: mode, outcomes: outcomes)
    }
}

/// Holds security-scoped access to the scanned locations while a check runs.
enum CleanupAccess {
    static func with<T>(_ request: ScanRequest, _ body: () -> T) -> T {
        let granted = (request.roots + request.projects).filter { $0.startAccessingSecurityScopedResource() }
        defer { granted.forEach { $0.stopAccessingSecurityScopedResource() } }
        return body()
    }
}
