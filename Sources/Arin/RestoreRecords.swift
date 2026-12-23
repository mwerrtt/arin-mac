import Foundation

// Restore tickets of earlier cleanups: looking for their items on the disks, bringing the
// tickets in line with that, and turning them into something `RestoreSession` can restore.
// Looking moves nothing, opens no file and asks for no permission.

struct RecoveredOutcome: Hashable, Sendable {
    enum Result: Hashable, Sendable { case moved, notMoved }
    let runID: HistoryRun.ID
    let itemID: HistoryItem.ID
    let result: Result
}

struct HistoryRecovery: Hashable, Sendable {
    /// Were `unknown` and are certain now.
    let completed: Int
    let unchanged: Int
    /// Certain already, but different. Left alone.
    let conflicting: Int
    /// No such cleanup or item. Not created.
    let missing: Int
}

struct RestoreReconciliation: Hashable, Sendable {
    let updated: Int
    /// Tickets of items that never moved, and closed ones past their time.
    let removed: Int
    /// Could not be saved. The next check tries again.
    let failed: Int
    /// Nil when the summaries could not be completed; then no ticket was removed.
    let history: HistoryRecovery?
}

/// A ticket and what was seen on the disk for it.
struct RestoreLooked: Sendable {
    let ticket: RestoreTicket
    let evidence: RestoreEvidence
}

// MARK: Looking

struct RestoreLook: Sendable {
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()
    var connected: @Sendable () -> [MountedVolume] = { MountedVolume.connected() }
    /// The user's Trash on that disk, for an item whose place there was never recorded.
    var trash: @Sendable (MountedVolume, any VolumeIdentifying) -> URL = Self.systemTrash

    func evidence(for ticket: RestoreTicket) -> RestoreEvidence {
        guard let volume = MountedVolume.holding(ticket, in: connected()), let id = volume.id else { return .volumeOffline }
        let original = URL(filePath: ticket.original)
        let folder = original.deletingLastPathComponent()
        var place = look(at: original, in: folder, for: ticket.identity)
        let trash = place == .sameItem ? .absent : lookInTrash(for: ticket, on: volume)
        if ticket.restoreStartedAt != nil, place != .sameItem {
            // Perhaps restored under another name just before a crash.
            if case .found = trash {} else {
                switch search(folder, for: ticket.identity) {
                case .found: place = .sameItemRenamed
                case .absent, .noFolder: break
                case .denied: place = .accessDenied
                }
            }
        }
        // The disk may have gone away meanwhile. Then everything only looked missing.
        guard MountedVolume.holding(ticket, in: connected()) == volume else { return .volumeOffline }
        return .looked(volumeID: id, original: place, trash: trash)
    }

    private func look(at original: URL, in folder: URL, for identity: FileIdentity) -> RestoreEvidence.Original {
        switch ScanEntry.read(original) {
        case let .success(entry): return isSame(entry, at: original, identity) ? .sameItem : .otherItem
        case .failure(.denied), .failure(.failed): return .accessDenied
        case .failure(.vanished): break
        }
        switch ScanEntry.read(folder) {
        case .success: return identity.isOn(volume: volumes.volumeID(of: folder)) ? .free : .folderMissing
        case .failure(.vanished): return .folderMissing
        case .failure(.denied), .failure(.failed): return .accessDenied
        }
    }

    private func lookInTrash(for ticket: RestoreTicket, on volume: MountedVolume) -> RestoreEvidence.Trash {
        func found(_ url: URL) -> RestoreEvidence.Trash {
            // Only for an item that has none yet: going through a large folder takes a while.
            let fingerprint = ticket.trashed == nil ? try? ItemFingerprint.ofTrashed(url).get() : nil
            return .found(path: ScanRules.path(url), fingerprint: fingerprint?.digest)
        }
        let known = ticket.trashed.map { URL(filePath: $0.path) }
        if let known {
            switch ScanEntry.read(known) {
            case let .success(entry): if isSame(entry, at: known, ticket.identity) { return found(known) }
            case .failure(.denied), .failure(.failed): return .accessDenied
            case .failure(.vanished): break
            }
        }
        // Renamed in the Trash, or its place was never recorded.
        switch search(known?.deletingLastPathComponent() ?? trash(volume, volumes), for: ticket.identity) {
        case let .found(url): return found(url)
        case .absent: return .absent
        // A guessed place that does not exist says nothing about the real one.
        case .noFolder: return known == nil ? .accessDenied : .absent
        case .denied: return .accessDenied
        }
    }

