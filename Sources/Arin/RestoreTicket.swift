import Foundation

// Data model for undoing a cleanup after the app was reopened. This file only
// decides; it reads nothing from the disk, moves nothing and saves nothing.
//
// A ticket holds real paths. It belongs in the encrypted restore store only, never
// in the history summaries, a log or an error report.

/// Identifies a file across restarts. A move within a volume keeps both values.
struct FileIdentity: Codable, Hashable, Sendable {
    /// Volume UUID, not the device number, which can change with a restart.
    let volumeID: String
    let inode: UInt64

    /// The only way volumes are compared. A missing identifier, on either side, matches
    /// nothing: two blank ones would be equal without proving anything.
    func isOn(volume id: String?) -> Bool { Self.isSame(id, volumeID) }

    static func isSame(_ id: String?, _ other: String) -> Bool {
        guard let id, isUsable(id) else { return false }
        return id == other
    }

    static func isUsable(_ volumeID: String) -> Bool { volumeID.contains { !$0.isWhitespace } }
}

struct RestoreTicket: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable { case file, folder }

    /// Raw values are written to disk and must not be renamed.
    enum State: String, Codable, CaseIterable, Hashable, Sendable {
        /// Saved right before the move. The move may or may not have happened.
        case pending
        /// Seen in the Trash.
        case inTrash
        /// The volume is connected but could not be looked into, for example without
        /// access to the Trash. Not the same as gone: the ticket stays.
        case accessDenied
        /// The volume is not connected. An archive disk may stay away for months, so
        /// this never expires.
        case volumeOffline
        /// Back at its original location, through Arın or Finder's "Put Back".
        case restored
        /// Restored next to an existing item under another name. The new name and place
        /// are handed to the interface once and are never part of a ticket.
        case restoredAsCopy
        /// Certainly no longer in the Trash, for example because it was emptied.
        case notInTrash
        /// Given up after a long time without access. Says nothing about the item: it
        /// may well still be in the Trash.
        case expiredUnverified

        /// Nothing can happen to a closed ticket any more.
        var isClosed: Bool {
            switch self {
            case .pending, .inTrash, .accessDenied, .volumeOffline: false
            case .restored, .restoredAsCopy, .notInTrash, .expiredUnverified: true
            }
        }
    }

    /// Where the item is in the Trash. macOS may have renamed it there.
    struct Trashed: Codable, Hashable, Sendable {
        let path: String
        let movedAt: Date
        /// Taken after the move. The one from before cannot be compared: moving an
        /// item changes its status-change time, which is part of the fingerprint.
        /// Nil when it could not be read.
        let fingerprint: String?
        /// Lasting access to the item. Nil while the app has no such permission.
        var bookmark: Data?
    }

    let id: UUID
    /// `HistoryRun.id` and `HistoryItem.id` of the summary it belongs to.
    let runID: UUID
    let itemID: UUID
    let kind: Kind
    let identity: FileIdentity
    let original: String
    /// Lasting access to the original folder. Nil while the app has no such permission.
    var folderBookmark: Data?
    /// The original folder itself, recorded before the move. Tells it from another one
    /// made at the same place later. Nil when it could not be read.
    let folderIdentity: FileIdentity?
    let createdAt: Date
    private(set) var state: State
    private(set) var trashed: Trashed?
    /// When the state was last confirmed or changed.
    private(set) var checkedAt: Date
    private(set) var closedAt: Date?
    /// The first refused check of the current, unbroken loss of access on a connected
    /// volume. Further refusals leave it alone; finding the item again or losing the
    /// volume clears it.
    private(set) var accessDeniedSince: Date?
    /// Saved right before a restore moves the item. While it is set, the item may already
    /// be back under another name, which would otherwise look like an emptied Trash.
    private(set) var restoreStartedAt: Date?

    /// A new ticket is pending. Save it before the move starts.
    init(id: UUID = UUID(), runID: UUID, itemID: UUID, kind: Kind, identity: FileIdentity,
         original: String, folderBookmark: Data? = nil, folderIdentity: FileIdentity? = nil, at date: Date) {
        self.id = id
        self.runID = runID
        self.itemID = itemID
        self.kind = kind
        self.identity = identity
        self.original = original
        self.folderBookmark = folderBookmark
        self.folderIdentity = folderIdentity
        createdAt = date
        state = .pending
        checkedAt = date
    }

    /// The move succeeded, or the item was found in the Trash later on.
    /// - Returns: False when the ticket is closed; it is left as it was.
    @discardableResult
    mutating func found(in trashed: Trashed, at date: Date) -> Bool {
        guard !state.isClosed else { return false }
        self.trashed = trashed
        return change(to: .inTrash, at: date)
    }

    /// Save it before the item is moved back.
    /// - Returns: False when the ticket is closed or the item was never seen in the Trash.
    mutating func startRestore(at date: Date) -> Bool {
        guard !state.isClosed, trashed != nil else { return false }
        restoreStartedAt = date
        return true
    }

    /// Closed tickets never change, and nothing becomes pending again.
    @discardableResult
    mutating func change(to new: State, at date: Date) -> Bool {
        guard !state.isClosed, new != .pending else { return false }
        // Being in the Trash requires knowing where.
        if new == .inTrash, trashed == nil { return false }
        // Only a lasting loss of access can expire.
        if new == .expiredUnverified, state != .accessDenied { return false }
        state = new
        checkedAt = date
        if new.isClosed {
            closedAt = date
            // Nothing will be restored from it any more, so it needs no access either.
            folderBookmark = nil
            trashed?.bookmark = nil
        }
        if new.isClosed || new == .inTrash { restoreStartedAt = nil }
        switch new {
        case .accessDenied: accessDeniedSince = accessDeniedSince ?? date
        case .expiredUnverified: break
        default: accessDeniedSince = nil
        }
        return true
    }
}

