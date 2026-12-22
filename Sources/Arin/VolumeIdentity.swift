import Foundation

// Which disk an item is on, for cleanup. An item is only moved to the Trash when its
// disk is known for certain: a restore ticket finds the item again by that identity.
// There is deliberately no option to skip this check.

/// The disk of a scanned item.
enum ScanVolume: Hashable, Sendable {
    /// The UUID of the only connected disk that has it.
    case identified(String)
    /// The scanner looked and could not tell. Listed, but never selectable.
    case unavailable
    /// Nobody looked, as with sample data. Real cleanup leaves such an item alone.
    case notRecorded

    /// Blank counts as missing.
    init(_ id: String?) {
        if let id, FileIdentity.isUsable(id) { self = .identified(id) } else { self = .unavailable }
    }
}

protocol VolumeIdentifying: Sendable {
    /// The UUID of the disk `url` is on now, or nil when there is none or when several
    /// connected disks have the same one.
    func volumeID(of url: URL) -> String?
}

struct SystemVolumeIdentity: VolumeIdentifying {
    func volumeID(of url: URL) -> String? {
        // A new URL: an existing one may still hold the answer from before a disk change.
        let values = try? URL(filePath: url.path(percentEncoded: false)).resourceValues(forKeys: [.volumeUUIDStringKey])
        guard let id = values?.volumeUUIDString else { return nil }
        return MountedVolume.only(id, in: MountedVolume.connected())?.id
    }
}