    private enum Search { case found(URL), absent, noFolder, denied }

    private func search(_ folder: URL, for identity: FileIdentity) -> Search {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        } catch {
            return CleanupFailure(error) == .notFound ? .noFolder : .denied
        }
        var isComplete = true
        for name in names {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            switch ScanEntry.read(url) {
            case let .success(entry): if isSame(entry, at: url, identity) { return .found(url) }
            case .failure(.vanished): break
            case .failure(.denied), .failure(.failed): isComplete = false
            }
        }
        return isComplete ? .absent : .denied
    }

    /// The number alone means nothing: another disk can have the same one.
    private func isSame(_ entry: ScanEntry, at url: URL, _ identity: FileIdentity) -> Bool {
        entry.inode == identity.inode && identity.isOn(volume: volumes.volumeID(of: url))
    }

    /// Built by hand: inside the sandbox the system's answer could be the app's own, empty
    /// folder, and everything would look deleted.
    @Sendable static func systemTrash(_ volume: MountedVolume, _ volumes: any VolumeIdentifying) -> URL {
        let home = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { URL(filePath: String(cString: $0)) }
        if let home, let id = volume.id, FileIdentity.isSame(volumes.volumeID(of: home), id) {
            return home.appending(path: ".Trash", directoryHint: .isDirectory)
        }
        return URL(filePath: volume.root).appending(path: ".Trashes/\(getuid())", directoryHint: .isDirectory)
    }
}

/// Checks every open ticket against the disks: at launch before a new cleanup, when the
/// Restore Center opens and after a disk was connected.
struct RestoreReconciler: Sendable {
    var store: HistoryStore = .shared
    var look = RestoreLook()
    var startup: @Sendable () -> StartupVolume? = { StartupVolume.current() }

    @discardableResult
    func run() async throws -> RestoreReconciliation {
        let epoch = store.currentEpoch
        let open = await store.restoreTickets().filter { !$0.state.isClosed }
        // Not on the store: looking can be slow, and it must stay available.
        let looks = open.map { RestoreLooked(ticket: $0, evidence: look.evidence(for: $0)) }
        return try await store.settle(looks, epoch: epoch, startup: startup())
    }
}

// MARK: Restoring

/// An open ticket with what the history knows about it. Holds real paths.
struct RestorableItem: Identifiable, Sendable {
    let ticket: RestoreTicket
    /// Nil when its cleanup is not in the history.
    let cleanedAt: Date?
    /// Nil when the history does not know it: category and size are unknown then, not zero.
    let summary: HistoryItem?

    var id: RestoreTicket.ID { ticket.id }
    var original: URL { URL(filePath: ticket.original) }

    /// What `RestoreSession` needs. Nil when the item was never seen in the Trash or its
    /// folder was not recorded; then only Finder can help.
    var record: TrashRecord? {
        guard let trashed = ticket.trashed, let folder = FolderPlace(ticket) else { return nil }
        let item = ScanItem(id: .init("\(ticket.identity.volumeID):\(ticket.identity.inode)"), location: original,
                            volume: ScanVolume(ticket.identity.volumeID), parentID: nil,
                            category: summary?.category ?? .other, logicalSize: summary?.logicalSize ?? 0,
                            allocatedSize: summary?.allocatedSize ?? 0, modified: nil,
                            risk: summary?.risk ?? .review, reason: summary?.reason ?? .unknown)
        return TrashRecord(item: item, original: original, trashed: URL(filePath: trashed.path), movedAt: trashed.movedAt,
                           folder: folder, fingerprint: trashed.fingerprint.map(ItemFingerprint.init), ticket: ticket.id)
    }
}