extension RestoreTicket: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Without paths, so that a ticket printed by accident reveals nothing.
    var description: String { "RestoreTicket(\(id), \(kind.rawValue), \(state.rawValue))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["id": id, "kind": kind, "state": state]) }
}

// MARK: Checking

/// What a look at the disk found. "Not connected", "could not look" and "not there"
/// must be kept apart: mixing them up would give up an item that can still be restored.
enum RestoreEvidence: Hashable, Sendable {
    /// `MountedVolume.holding` found no volume for the ticket.
    case volumeOffline
    /// - Parameter volumeID: The UUID of the volume that was really looked at. A look
    ///   at any other volume than the ticket's counts as `volumeOffline`.
    case looked(volumeID: String, original: Original, trash: Trash)

    enum Original: Hashable, Sendable {
        /// The very same item, by identity.
        case sameItem
        /// In the original folder under another name. Only looked for after a restore that
        /// was started and never finished.
        case sameItemRenamed
        /// Another item has taken the place.
        case otherItem
        /// The place is free and the folder exists.
        case free
        case folderMissing
        /// The volume is connected, but this could not be read.
        case accessDenied
    }

    enum Trash: Hashable, Sendable {
        /// Found by identity, whatever its name is now.
        case found(path: String, fingerprint: String?)
        /// The whole Trash of the volume was searched.
        case absent
        /// The volume is connected, but this could not be read.
        case accessDenied
    }
}

/// What the interface may offer for a ticket.
enum RestoreOffer: Hashable, Sendable {
    /// Arın can put it back. A conflict at the original place is asked about then.
    /// - Parameter changed: It was changed while in the Trash; nil when unknown.
    case restore(changed: Bool?, conflict: Bool)
    /// Arın has no access: point to "Put Back" in Finder.
    case finder
    /// "Disk bağlantısı bekleniyor": neither restoring nor Finder can help until the
    /// volume is connected again.
    case waitingForVolume
    case unavailable(Reason)

    enum Reason: Hashable, Sendable {
        /// Restored already, or no longer in the Trash.
        case closed
        /// Given up without knowing where the item is. Must not be shown as deleted.
        case expiredUnverified
        /// The original folder is gone. It is not created again.
        case folderMissing
        /// The app quit during the move, and the check at launch is still to come.
        case notChecked
    }
}

enum RestoreCheck {
    enum Outcome: Hashable, Sendable {
        /// The move never happened: remove the ticket.
        case discard
        case keep(RestoreTicket)
    }

