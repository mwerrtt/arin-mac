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
}

struct RestoreTicket: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable { case file, folder }

    /// Raw values are written to disk and must not be renamed.
    enum State: String, Codable, CaseIterable, Hashable, Sendable {
        /// Saved right before the move. The move may or may not have happened.
        case pending
        /// Seen in the Trash.
        case inTrash
        /// Could not be checked, for example without access to the Trash. Not the
        /// same as gone: the ticket stays.
        case unknown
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
            case .pending, .inTrash, .unknown: false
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
    let createdAt: Date
    private(set) var state: State
    private(set) var trashed: Trashed?
    /// When the state was last confirmed or changed.
    private(set) var checkedAt: Date
    private(set) var closedAt: Date?
    /// The first failed check of the current, unbroken loss of access. Further failed
    /// checks leave it alone; finding the item again clears it.
    private(set) var unverifiedSince: Date?

    /// A new ticket is pending. Save it before the move starts.
    init(id: UUID = UUID(), runID: UUID, itemID: UUID, kind: Kind, identity: FileIdentity,
         original: String, folderBookmark: Data? = nil, at date: Date) {
        self.id = id
        self.runID = runID
        self.itemID = itemID
        self.kind = kind
        self.identity = identity
        self.original = original
        self.folderBookmark = folderBookmark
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

    /// Closed tickets never change, and nothing becomes pending again.
    @discardableResult
    mutating func change(to new: State, at date: Date) -> Bool {
        guard !state.isClosed, new != .pending else { return false }
        // Being in the Trash requires knowing where.
        if new == .inTrash, trashed == nil { return false }
        // Only a lasting loss of access can expire.
        if new == .expiredUnverified, state != .unknown { return false }
        state = new
        checkedAt = date
        if new.isClosed { closedAt = date }
        switch new {
        case .unknown: unverifiedSince = unverifiedSince ?? date
        case .expiredUnverified: break
        default: unverifiedSince = nil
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

/// What a look at the disk found. The three cases must be kept apart: treating
/// "could not look" as "not there" would give up an item that can still be restored.
struct RestoreEvidence: Hashable, Sendable {
    enum Original: Hashable, Sendable {
        /// The very same item, by identity.
        case sameItem
        /// Another item has taken the place.
        case otherItem
        /// The place is free and the folder exists.
        case free
        case folderMissing
        /// No access, or the volume is not connected.
        case unreadable
    }

    enum Trash: Hashable, Sendable {
        /// Found by identity, whatever its name is now.
        case found(path: String, fingerprint: String?)
        /// The whole Trash of the volume was searched.
        case absent
        /// No access, or the volume is not connected.
        case unreadable
    }

    let original: Original
    let trash: Trash
}

/// What the interface may offer for a ticket.
enum RestoreOffer: Hashable, Sendable {
    /// Arın can put it back. A conflict at the original place is asked about then.
    /// - Parameter changed: It was changed while in the Trash; nil when unknown.
    case restore(changed: Bool?, conflict: Bool)
    /// Arın has no access: point to "Put Back" in Finder.
    case finder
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
    /// - Parameter unverifiedDays: See `RestoreRetention.unverifiedDays`. A ticket only
    ///   expires here, so never without a check that has just failed again.
    static func update(_ ticket: RestoreTicket, with evidence: RestoreEvidence, at date: Date,
                       unverifiedDays: Int? = RestoreRetention.unverifiedDays) -> Outcome {
        guard !ticket.state.isClosed else { return .keep(ticket) }
        var ticket = ticket
        if evidence.original == .sameItem {
            if ticket.state == .pending { return .discard }
            ticket.change(to: .restored, at: date)
            return .keep(ticket)
        }
        switch evidence.trash {
        case let .found(path, fingerprint):
            // Keep the first fingerprint: it is what later changes are compared with.
            let known = ticket.trashed
            ticket.found(in: .init(path: path, movedAt: known?.movedAt ?? ticket.createdAt,
                                   fingerprint: known == nil ? fingerprint : known?.fingerprint,
                                   bookmark: known?.bookmark), at: date)
        case .absent:
            // The item might still be at the original place if that could not be read.
            ticket.change(to: evidence.original == .unreadable ? .unknown : .notInTrash, at: date)
        case .unreadable:
            ticket.change(to: .unknown, at: date)
        }
        if RestoreRetention.isExpired(ticket, days: unverifiedDays, now: date) {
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
        case .unknown: return .finder
        case .inTrash: break
        }
        guard case let .found(_, fingerprint) = evidence.trash else { return .finder }
        switch evidence.original {
        case .folderMissing: return .unavailable(.folderMissing)
        case .unreadable: return .finder
        case .sameItem: return .unavailable(.closed)
        case .free, .otherItem:
            var changed: Bool?
            if let before = ticket.trashed?.fingerprint, let fingerprint { changed = before != fingerprint }
            return .restore(changed: changed, conflict: evidence.original == .otherItem)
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

    /// How long a ticket stays open without access before it is closed as
    /// `expiredUnverified`. Nil: never. The team agreed on `agreedUnverifiedDays`, to
    /// be switched on only once the test account confirms a lasting access problem.
    static let unverifiedDays: Int? = nil
    static let agreedUnverifiedDays = 90

    static func isExpired(_ ticket: RestoreTicket, days: Int?, now: Date) -> Bool {
        guard let days, ticket.state == .unknown, let since = ticket.unverifiedSince else { return false }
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
