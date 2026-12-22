import Foundation

/// A new, private temporary folder for one check. Everything the check writes or
/// changes is inside it, and only this folder is removed at the end.
struct SelfTestWorkspace: Sendable {
    struct Stamp: Hashable {
        let id: ScanItem.ID
        let size, modified, changed: Int64
    }

    private struct InvalidPath: Error {}

    private let folder: URL
    private let id: ScanItem.ID
    /// The same folder, as the checks should address it.
    let root: URL

    init(in base: URL) throws {
        folder = base.appending(path: "ArinSelfTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        // Fails when the name is taken: an existing folder is never used.
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let entry = try ScanEntry.read(folder).get()
        id = entry.id
        // In the signed app the temporary folder is in ~/Library/Containers, which the
        // scan rules leave alone. The rules get no exception for that: the folder is
        // addressed by its file number instead, a path that names no protected place.
        let plain = folder.standardizedFileURL
        root = Self.isNeutral(plain) ? plain
            : URL(filePath: "/.vol/\(entry.device)/\(entry.inode)", directoryHint: .isDirectory)
        guard Self.isNeutral(root), case let .success(same) = ScanEntry.read(root), same.id == id else {
            try? FileManager.default.removeItem(at: folder)
            throw SelfTestFailure(InvalidPath(), reason: .workspaceUnavailable)
        }
    }

    private static func isNeutral(_ url: URL) -> Bool {
        ScanRules(request: ScanRequest(roots: [])).ancestorRule(of: url.appending(path: "tree/item")) == nil
    }

    /// Removes the folder, if it is still the one made here. Links inside are removed,
    /// not followed.
    func remove() -> Bool {
        guard case let .success(entry) = ScanEntry.read(folder), entry.id == id, entry.isDirectory else { return false }
        return (try? FileManager.default.removeItem(at: folder)) != nil
    }

    // MARK: Files

    func url(_ path: String) throws -> URL {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw InvalidPath() }
        return root.appending(path: path, directoryHint: .notDirectory)
    }

    func write(_ path: String, _ size: Int, byte: UInt8 = 0) throws {
        let file = try url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: size).write(to: file)
    }

    func link(_ path: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(at: url(path), withDestinationURL: url(target))
    }

    func delete(_ path: String) throws { try FileManager.default.removeItem(at: url(path)) }

    /// Puts another file of the same size in its place.
    func replace(_ path: String) throws {
        let size = try ScanEntry.read(url(path)).get().logicalSize
        try write("replacement", Int(size), byte: 1)
        try delete(path)
        try FileManager.default.moveItem(at: url("replacement"), to: url(path))
    }

    /// Changes the contents, but keeps the size and sets the modification time back.
    func rewriteQuietly(_ path: String) throws {
        let before = try ScanEntry.read(url(path)).get()
        try write(path, Int(before.logicalSize), byte: 1)
        let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)),
                     timespec(tv_sec: Int(before.modifiedStamp / 1_000_000_000),
                              tv_nsec: Int(before.modifiedStamp % 1_000_000_000))]
        guard utimensat(AT_FDCWD, try url(path).path(percentEncoded: false), times, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Identity, size and times of everything in the folder.
    func snapshot() throws -> [String: Stamp] {
        var result: [String: Stamp] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path(percentEncoded: false)) {
            let entry = try ScanEntry.read(url(path)).get()
            result[path] = Stamp(id: entry.id, size: entry.logicalSize,
                                 modified: entry.modifiedStamp, changed: entry.changedStamp)
        }
        return result
    }
}
