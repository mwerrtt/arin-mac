import Foundation

// Data contract for the cleanup history, shared with the SwiftUI layer.
// Nothing here may hold a path, a file name or a user name: only codes, sizes,
// dates and random or volume identifiers. Raw values are written to disk, so
// existing ones must not be renamed.

extension ScanCategory: Codable {}
extension ScanReason: Codable {}
extension ScanRisk: Codable {}

/// What happened to one item of a cleanup.
struct HistoryStatus: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        /// Not reached yet; only in a running cleanup.
        case pending
        case movedToTrash
        case skipped
        case failed
        /// The app quit before the outcome was saved. It may or may not have moved.
        case unknown
    }

    let kind: Kind
    /// Language-independent code for the skip or failure, such as a `CleanupSkipReason`.
    let code: String?

    private init(_ kind: Kind, code: String? = nil) {
        self.kind = kind
        self.code = code
    }

    static let pending = HistoryStatus(.pending)
    static let movedToTrash = HistoryStatus(.movedToTrash)
    static let unknown = HistoryStatus(.unknown)
    /// Found out after a crash: the item never left its place. A `skipped` code instead of a
    /// new kind, which an older version could not read.
    static let notMoved = HistoryStatus(.skipped, code: "notMoved")

    static func skipped(_ reason: CleanupSkipReason) -> HistoryStatus {
        HistoryStatus(.skipped, code: reason.rawValue)
    }

    /// Takes a coded enum rather than text, so an error message with a path in it
    /// cannot end up in the history.
    static func failed<Code: RawRepresentable>(_ code: Code) -> HistoryStatus where Code.RawValue == String {
        HistoryStatus(.failed, code: code.rawValue)
    }
}

struct HistoryItem: Codable, Identifiable, Hashable, Sendable {
    /// Random. Unrelated to `ScanItem.ID`, which identifies the file on disk.
    let id: UUID
    let category: ScanCategory
    let reason: ScanReason
    let risk: ScanRisk
    let logicalSize: Int64
    let allocatedSize: Int64
    var status: HistoryStatus

    init(_ item: ScanItem) {
        id = UUID()
        category = item.category
        reason = item.reason
        risk = item.risk
        logicalSize = item.logicalSize
        allocatedSize = item.allocatedSize
        status = .pending
    }
}

/// One cleanup. Dry runs are not recorded.
struct HistoryRun: Codable, Identifiable, Hashable, Sendable {
    enum State: String, Codable, Hashable, Sendable {
        case running
        case completed
        /// Stopped by the user: a partial result.
        case stopped
        /// The app quit during the cleanup.
        case interrupted
    }

    let id: UUID
    let startedAt: Date
    /// Nil while running, and when interrupted.
    var finishedAt: Date?
    var state: State
    let appVersion: String?
    /// UUIDs of the volumes involved.
    let volumes: [String]
    /// Measured change of free space during the cleanup, without purgeable space.
    /// Never mixed with `selected` or `moved`: the Trash still holds the items.
    var freeSpaceChange: Int64?
    /// In plan order.
    var items: [HistoryItem]

    /// Sizes of everything the user selected.
    var selected: ScanReport.Total { total { _ in true } }
    /// Sizes of the items moved to the Trash.
    var moved: ScanReport.Total { total { $0.status == .movedToTrash } }
    /// Everything the interface may show about this cleanup, each value on its own.
    var figures: CleanupFigures {
        CleanupFigures(selected: selected, moved: moved, skipped: total { $0.status.kind == .skipped },
                       failed: total { $0.status.kind == .failed },
                       unknown: total { $0.status.kind == .unknown }, freeSpaceChange: freeSpaceChange)
    }

    private func total(where include: (HistoryItem) -> Bool) -> ScanReport.Total {
        items.reduce(into: .zero) { total, item in
            guard include(item) else { return }
            total.count += 1
            total.logicalSize += item.logicalSize
            total.allocatedSize += item.allocatedSize
        }
    }
}

/// The results of one cleanup. Selected, moved, skipped, failed and unknown add up:
/// `selected` is the sum of the others once the cleanup ended. The measured change of
/// free space belongs to none of them and must not be added to or shown as one of them:
/// moved items still take up space until the Trash is emptied.
struct CleanupFigures: Hashable, Sendable {
    let selected: ScanReport.Total
    let moved: ScanReport.Total
    /// Includes the items left over after the user stopped.
    let skipped: ScanReport.Total
    let failed: ScanReport.Total
    /// The app quit, or could not save the outcome: may or may not have moved. While this
    /// is not zero, `moved` is a lower limit.
    let unknown: ScanReport.Total
    /// Nil when it was not measured. Not zero.
    let freeSpaceChange: Int64?
}

/// Free space of a volume at one moment.
struct VolumeSample: Codable, Hashable, Sendable {
    let takenAt: Date
    /// Free right now, without purgeable data. The honey jar uses this value.
    let available: Int64
    /// Purgeable data included. Kept for information only.
    let availableForImportantUsage: Int64
    let capacity: Int64
}

/// The first and last measurement of one volume on one local day.
struct VolumeDay: Codable, Hashable, Sendable {
    /// Volume UUID: unlike the device number, it survives a restart.
    let volumeID: String
    /// Local calendar day as `yyyy-MM-dd`, fixed when the day's first sample is taken.
    let day: String
    var first: VolumeSample
    /// Nil until a second measurement is taken.
    var last: VolumeSample?

    /// Real change of free space, whatever caused it. Nil with a single measurement.
    var difference: Int64? { last.map { $0.available - first.available } }
    /// The interface celebrates only when this is true.
    var isCelebration: Bool { (difference ?? 0) > 0 }
}

/// Why saved history is not available. The interface shows it; nothing is lost silently.
enum HistoryIssue: String, Hashable, Sendable {
    /// The file was damaged. It was set aside and a new history was started.
    case damaged
    /// The file cannot be read or set aside. It is left alone and nothing is saved.
    case unreadable
    /// Written by a newer version of the app. It is left alone and nothing is saved.
    case newerVersion
}

enum HistoryError: Error, Equatable {
    /// Saving is off, see `HistoryStore.issue()`.
    case unavailable(HistoryIssue)
    /// Not in the history, for example because the user deleted it meanwhile.
    case notFound
    /// The cleanup already ended.
    case notRunning
    /// It belongs to a history that was deleted meanwhile. It must not come back.
    case deleted
    /// Not saved; what was saved before is untouched.
    case notSaved
    /// Written, but it may not survive a power failure. Do not rely on it.
    case uncertain
    /// Another running Arın owns the history.
    case inUse
    /// Restore tickets cannot be saved, see `HistoryStore.status()`.
    case restoreUnavailable(RestoreStoreState)
    /// Nothing was deleted: the start could not be recorded.
    case deletionNotStarted
    /// The history is no longer shown, but something is left. Nothing is saved until
    /// `HistoryStore.retry()` or the next launch has finished it.
    case deletionIncomplete(Set<HistoryRemainder>)
    /// A cleanup is still running, so its history cannot be deleted.
    case cleanupRunning
    /// Items are being restored, and their records are needed until that is done.
    case restoreRunning
    /// Tickets are affected and the user has not agreed to that yet.
    case ticketConsentRequired
}

enum HistoryRetention {
    /// UserDefaults key for the number of days summaries are kept.
    static let key = "historyDays"
    static let standard = 90

    /// Falls back to the default when the value is missing or makes no sense.
    static func days(_ defaults: UserDefaults = .standard) -> Int {
        let days = defaults.integer(forKey: key)
        return days > 0 ? days : standard
    }
}
