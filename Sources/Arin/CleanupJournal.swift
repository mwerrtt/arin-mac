import Foundation

/// The records of one real cleanup: its summary in the history and a restore ticket for
/// every item. A ticket is saved before its item is moved, so whatever happens after that,
/// the item can be found again.
actor CleanupJournal {
    private let store: HistoryStore
    private let now: @Sendable () -> Date
    private var run: HistoryRun.ID?
    private var items: [ScanItem.ID: HistoryItem.ID] = [:]
    private var tickets: [ScanItem.ID: RestoreTicket] = [:]
    /// Moved, but their ticket still says `pending`.
    private var unsaved: [RestoreTicket] = []
    /// The move failed, and nobody knows whether the item is still in its place.
    private var uncertain: Set<ScanItem.ID> = []

    /// False once a ticket could not be saved: nothing else may be moved then.
    private(set) var canContinue = false
    /// The cleanup went on without an update of its summary.
    private(set) var isSummaryBehind = false

    init(store: HistoryStore = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.now = now
    }

    /// Saves the summary with every item pending. If this fails, nothing may be moved.
    func begin(_ entries: [CleanupEntry]) async -> Bool {
        guard run == nil, !entries.isEmpty else { return entries.isEmpty }
        var volumes: [String] = []
        for entry in entries {
            guard case let .identified(id) = entry.item.volume else { return false }
            if !volumes.contains(id) { volumes.append(id) }
        }
        guard await store.status().allowsMoves,
              let saved = try? await store.begin(entries.map(\.item), volumes: volumes) else { return false }
        run = saved.id
        for (entry, item) in zip(entries, saved.items) { items[entry.item.id] = item.id }
        canContinue = true
        return true
    }

    /// - Returns: False when the ticket was not saved for certain. Do not move the item.
    func willMove(_ item: ScanItem, from folder: FolderPlace) async -> Bool {
        guard canContinue, let run, let itemID = items[item.id], let number = item.fileNumber,
              case let .identified(volume) = item.volume else {
            canContinue = false
            return false
        }
        let isFolder = (try? ScanEntry.read(item.location).get())?.isDirectory == true
        let ticket = RestoreTicket(runID: run, itemID: itemID, kind: isFolder ? .folder : .file,
                                   identity: FileIdentity(volumeID: volume, inode: number),
                                   original: ScanRules.path(item.location), folderIdentity: folder.identity, at: now())
        do {
            try await store.save(ticket)
            tickets[item.id] = ticket
            return true
        } catch {
            canContinue = false
            return false
        }
    }

    /// The last check refused it. A ticket that stays is removed at the next launch.
    func wasNotMoved(_ item: ScanItem) async {
        guard let ticket = tickets.removeValue(forKey: item.id) else { return }
        try? await store.removeRestoreTicket(ticket.id)
    }

    /// The system reported an error. That alone does not prove that nothing happened.
    func moveFailed(_ item: ScanItem) async {
        if case let .success(entry) = ScanEntry.read(item.location), entry.inode == item.fileNumber {
            await wasNotMoved(item)
        } else {
            uncertain.insert(item.id)
        }
    }

    /// - Returns: The ticket. When it cannot be updated, no other item is moved.
    func didMove(_ record: TrashRecord) async -> RestoreTicket.ID? {
        guard var ticket = tickets[record.item.id] else { return nil }
        ticket.found(in: .init(path: ScanRules.path(record.trashed), movedAt: record.movedAt,
                               fingerprint: record.fingerprint?.digest, bookmark: nil), at: now())
        tickets[record.item.id] = ticket
        do { try await store.save(ticket) } catch {
            unsaved.append(ticket)
            canContinue = false
        }
        return ticket.id
    }

    /// Without it the item becomes `unknown`, and the ticket completes it later.
    func record(_ status: CleanupOutcome.Status, for item: ScanItem) async {
        guard let run, let id = items[item.id], !uncertain.contains(item.id) else { return }
        let saved: HistoryStatus
        switch status {
        case .movedToTrash: saved = .movedToTrash
        case let .skipped(reason): saved = .skipped(reason)
        case let .failed(failure): saved = .failed(failure)
        case .wouldMoveToTrash: return
        }
        do { try await store.record(saved, for: id, in: run) } catch { isSummaryBehind = true }
    }

    func finish(stopped: Bool, freeSpaceChange: Int64?) async {
        // Once more; after that the next launch finds the items by their `pending` tickets.
        for ticket in unsaved { try? await store.save(ticket) }
        guard let run else { return }
        do { try await store.finish(run, stopped: stopped, freeSpaceChange: freeSpaceChange) } catch { isSummaryBehind = true }
    }
}
