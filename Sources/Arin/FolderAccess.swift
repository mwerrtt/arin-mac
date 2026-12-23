import Foundation

// Choosing the original folder again before something is put back into it, and giving up
// the folder accesses that Arın keeps. Changes no folder, lists no content and asks for no
// new permission. What the user allowed in System Settings stays theirs to manage.

/// A folder on a disk. Holds a real path: show it, never log it.
struct FolderPlace: Hashable, Sendable {
    let location: URL
    let identity: FileIdentity
}

extension FolderPlace: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "FolderPlace" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}

extension FolderPlace {
    /// The folder the ticket's item came from. Nil when its identity was not recorded:
    /// a path alone does not tell one folder from another.
    init?(_ ticket: RestoreTicket) {
        guard let identity = ticket.folderIdentity, identity.isOn(volume: ticket.identity.volumeID) else { return nil }
        self.init(location: URL(filePath: ticket.original).deletingLastPathComponent(), identity: identity)
    }
}

/// The chosen folder next to the original one.
struct FolderComparison: Identifiable, Hashable, Sendable {
    /// Raw values may be logged; they say nothing about the folder.
    enum Result: String, CaseIterable, Hashable, Sendable {
        /// The very same folder. It may have been moved or renamed on its disk, see `isMoved`.
        case same
        /// Another folder at the original place, on the original disk. Needs the user's consent.
        case recreated
        /// On another disk, whatever its name or path is. Never accepted.
        case otherVolume
        case accessDenied
        /// On the original disk, but neither the original folder nor at its place.
        case otherFolder
        /// Nothing is there, while the original disk is connected.
        case missing
        /// Nothing is there, and the original disk is not connected.
        case volumeOffline
        /// The disk cannot be told apart for certain. Never accepted.
        case volumeUnidentified
        case unreadable
    }

    let id = UUID()
    let result: Result
    let previous: FolderPlace
    /// Where the chosen folder really is. Nil when it could not be identified.
    let selected: FolderPlace?

    /// The same folder in a new place, which the user should see.
    var isMoved: Bool {
        guard result == .same, let selected else { return false }
        return !FolderAuthorizer.isSamePath(selected.location, previous.location)
    }
    var needsConsent: Bool { result == .recreated }
    /// False: there is nothing to ask, and no consent can change that.
    var canBeAccepted: Bool { result == .same || result == .recreated }
}

/// Why a folder must not be used. Nothing was changed.
enum FolderRefusal: Error, Hashable, Sendable {
    /// Recreated, and the user has not agreed.
    case consentRequired
    /// The comparison was used already, or comes from another authorizer.
    case expired
    /// Not the folder that was shown any more. Compare and ask again.
    case changed
    case notAccepted(FolderComparison.Result)
}

