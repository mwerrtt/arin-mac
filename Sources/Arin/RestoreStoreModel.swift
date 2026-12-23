import CryptoKit
import Foundation

// State of the saved history and the restore tickets, shared with the SwiftUI layer.
// Codes only: the interface owns every text. Nothing here holds a path or a key.

/// Whether restore tickets can be saved. Real moves need `ready`; the scan, the disk
/// map and the dry run work in every state.
enum RestoreStoreState: String, CaseIterable, Hashable, Sendable {
    /// Includes the first use, before there is a key.
    case ready
    /// The key could not be read, for example because access was refused. Not the same
    /// as lost. Also the state of an app without a key provider.
    case keyUnavailable
    /// There are tickets, but their key certainly no longer exists.
    case keyMissing
    /// Another running Arın owns the store.
    case inUse
    /// A ticket was written by a newer version of the app.
    case newerVersion
    /// A ticket was written, but may not survive a power failure.
    case writeUncertain
    /// The folder cannot be read or written, for example because the disk is full.
    case storageFailed
    /// The history was not deleted completely, see `HistoryStoreStatus.remaining`.
    case deletionIncomplete

    /// Whether `HistoryStore.retry()` can change anything.
    var canRetry: Bool {
        switch self {
        case .keyUnavailable, .inUse, .writeUncertain, .storageFailed, .deletionIncomplete: true
        case .ready, .keyMissing, .newerVersion: false
        }
    }
}

/// What an incomplete deletion could not remove.
enum HistoryRemainder: String, CaseIterable, Hashable, Sendable {
    /// The files may be gone, but the key is still in the keychain.
    case key
    /// Files are left, or it is not certain that they are gone.
    case files
}

struct HistoryStoreStatus: Hashable, Sendable {
    let state: RestoreStoreState
    /// Problem with the summaries and measurements. `inUse` and `deletionIncomplete`
    /// apply to them as well and are only in `state`.
    let summaries: HistoryIssue?
    /// Empty unless `state` is `deletionIncomplete`.
    let remaining: Set<HistoryRemainder>
    /// Tickets set aside as damaged. Their items may still be in the Trash.
    let damagedTickets: Int
    /// Tickets left in place that cannot be opened, for example because they were
    /// written with another key.
    let unopenedTickets: Int
    /// Nil while there is no ticket folder. False does not stop a cleanup.
    let isExcludedFromBackup: Bool?

    /// Real moves may start: a first summary and a ticket can both be saved.
    var allowsMoves: Bool { state == .ready && (summaries == nil || summaries == .damaged) }
}

// MARK: Key

/// Encrypts the tickets. The number tells a wrong key from a damaged ticket.
struct RestoreKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let id: UUID
    let key: SymmetricKey

    var description: String { "RestoreKey" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// The only way to the key. There is no real provider yet: without one the store
/// reports `keyUnavailable` and saves no ticket. Any thrown error means "could not
/// look", never "there is no key".
protocol RestoreKeyProvider: Sendable {
    /// Nil only when there is certainly no key.
    func load() throws -> RestoreKey?
    /// Makes a new random key. An existing one is returned, never replaced.
    func create() throws -> RestoreKey
    /// Succeeds when there is no key.
    func delete() throws
}
