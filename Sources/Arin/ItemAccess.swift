import Foundation

// Hands a real item to the interface for Finder or Quick Look: only after checking that
// it still is the same item on the same disk, and only for as long as it is needed.
// Changes nothing and keeps nothing on disk.

/// The item that is expected at a location: a scanned item where it was found, or a moved
/// one where it is now, `ItemTarget(record.item, at: record.trashed)`.
struct ItemTarget: Hashable, Sendable {
    let location: URL
    let id: ScanItem.ID
    let volume: ScanVolume

    init(_ item: ScanItem, at location: URL? = nil) {
        self.location = location ?? item.location
        id = item.id
        volume = item.volume
    }

    /// The item that was just read at a location.
    init(_ entry: ScanEntry, volume: ScanVolume) {
        location = entry.url
        id = entry.id
        self.volume = volume
    }

    /// The item's number on its disk. The other part of `id`, the device number, changes
    /// when the disk is connected again; which disk it is, `volume` tells.
    fileprivate var inode: UInt64? { id.rawValue.split(separator: ":").last.flatMap { UInt64($0) } }
}

/// Starts and stops the sandbox access of a location the user chose.
protocol ScopedAccess: Sendable {
    func start(_ url: URL) -> Bool
    func stop(_ url: URL)
}

struct SystemScopedAccess: ScopedAccess {
    func start(_ url: URL) -> Bool { url.startAccessingSecurityScopedResource() }
    func stop(_ url: URL) { url.stopAccessingSecurityScopedResource() }
}

/// A verified location with temporary access. Keep it while the preview is open and call
/// `close()` when it closes. Access also ends when the last reference goes away, so a view
/// that disappears cannot leave it open.
final class ItemAccess: Sendable {
    enum Purpose: Sendable {
        /// Show it in Finder. Reads no content.
        case reveal
        /// Quick Look reads the content, which for an item that is only in iCloud would
        /// start a download. Such an item is refused.
        case preview
    }

    /// Why there is no location. None of these says that an item was deleted, except
    /// `missing`, and that only on the item's own disk.
    enum Refusal: String, Error, Hashable, Sendable {
        case missing
        /// Another item is there now, or a symbolic link.
        case changed
        case permissionDenied
        case unreadable
        case volumeIdentityUnavailable
        case volumeIdentityChanged
        /// Only in iCloud. Can be shown in Finder.
        case notDownloaded
    }

    let url: URL
    private let target: ItemTarget
    private let purpose: Purpose
    private let volumes: any VolumeIdentifying
    private let grants: Grants

    private init(_ target: ItemTarget, _ purpose: Purpose, _ volumes: any VolumeIdentifying, _ grants: Grants) {
        url = target.location
        self.target = target
        self.purpose = purpose
        self.volumes = volumes
        self.grants = grants
    }

    deinit { grants.end() }

    /// Checks the item off the main thread; a network disk can be slow to answer.
    /// - Parameter scopes: Locations the user gave access to, such as the roots of the scan.
    /// - Throws: `Refusal`. No access is left open then.
    static func open(_ target: ItemTarget, for purpose: Purpose, scopes: [URL],
                     access: any ScopedAccess = SystemScopedAccess(),
                     volumes: any VolumeIdentifying = SystemVolumeIdentity()) async throws -> ItemAccess {
        let grants = Grants(scopes, access)
        if let refusal = check(target, purpose, volumes) {
            grants.end()
            throw refusal
        }
        return ItemAccess(target, purpose, volumes, grants)
    }

    /// Checks again, such as right before a second preview. Nil while the location may be
    /// used; `closed` access is never usable again.
    func problem() async -> Refusal? {
        grants.isOpen ? Self.check(target, purpose, volumes) : .permissionDenied
    }

    /// Ends the access. Calling it again does nothing.
    func close() { grants.end() }

    // MARK: Checks

    private static func check(_ target: ItemTarget, _ purpose: Purpose,
                              _ volumes: any VolumeIdentifying) -> Refusal? {
        let entry: ScanEntry
        switch ScanEntry.read(target.location) {
        case let .success(value): entry = value
        case .failure(.vanished):
            // Without its disk nobody can tell whether the item is gone.
            return volumeProblem(target, at: target.location.deletingLastPathComponent(), volumes) ?? .missing
        case .failure(.denied): return .permissionDenied
        case .failure(.failed): return .unreadable
        }
        if let problem = volumeProblem(target, at: target.location, volumes) { return problem }
        // Only after the disk was verified: on another one the same number means nothing.
        guard entry.inode == target.inode, !entry.isSymbolicLink else { return .changed }
        if purpose == .preview, entry.flags & UInt32(SF_DATALESS) != 0 { return .notDownloaded }
        return nil
    }

    private static func volumeProblem(_ target: ItemTarget, at url: URL, _ volumes: any VolumeIdentifying) -> Refusal? {
        guard case let .identified(expected) = target.volume, FileIdentity.isUsable(expected),
              case let .identified(current) = ScanVolume(volumes.volumeID(of: url)) else { return .volumeIdentityUnavailable }
        return FileIdentity.isSame(current, expected) ? nil : .volumeIdentityChanged
    }

    /// Stops exactly what it started, once.
    private final class Grants: @unchecked Sendable {
        private let lock = NSLock()
        private let access: any ScopedAccess
        private var started: [URL]
        private var ended = false

        init(_ scopes: [URL], _ access: any ScopedAccess) {
            self.access = access
            started = scopes.filter(access.start)
        }

        var isOpen: Bool { lock.withLock { !ended } }

        func end() {
            let urls = lock.withLock {
                defer { started = []; ended = true }
                return started
            }
            urls.forEach(access.stop)
        }
    }
}