    /// Brings a ticket in line with the disk: at launch, when the history opens and
    /// right before a restore.
    /// - Parameters:
    ///   - startup: `StartupVolume.current()`. Only tickets on that disk can expire;
    ///     without it none do.
    ///   - unverifiedDays: See `RestoreRetention.unverifiedDays`. A ticket only expires
    ///     here, so never without a check that has just failed again.
    static func update(_ ticket: RestoreTicket, with evidence: RestoreEvidence, at date: Date,
                       startup: StartupVolume? = nil, unverifiedDays: Int? = RestoreRetention.unverifiedDays) -> Outcome {
        guard !ticket.state.isClosed else { return .keep(ticket) }
        var ticket = ticket
        guard case let .looked(volumeID, original, trash) = evidence, ticket.identity.isOn(volume: volumeID) else {
            ticket.change(to: .volumeOffline, at: date)
            return .keep(ticket)
        }
        if original == .sameItem {
            // Never seen in the Trash, so there was no move to undo. The state alone does
            // not tell: a failed check may have replaced `pending` in the meantime.
            if ticket.trashed == nil { return .discard }
            ticket.change(to: .restored, at: date)
            return .keep(ticket)
        }
        if original == .sameItemRenamed, ticket.restoreStartedAt != nil {
            ticket.change(to: .restoredAsCopy, at: date)
            return .keep(ticket)
        }
        switch trash {
        case let .found(path, fingerprint):
            // Keep the first fingerprint: it is what later changes are compared with.
            let known = ticket.trashed
            ticket.found(in: .init(path: path, movedAt: known?.movedAt ?? ticket.createdAt,
                                   fingerprint: known == nil ? fingerprint : known?.fingerprint,
                                   bookmark: known?.bookmark), at: date)
        case .absent:
            // The item might still be at the original place if that could not be read.
            ticket.change(to: original == .accessDenied ? .accessDenied : .notInTrash, at: date)
        case .accessDenied:
            ticket.change(to: .accessDenied, at: date)
        }
        if RestoreRetention.isExpired(ticket, days: unverifiedDays, startup: startup, now: date) {
            ticket.change(to: .expiredUnverified, at: date)
        }
        return .keep(ticket)
    }

    /// - Parameter ticket: Already updated with the same evidence.
    static func offer(for ticket: RestoreTicket, with evidence: RestoreEvidence) -> RestoreOffer {
        switch ticket.state {
        case .restored, .restoredAsCopy, .notInTrash: return .unavailable(.closed)
        case .expiredUnverified: return .unavailable(.expiredUnverified)
        case .pending: return .unavailable(.notChecked)
        case .volumeOffline: return .waitingForVolume
        case .accessDenied, .inTrash: break
        }
        guard case let .looked(volumeID, original, trash) = evidence, ticket.identity.isOn(volume: volumeID) else {
            return .waitingForVolume
        }
        guard ticket.state == .inTrash, case let .found(_, fingerprint) = trash else { return .finder }
        switch original {
        case .folderMissing: return .unavailable(.folderMissing)
        case .accessDenied: return .finder
        case .sameItem, .sameItemRenamed: return .unavailable(.closed)
        case .free, .otherItem:
            var changed: Bool?
            if let before = ticket.trashed?.fingerprint, let fingerprint { changed = before != fingerprint }
            return .restore(changed: changed, conflict: original == .otherItem)
        }
    }
}

// MARK: Retention

enum RestoreRetention {
    /// UserDefaults key for the number of days closed tickets are kept.
    static let key = "closedRestoreDays"
    static let standard = 30

    static func days(_ defaults: UserDefaults = .standard) -> Int {
        let days = defaults.integer(forKey: key)
        return days > 0 ? days : standard
    }

    /// How long a ticket stays open while access is refused before it is closed as
    /// `expiredUnverified`. Applies to the startup disk only: any other disk may have been
    /// away while the app was closed, which nobody can tell afterwards. Nil: never. The team agreed on `agreedUnverifiedDays`, to
    /// be switched on only once the test account confirms a lasting access problem.
    static let unverifiedDays: Int? = nil
    static let agreedUnverifiedDays = 90

    static func isExpired(_ ticket: RestoreTicket, days: Int?, startup: StartupVolume?, now: Date) -> Bool {
        guard let days, let startup, ticket.identity.isOn(volume: startup.id),
              ticket.state == .accessDenied, let since = ticket.accessDeniedSince else { return false }
        return now.timeIntervalSince(since) >= Double(max(1, days)) * 86_400
    }

    /// Only closed tickets are ever removed. Open ones stay, however old they are.
    static func kept(_ tickets: [RestoreTicket], days: Int, now: Date) -> [RestoreTicket] {
        let limit = now.addingTimeInterval(-Double(max(1, days)) * 86_400)
        return tickets.filter { ticket in
            guard ticket.state.isClosed, let closedAt = ticket.closedAt else { return true }
            return closedAt >= limit
        }
    }

    /// Summaries that must outlive their own retention period, because an item in
    /// them may still be restored.
    static func protectedRuns(_ tickets: [RestoreTicket]) -> Set<UUID> {
        Set(tickets.filter { !$0.state.isClosed }.map(\.runID))
    }
}
