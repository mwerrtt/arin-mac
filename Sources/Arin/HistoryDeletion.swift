import Foundation

// Deleting part of the history: first a preview for the user to confirm, then exactly
// what it listed. Shared with the SwiftUI layer; codes and counts only, no path.

/// Reaches back from the moment of the preview. Both ends belong to it. A record dated
/// in the future, after the clock was set back, is only part of `all`.
enum DeletionPeriod: String, CaseIterable, Hashable, Sendable {
    case day, week, month, all

    var hours: Int? {
        switch self {
        case .day: 24
        case .week: 7 * 24
        case .month: 30 * 24
        case .all: nil
        }
    }

    func contains(_ date: Date, now: Date) -> Bool {
        guard let hours else { return true }
        return date <= now && date >= now.addingTimeInterval(-Double(hours) * 3_600)
    }
}

/// What a deletion would remove, fixed at the moment it was made. Records saved
/// afterwards are not part of it and stay, whatever their date is.
///
/// A cleanup is dated by its start and takes its restore tickets along. A ticket whose
/// cleanup is not in the history has its own date.
struct HistoryDeletionPreview: Identifiable, Hashable, Sendable {
    let id = UUID()
    let period: DeletionPeriod
    let madeAt: Date
    let summaries: Int
    /// Single measurements. A day has up to two for each disk.
    let measurements: Int
    /// Their items can no longer be restored from Arın.
    let activeTickets: Int
    let closedTickets: Int
    /// Damaged or unopened tickets, only part of `all`. They may well be active.
    let unreadableTickets: Int
    /// The same, but not deleted, because they have no readable date.
    let keptUnreadableTickets: Int
    /// Random numbers only. The interface has no use for it.
    let scope: HistoryDeletionScope

    var tickets: Int { activeTickets + closedTickets + unreadableTickets }
    var isEmpty: Bool { summaries + measurements + tickets == 0 && scope.setAside.isEmpty }
    /// The user must agree separately to give up restoring.
    var needsTicketConsent: Bool { activeTickets + unreadableTickets > 0 }
}

struct HistoryDeletionResult: Hashable, Sendable {
    /// What was really removed. Less than previewed if something was gone already.
    let summaries: Int
    let measurements: Int
    let tickets: Int
}

/// The exact records to delete. Written to disk while the deletion is under way, so that
/// the next launch finishes the same one.
struct HistoryDeletionScope: Codable, Hashable, Sendable {
    struct Measurement: Codable, Hashable, Sendable {
        let volumeID: String
        let day: String
        let sample: VolumeSample
    }

    static let version = 1

    var version = HistoryDeletionScope.version
    var runs: Set<UUID> = []
    var measurements: Set<Measurement> = []
    /// File names in the ticket folder, so that they can be deleted without the key.
    var ticketFiles: Set<String> = []
    /// Damaged summaries.
    var setAside: Set<String> = []
    /// The key goes as well, if no ticket is left then.
    var includesKey = false

    /// Nil when the contents are not known for certain. Then nothing may be deleted.
    static func decode(_ data: Data) -> HistoryDeletionScope? {
        guard let scope = try? JSONDecoder().decode(HistoryDeletionScope.self, from: data),
              scope.version == version else { return nil }
        return scope
    }
}