/// Compares folders and lets one be used once:
///
///     let shown = await authorizer.compare(url, with: previous)
///     // Show it, and ask if `needsConsent`.
///     let folder = try await authorizer.authorize(shown, consent: answer)   // right before the move
actor FolderAuthorizer {
    private let volumes: any VolumeIdentifying
    private let connected: @Sendable () -> [MountedVolume]
    private var issued: Set<FolderComparison.ID> = []

    init(volumes: any VolumeIdentifying = SystemVolumeIdentity(),
         connected: @escaping @Sendable () -> [MountedVolume] = { MountedVolume.connected() }) {
        self.volumes = volumes
        self.connected = connected
    }

    /// The folder's identity, to be recorded before something is moved out of it.
    func place(of folder: URL) -> FolderPlace? { try? read(folder).get() }

    /// - Parameter selected: What the user chose. Without a choice, look at the original
    ///   place itself: `previous.location`.
    func compare(_ selected: URL, with previous: FolderPlace) -> FolderComparison {
        let comparison = look(at: selected, previous)
        if comparison.canBeAccepted { issued.insert(comparison.id) }
        return comparison
    }

    /// Call it right before the operation: the folder is checked again and must still be
    /// the one that was shown. Every comparison can be used once, for this one operation;
    /// consent is neither stored nor carried over to another folder.
    /// - Parameter consent: The user's answer about exactly this comparison.
    func authorize(_ comparison: FolderComparison, consent: Bool = false) throws -> FolderPlace {
        guard comparison.canBeAccepted else { throw FolderRefusal.notAccepted(comparison.result) }
        // Not used up by this: the user may still agree.
        guard consent || !comparison.needsConsent else { throw FolderRefusal.consentRequired }
        guard issued.remove(comparison.id) != nil, let shown = comparison.selected else { throw FolderRefusal.expired }
        let now = look(at: shown.location, comparison.previous)
        switch now.result {
        case .same, .recreated:
            guard now.result == comparison.result, now.selected == shown else { throw FolderRefusal.changed }
            return shown
        case .otherFolder, .missing: throw FolderRefusal.changed
        case .otherVolume, .accessDenied, .volumeOffline, .volumeUnidentified, .unreadable:
            throw FolderRefusal.notAccepted(now.result)
        }
    }

    // MARK: Looking

    private enum Failure: Error { case missing, notAFolder, denied, noVolume, failed }

    private func look(at url: URL, _ previous: FolderPlace) -> FolderComparison {
        func result(_ result: FolderComparison.Result, _ place: FolderPlace? = nil) -> FolderComparison {
            FolderComparison(result: result, previous: previous, selected: place)
        }
        switch read(url) {
        case let .success(place):
            // The disk first: the same number means nothing on another one.
            guard place.identity.isOn(volume: previous.identity.volumeID) else { return result(.otherVolume, place) }
            if place.identity.inode == previous.identity.inode { return result(.same, place) }
            return result(Self.isSamePath(place.location, previous.location) ? .recreated : .otherFolder, place)
        case .failure(.missing):
            let isConnected = MountedVolume.only(previous.identity.volumeID, in: connected()) != nil
            return result(isConnected ? .missing : .volumeOffline)
        case .failure(.notAFolder): return result(.otherFolder)
        case .failure(.denied): return result(.accessDenied)
        case .failure(.noVolume): return result(.volumeUnidentified)
        case .failure(.failed): return result(.unreadable)
        }
    }

    /// Opens the folder itself, so that a missing permission shows. Its content is not read.
    /// A symbolic link counts as the place it leads to, never as the place it is at.
    private func read(_ url: URL) -> Result<FolderPlace, Failure> {
        let handle = Darwin.open(url.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard handle >= 0 else {
            switch errno {
            case ENOENT: return .failure(.missing)
            case ENOTDIR: return .failure(.notAFolder)
            case EACCES, EPERM: return .failure(.denied)
            default: return .failure(.failed)
            }
        }
        defer { close(handle) }
        // Not the path that was asked for: a link in it may lead somewhere else.
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        var opened = stat(), found = stat()
        guard fstat(handle, &opened) == 0, fcntl(handle, F_GETPATH, &buffer) == 0 else { return .failure(.failed) }
        let path = String(cString: buffer)
        let location = URL(filePath: path, directoryHint: .isDirectory)
        guard let volume = volumes.volumeID(of: location), FileIdentity.isUsable(volume) else { return .failure(.noVolume) }
        // The disk was looked up by path: it must still lead to the opened folder.
        guard lstat(path, &found) == 0, found.st_dev == opened.st_dev, found.st_ino == opened.st_ino else {
            return .failure(.failed)
        }
        return .success(FolderPlace(location: location, identity: FileIdentity(volumeID: volume, inode: UInt64(opened.st_ino))))
    }

    /// The system reports `/tmp`, `/var` and `/etc` by their real place in `/private`.
    static func isSamePath(_ one: URL, _ other: URL) -> Bool {
        func plain(_ url: URL) -> String {
            var path = url.path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            for name in ["/tmp", "/var", "/etc"] where path == "/private" + name || path.hasPrefix("/private" + name + "/") {
                return String(path.dropFirst("/private".count))
            }
            return path
        }
        return plain(one) == plain(other)
    }
}

// MARK: Stored accesses

/// Lasting access to one original folder, kept in restore tickets.
struct StoredFolderAccess: Identifiable, Hashable, Sendable {
    /// Real path: show it, never log it.
    let location: URL
    let volumeID: String
    let tickets: Set<RestoreTicket.ID>

    var id: Set<RestoreTicket.ID> { tickets }
}

struct FolderAccessRemoval: Hashable, Sendable {
    /// Tickets that hold no folder access any more.
    let removed: Int
    /// Not removed for certain. `HistoryStore.status()` tells why.
    let failed: Int
}

extension HistoryStore {
    /// One entry for each folder, sorted by place. Tickets that cannot be opened are not
    /// included; `status()` counts them.
    func storedFolderAccesses() -> [StoredFolderAccess] {
        struct Key: Hashable { let volumeID, path: String }
        let holding = restoreTickets().filter { $0.folderBookmark != nil }
        return Dictionary(grouping: holding) {
            Key(volumeID: $0.identity.volumeID,
                path: URL(filePath: $0.original).deletingLastPathComponent().path(percentEncoded: false))
        }.map { key, tickets in
            StoredFolderAccess(location: URL(filePath: key.path, directoryHint: .isDirectory), volumeID: key.volumeID,
                               tickets: Set(tickets.map(\.id)))
        }.sorted { ($0.location.path(percentEncoded: false), $0.volumeID) < ($1.location.path(percentEncoded: false), $1.volumeID) }
    }

    /// Forgets the listed accesses and nothing else: the tickets stay, the folders and the
    /// Trash are not touched, and neither is what the user allowed in System Settings. To
    /// restore from Arın, the user chooses the folder again.
    @discardableResult
    func removeFolderAccesses(_ accesses: [StoredFolderAccess]) throws -> FolderAccessRemoval {
        let ids = accesses.reduce(into: Set()) { $0.formUnion($1.tickets) }
        let holding = restoreTickets().filter { ids.contains($0.id) && $0.folderBookmark != nil }
        // A store that cannot be read shows no tickets, which is not the same as none.
        let state = status().state
        guard state == .ready || ids.isEmpty || !holding.isEmpty else { throw HistoryError.restoreUnavailable(state) }
        var removed = 0, failed = 0
        for var ticket in holding {
            ticket.folderBookmark = nil
            do {
                try save(ticket, epoch: currentEpoch)
                removed += 1
            } catch { failed += 1 }
        }
        return FolderAccessRemoval(removed: removed, failed: failed)
    }
}
