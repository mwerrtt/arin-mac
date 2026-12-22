import Foundation

// Data contract for cleanup, shared with the SwiftUI layer. Reasons are
// language-independent codes; the interface turns them into text.
// This release only plans and rehearses (dry run). Nothing is moved or deleted.

/// Why a selected item is left out of a plan or a run.
enum CleanupSkipReason: String, CaseIterable, Hashable, Sendable {
    // Selection
    /// The ID is not part of the scan report.
    case notInReport
    /// Protected, or inside another listed item: never selectable.
    case notSelectable
    /// Inside another selected item, which already covers it.
    case coveredBySelection

    // Identity, checked again on disk
    /// Gone: moved, renamed or deleted since the scan.
    case missing
    /// Something else now sits at the same path.
    case identityChanged
    /// Became a link, or a file became a folder or the other way round.
    case typeChanged
    /// Size or modification date differs from the scan.
    case modified

    // Disk, checked again before planning and right before the move
    /// Its disk has no readable UUID, or shares it with another connected disk.
    case volumeIdentityUnavailable
    /// It is on another disk than during the scan.
    case volumeIdentityChanged

    // Rules, checked again with the current settings
    /// The user added it, or a folder above it, to the protection list.
    case nowExcluded
    /// It, or a folder above it, now matches a protection rule.
    case nowProtected
    /// It sits in a location the app does not manage, such as app containers.
    case unsupportedLocation
    /// No cleanup rule matches it any more (for example a project marker disappeared).
    case noLongerCandidate
    /// Protected or excluded content appeared inside the folder.
    case containsProtectedContent

    // Permissions
    /// The app may not read or move it: something inside is unreadable, a folder
    /// or its parent is not writable, or sticky-bit owner rules forbid it.
    case permissionDenied
    /// The item or its folder carries the locked (immutable) flag.
    case locked
    /// It, or something inside it, could not be read, so it cannot be verified.
    case readFailed

    // Run
    /// The run was stopped before reaching it.
    case cancelled
}

/// Metadata digest of an item, taken when the plan is made: relative paths, file
/// numbers, sizes, modification and status-change times of everything inside.
/// A run compares it again, so a same-size rewrite or a rename inside a folder
/// is caught even when the modification date was set back. No file is read.
struct CleanupFingerprint: Hashable, Sendable {
    let digest: String
}

/// A selected item that passed every check, with its state at scan time.
struct CleanupEntry: Identifiable, Hashable, Sendable {
    let item: ScanItem
    let fingerprint: CleanupFingerprint
    var id: ScanItem.ID { item.id }
}

struct CleanupSkip: Hashable, Sendable {
    let itemID: ScanItem.ID
    /// Nil when the ID is not in the report.
    let location: URL?
    let reason: CleanupSkipReason
}

/// A fixed list of verified items, made from the user's selection. The list does
/// not change after it is made; a run checks every entry once more.
struct CleanupPlan: Identifiable, Sendable {
    let id: UUID
    let scanSessionID: UUID
    let createdAt: Date
    let entries: [CleanupEntry]
    let skipped: [CleanupSkip]

    /// Estimated space to gain. `allocatedSize` is the disk space the entries take
    /// up today. APFS clones and snapshots can make the real gain smaller, so the
    /// interface must present it as an estimate.
    var estimate: ScanReport.Total {
        entries.reduce(into: .zero) { $0.add($1.item) }
    }

    var isEmpty: Bool { entries.isEmpty }
}

enum CleanupMode: String, Hashable, Sendable {
    /// Runs every check and reports what would happen. Changes nothing.
    case dryRun
}

struct CleanupOutcome: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable {
        case wouldMoveToTrash
        case skipped(CleanupSkipReason)
    }

    let item: ScanItem
    let status: Status
    var id: ScanItem.ID { item.id }
}

struct CleanupResult: Sendable {
    let planID: UUID
    let mode: CleanupMode
    /// One outcome per plan entry, in plan order.
    let outcomes: [CleanupOutcome]

    /// Space the entries that passed would free, as an estimate.
    var estimate: ScanReport.Total {
        outcomes.reduce(into: .zero) { total, outcome in
            if outcome.status == .wouldMoveToTrash { total.add(outcome.item) }
        }
    }

    var skipped: [CleanupSkip] {
        outcomes.compactMap { outcome in
            guard case let .skipped(reason) = outcome.status else { return nil }
            return CleanupSkip(itemID: outcome.item.id, location: outcome.item.location, reason: reason)
        }
    }
}

enum CleanupError: Error, Equatable {
    /// Only a completed scan can be planned: a cancelled or failed one is partial.
    case incompleteScan(ScanReport.Completion)
}
