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

    // Restore record
    /// The record to restore it from could not be saved, so it was not moved. Neither are
    /// the items after it.
    case restoreRecordUnavailable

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
    /// The folder it came from, identified before the move. A path alone does not tell
    /// that folder from another one made at the same place later.
    let folder: FolderPlace
    /// Its state in the Trash, taken right after the move. Nil when it could not be read;
    /// then nobody can tell whether it was changed there, and it is not restored.
    let fingerprint: ItemFingerprint?
    /// Its saved record. Then it is only restored together with that record, see
    /// `RestoreSession`.
    var ticket: RestoreTicket.ID? = nil
    var id: ScanItem.ID { item.id }
}

extension ScanItem {
    /// The item's number on its disk. Unlike the device number in `id`, it stays the same
    /// when the disk is connected again. Means nothing without the disk's UUID, `volume`.
    var fileNumber: UInt64? { id.rawValue.split(separator: ":").last.flatMap { UInt64($0) } }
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
    /// The restore records are complete, but the history summary could not be updated. It is
    /// completed at the next launch.
    var isSummaryBehind = false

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

/// Raised when the wanted location is taken. Nothing is ever overwritten.
struct RestoreConflict: Hashable, Sendable {
    /// Why the user is asked again about the same item.
    enum Problem: Hashable, Sendable {
        /// The chosen name cannot be used. Nothing was tried with it.
        case invalidName(RestoreName.Problem)
        /// The chosen name is taken as well; `existing` is the item that has it.
        case nameTaken
    }

    let record: TrashRecord
    /// The item in the way: at the original location, or under the chosen name.
    let existing: URL
    /// Nil when the item is asked about for the first time.
    var problem: Problem? = nil

    /// What is in the way, to show next to the item from the Trash. Reads metadata only.
    struct Existing: Hashable, Sendable {
        let isDirectory: Bool
        /// Nil for a folder: adding up its content could take long.
        let size: Int64?
        let modified: Date
        /// Exactly this item, for Finder and Quick Look.
        let target: ItemTarget
    }

    /// Looks at the disk now, off the main thread. Nil when nothing readable is there.
    func readExisting(volumes: any VolumeIdentifying = SystemVolumeIdentity()) async -> Existing? {
        guard case let .success(entry) = ScanEntry.read(existing) else { return nil }
        return Existing(isDirectory: entry.isDirectory, size: entry.isRegularFile ? entry.logicalSize : nil,
                        modified: entry.modified,
                        target: ItemTarget(entry, volume: ScanVolume(volumes.volumeID(of: existing))))
    }
}

/// Raised when another folder is at the original place, on the original disk. The item goes
/// there only if the user agrees to exactly this folder, and for this one item only: the
/// answer is not remembered. The default answer is no.
struct RestoreFolderQuestion: Hashable, Sendable {
    let record: TrashRecord
    /// `previous` is the folder it came from, `selected` the one that is there now.
    let comparison: FolderComparison
}

/// Checks a name typed by the user. The restore checks it itself; the interface can use
/// the same rules while typing. Names are never corrected, only accepted or refused.
enum RestoreName {
    enum Problem: String, Hashable, Sendable {
        case empty
        /// "." and "..".
        case reserved
        /// "/" would lead to another folder. Finder shows a stored ":" as "/".
        case containsSeparator
        /// Line breaks and other invisible characters, including those that reverse the
        /// writing direction and can disguise an extension.
        case containsControlCharacter
        /// A space or line break at the start or end.
        case surroundingWhitespace
        /// More than 255 bytes in UTF-8.
        case tooLong
        /// The disk itself refused the name.
        case notSupported
    }

    /// Nil when the name can be tried.
    static func problem(in name: String) -> Problem? {
        if name.isEmpty { return .empty }
        if name == "." || name == ".." { return .reserved }
        let scalars = name.unicodeScalars
        if scalars.contains(where: { $0 == "/" || $0 == ":" }) { return .containsSeparator }
        if scalars.contains(where: isInvisible) { return .containsControlCharacter }
        if name.trimmingCharacters(in: .whitespacesAndNewlines) != name { return .surroundingWhitespace }
        return name.utf8.count > 255 ? .tooLong : nil
    }

    /// Joiners inside emoji and some scripts are format characters too, and stay allowed.
    private static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: true
        default: (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
        }
    }
}

struct RestoreDecision: Hashable, Sendable {
    enum Choice: Hashable, Sendable {
        /// Restore under a free name, such as "Tool 2.dmg", next to the existing item.
        case keepBoth
        /// Restore under this name in the original folder. A file name with its extension,
        /// never a path. An invalid or taken name raises the conflict again.
        case rename(String)
        /// Leave the item in the Trash.
        case skip
    }

    var choice: Choice
    /// Use the same choice for the remaining conflicts of this restore only. Has no
    /// effect on `rename`: one name cannot be right for several items.
    var applyToAll = false

    /// The choice for the following conflicts, if any.
    var remembered: Choice? {
        guard applyToAll else { return nil }
        switch choice {
        case .keepBoth, .skip: return choice
        case .rename: return nil
        }
    }
}

enum RestoreSkipReason: String, CaseIterable, Hashable, Sendable {
    /// No longer in the Trash, for example after the Trash was emptied.
    case notInTrash
    /// Something else now sits at the Trash location.
    case identityChanged
    /// The same item, but it or something inside it was changed after the move.
    case modified
    /// Its state was not recorded after the move, so a change could not be noticed.
    case fingerprintUnavailable
    /// The folder it came from no longer exists.
    case originalFolderMissing
    /// Another folder took its place, or the path now leads somewhere else through a link.
    /// Also when the user did not agree to a recreated folder, or when it changed again
    /// after the answer.
    case originalFolderChanged
    /// The disk cannot be identified, for example because it was disconnected. Says
    /// nothing about whether the item is still in the Trash.
    case volumeIdentityUnavailable
    /// Another disk than the one the item was moved on.
    case volumeIdentityChanged
    /// The location was taken and the user chose to skip, or never gave a usable name.
    case conflictSkipped
    case permissionDenied
    /// Its saved record is gone or could not be updated, so nothing was moved.
    case recordUnavailable
    /// The restore was stopped before this item was moved.
    case cancelled

    /// Whether trying the same item again can end differently. False when the item in the
    /// Trash is gone, is another one or cannot be verified any more.
    var canRetry: Bool {
        switch self {
        case .notInTrash, .identityChanged, .modified, .fingerprintUnavailable: false
        case .originalFolderMissing, .originalFolderChanged, .volumeIdentityUnavailable, .volumeIdentityChanged,
             .conflictSkipped, .permissionDenied, .recordUnavailable, .cancelled: true
        }
    }
}

struct RestoreOutcome: Identifiable, Hashable, Sendable {
    enum Status: Hashable, Sendable {
        case restored(URL)
        /// Restored under another name: a free one, or the one the user chose.
        case restoredAsCopy(URL)
        case skipped(RestoreSkipReason)
        case failed(CleanupFailure)

        /// To try again, start a new restore with just this record: everything is checked
        /// from the beginning, and no earlier "apply to all" counts.
        var canRetry: Bool {
            switch self {
            case .restored, .restoredAsCopy: false
            case let .skipped(reason): reason.canRetry
            case .failed: true
            }
        }
    }

    let record: TrashRecord
    let status: Status
    var id: ScanItem.ID { record.id }
}

struct RestoreResult: Sendable {
    /// One for each record, in the same order.
    let outcomes: [RestoreOutcome]
    var completion: CleanupResult.Completion = .completed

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
