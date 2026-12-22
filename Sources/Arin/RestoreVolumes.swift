import AppKit

// Which disks are connected, and which one is the startup disk. Reads volume
// information only: no folder is opened, no permission is needed.

struct MountedVolume: Hashable, Sendable {
    /// Volume UUID. Nil or blank when it could not be read; such a volume matches no ticket.
    let id: String?
    let name: String
    /// Without a trailing slash, except for "/" itself.
    let root: String

    init(id: String?, name: String, root: String) {
        self.id = id
        self.name = name
        self.root = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
    }

    /// The ticket's volume among the connected ones.
    static func holding(_ ticket: RestoreTicket, in volumes: [MountedVolume]) -> MountedVolume? {
        only(ticket.identity.volumeID, in: volumes)
    }

    /// The volume with this UUID. Only the UUID counts: another disk can have the same
    /// name and even the same mount path. Two disks with the same UUID, such as a block
    /// copy, cannot be told apart, so neither is used.
    static func only(_ id: String, in volumes: [MountedVolume]) -> MountedVolume? {
        let matches = joiningStartup(volumes).filter { FileIdentity.isSame($0.id, id) }
        return matches.count == 1 ? matches[0] : nil
    }

    /// The startup disk is mounted as a system and a data volume that share one UUID in
    /// Foundation. If both are listed, they are one disk and not two copies.
    private static func joiningStartup(_ volumes: [MountedVolume]) -> [MountedVolume] {
        guard let system = volumes.first(where: { $0.root == StartupVolume.systemRoot }) else { return volumes }
        return volumes.filter { $0.root != StartupVolume.dataRoot || $0.id != system.id }
    }

    /// Asks once. Call it at launch and after an event from `VolumeEvents`, never on a
    /// timer, and not on the main thread: a network volume can be slow to answer.
    static func connected() -> [MountedVolume] {
        let keys: [URLResourceKey] = [.volumeUUIDStringKey, .volumeNameKey]
        return (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys) ?? []).map { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            return MountedVolume(id: values?.volumeUUIDString, name: values?.volumeName ?? "",
                                 root: url.path(percentEncoded: false))
        }
    }
}

/// The disk macOS was started from. Can only be made by `verified`, so having one means
/// that the check succeeded.
///
/// macOS splits that disk into a sealed system volume at `/` and a data volume that
/// holds everything a user can delete. Each has its own UUID. Foundation reports the
/// data volume's for both, which is also what `FileIdentity.volumeID` holds, while
/// `getattrlist` reports the system volume's for `/`. The two must not be mixed.
struct StartupVolume: Hashable, Sendable {
    static let systemRoot = "/"
    static let dataRoot = "/System/Volumes/Data"

    /// The data volume's UUID.
    let id: String

    private init(id: String) { self.id = id }

    /// What macOS says about one mount point.
    struct Facts: Hashable, Sendable {
        /// Where the volume is really mounted, from `statfs`.
        var mountPoint: String?
        /// Foundation's `volumeUUIDString` and `volumeIsRootFileSystem`.
        var id: String?
        var isRoot: Bool?
        /// The volume's own UUID, from `getattrlist`.
        var ownID: String?
    }

    /// Nil unless every answer agrees. Without a verified startup disk nothing expires.
    static func verified(system: Facts, data: Facts) -> StartupVolume? {
        guard system.mountPoint == systemRoot, data.mountPoint == dataRoot,
              system.isRoot == true, data.isRoot == true,
              let id = data.id, FileIdentity.isUsable(id), system.id == id, data.ownID == id else { return nil }
        return StartupVolume(id: id)
    }

    static func current() -> StartupVolume? {
        verified(system: facts(at: systemRoot), data: facts(at: dataRoot))
    }

    private static func facts(at path: String) -> Facts {
        var facts = Facts()
        var info = statfs()
        if statfs(path, &info) == 0 {
            facts.mountPoint = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
        let values = try? URL(filePath: path, directoryHint: .isDirectory)
            .resourceValues(forKeys: [.volumeUUIDStringKey, .volumeIsRootFileSystemKey])
        facts.id = values?.volumeUUIDString
        facts.isRoot = values?.volumeIsRootFileSystem

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(bitPattern: Int32(truncatingIfNeeded: ATTR_VOL_INFO)) | attrgroup_t(ATTR_VOL_UUID)
        // The length of the answer, then the UUID.
        var answer = [UInt8](repeating: 0, count: 4 + 16)
        if getattrlist(path, &request, &answer, answer.count, 0) == 0 {
            facts.ownID = NSUUID(uuidBytes: Array(answer[4...])).uuidString
        }
        return facts
    }
}

/// Tells when a disk was connected or disconnected while the app is open, so that
/// nothing has to be polled.
enum VolumeEvents {
    /// Carries no name or path; ask `MountedVolume.connected()` once per event. Several
    /// events in a row may arrive as one. Subscribe before the first check, so that no
    /// change in between is missed. Ends when the listening task is cancelled.
    static func changes(in center: NotificationCenter = NSWorkspace.shared.notificationCenter) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let observers = Observers(center: center)
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
                observers.add(name) { continuation.yield() }
            }
            continuation.onTermination = { _ in observers.removeAll() }
        }
    }

    /// Unchecked: filled before it is shared, then only emptied once on termination.
    private final class Observers: @unchecked Sendable {
        private let center: NotificationCenter
        private var tokens: [NSObjectProtocol] = []

        init(center: NotificationCenter) { self.center = center }

        func add(_ name: Notification.Name, _ action: @escaping @Sendable () -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: nil) { _ in action() })
        }

        func removeAll() { tokens.forEach(center.removeObserver) }
    }
}
