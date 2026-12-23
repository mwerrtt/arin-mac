import Foundation

// Data contract for cleanup, shared with the SwiftUI layer. Reasons are
// language-independent codes; the interface turns them into text.
// Items are only ever moved to the Trash, never deleted. When a move fails,
// the item stays where it is.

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

    /// The app that owns it is running (for example Xcode for DerivedData).
    case ownerAppRunning

    // Run
    /// The run was stopped before reaching it.
    case cancelled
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
    /// Moves every entry that passes its final check to the Trash.
    case moveToTrash
}

/// Why a move to the Trash failed. The item is left where it was.
enum CleanupFailure: String, Hashable, Sendable {
    case permissionDenied
    /// The volume has no Trash, such as some network or external disks.
    case trashUnavailable
    case notFound
    case other
}

/// An item that was moved to the Trash: what restoring it needs.
struct TrashRecord: Identifiable, Hashable, Sendable {
    let item: ScanItem
    /// Where it was before the move.
    let original: URL
    /// Where it is in the Trash. macOS renames it there if the name is taken.
    let trashed: URL
    let movedAt: Date
    var id: ScanItem.ID { item.id }
}

struct CleanupOutcome: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable {
        case wouldMoveToTrash
        case movedToTrash(TrashRecord)
        case skipped(CleanupSkipReason)
        case failed(CleanupFailure)
    }

    let item: ScanItem
    let status: Status
    var id: ScanItem.ID { item.id }
}

/// Sent after every change, so the interface never has to add things up itself.
struct CleanupProgress: Hashable, Sendable {
    /// Entries finished so far, whatever their outcome.
    var completedItems: Int
    var totalItems: Int
    /// Sizes of the finished entries.
    var processed: ScanReport.Total
    /// Sizes of all plan entries.
    var total: ScanReport.Total
    /// The entry being checked or moved, if any.
    var activeItem: ScanItem?

    var fractionCompleted: Double {
        totalItems == 0 ? 1 : Double(completedItems) / Double(totalItems)
    }
}

enum CleanupEvent: Sendable {
    case itemStarted(CleanupProgress)
    case itemFinished(CleanupOutcome, CleanupProgress)
    /// The current entry finished and the session waits before the next one.
    case paused
    /// Remaining entries are checked again, each right before its move.
    case resumed
    /// The current entry finishes, the rest become `cancelled`.
    case stopping
    /// Always the last event.
    case finished(CleanupResult)
}

struct CleanupResult: Sendable {
    enum Completion: String, Hashable, Sendable {
        case completed
        /// Stopped by the user: a partial result.
        case stopped
    }

    let planID: UUID
    let mode: CleanupMode
    /// One outcome per plan entry, in plan order.
    let outcomes: [CleanupOutcome]
    var completion: Completion = .completed
    /// Measured change of free space on the affected volumes, in bytes, without
    /// purgeable space. Nil in a dry run or when it could not be measured.
    /// Moving to the Trash frees space only once the Trash is emptied, so this is
    /// usually close to zero. It is never mixed with the selected or moved sizes.
    var freeSpaceChange: Int64? = nil

    /// Dry run: space the entries that passed would free, as an estimate.
    var estimate: ScanReport.Total {
        outcomes.reduce(into: .zero) { total, outcome in
            if outcome.status == .wouldMoveToTrash { total.add(outcome.item) }
        }
    }

    /// Sizes of the entries moved to the Trash.
    var moved: ScanReport.Total {
        trashed.reduce(into: .zero) { $0.add($1.item) }
    }

    var trashed: [TrashRecord] {
        outcomes.compactMap { outcome in
            guard case let .movedToTrash(record) = outcome.status else { return nil }
            return record
        }
    }

    var skipped: [CleanupSkip] {
        outcomes.compactMap { outcome in
            guard case let .skipped(reason) = outcome.status else { return nil }
            return CleanupSkip(itemID: outcome.item.id, location: outcome.item.location, reason: reason)
        }
    }

    var failed: [CleanupOutcome] {
        outcomes.filter { if case .failed = $0.status { true } else { false } }
    }
}

// MARK: Restore

/// Raised when the original location is taken. Nothing is ever overwritten.
struct RestoreConflict: Hashable, Sendable {
    let record: TrashRecord
    /// The item that now sits at the original location.
    let existing: URL
}

struct RestoreDecision: Hashable, Sendable {
    enum Choice: String, Hashable, Sendable {
        /// Restore under a free name, such as "Tool 2.dmg", next to the existing item.
        case keepBoth
        /// Leave the item in the Trash.
        case skip
    }

    var choice: Choice
    /// Use the same choice for the remaining conflicts of this restore only.
    var applyToAll = false
}

enum RestoreSkipReason: String, Hashable, Sendable {
    /// No longer in the Trash, for example after the Trash was emptied.
    case notInTrash
    /// Something else now sits at the Trash location.
    case identityChanged
    /// The folder it came from no longer exists.
    case originalFolderMissing
    /// Another folder took its place while the user was deciding.
    case originalFolderChanged
    /// The disk cannot be identified, for example because it was disconnected. Says
    /// nothing about whether the item is still in the Trash.
    case volumeIdentityUnavailable
    /// Another disk than the one the item was moved on.
    case volumeIdentityChanged
    /// The original location was taken and the user chose to skip.
    case conflictSkipped
    case permissionDenied
}

struct RestoreOutcome: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable {
        case restored(URL)
        /// Restored next to an existing item under a new name.
        case restoredAsCopy(URL)
        case skipped(RestoreSkipReason)
        case failed(CleanupFailure)
    }

    let record: TrashRecord
    let status: Status
    var id: ScanItem.ID { record.id }
}

struct RestoreResult: Sendable {
    let outcomes: [RestoreOutcome]

    var restored: [RestoreOutcome] {
        outcomes.filter {
            switch $0.status {
            case .restored, .restoredAsCopy: true
            case .skipped, .failed: false
            }
        }
    }
}

enum CleanupError: Error, Equatable {
    /// Only a completed scan can be planned: a cancelled or failed one is partial.
    case incompleteScan(ScanReport.Completion)
}
