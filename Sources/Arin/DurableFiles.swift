import Foundation
import os

/// File operations of the history folder. A result is only a success when it also
/// survives a power failure. Errors carry no path.
struct DurableFiles: Sendable {
    enum Step: Hashable, Sendable, CaseIterable {
        case makeFolder, create, write, syncFile, rename, remove, syncFolder, excludeFromBackup, deleteKey
    }

    enum Outcome: Hashable, Sendable {
        case saved
        /// The old file is still there, untouched.
        case notSaved
        /// Replaced or not, and permanent or not: nobody knows.
        case uncertain
    }

    enum Failure: Error { case failed, notAFile }

    /// Called before every step; tests throw here to fail or "crash" at that point.
    var check: @Sendable (Step) throws -> Void = { _ in }

    // MARK: Writing

    func write(_ data: Data, to target: URL) -> Outcome {
        let folder = target.deletingLastPathComponent()
        let temporary = folder.appending(path: Self.temporaryName(), directoryHint: .notDirectory)
        do {
            try create(data, at: temporary)
        } catch {
            try? remove(temporary)
            return .notSaved
        }
        do {
            try check(.rename)
            guard rename(path(temporary), path(target)) == 0 else { throw Failure.failed }
        } catch {
            try? remove(temporary)
            return .uncertain
        }
        return (try? sync(folder)) == nil ? .uncertain : .saved
    }

    /// Whether a file can be written to the folder at the moment. Leaves nothing behind.
    func canWrite(in folder: URL) -> Bool {
        let temporary = folder.appending(path: Self.temporaryName(), directoryHint: .notDirectory)
        let created: Void? = try? create(Data(repeating: 0, count: 4_096), at: temporary)
        let removed: Void? = try? remove(temporary)
        return created != nil && removed != nil
    }

    private func create(_ data: Data, at url: URL) throws {
        try check(.create)
        let file = open(path(url), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw Failure.failed }
        defer { close(file) }
        try check(.write)
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(file, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Failure.failed }
                offset += count
            }
        }
        try check(.syncFile)
        guard fcntl(file, F_FULLFSYNC) == 0 else { throw Failure.failed }
    }

    // MARK: Folders

    /// Makes the names in the folder permanent.
    func sync(_ folder: URL) throws {
        try check(.syncFolder)
        let file = open(path(folder), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard file >= 0 else { throw Failure.failed }
        defer { close(file) }
        // `fsync` alone may leave the data in the cache of the drive.
        guard fcntl(file, F_FULLFSYNC) == 0 else { throw Failure.failed }
    }

    /// Creates the folder and its missing parents, private to the user.
    /// - Returns: False when it was there already.
    @discardableResult
    func makeFolder(_ folder: URL) throws -> Bool {
        if exists(folder) { return false }
        let parent = folder.deletingLastPathComponent()
        if parent.pathComponents.count < folder.pathComponents.count { try makeFolder(parent) }
        try check(.makeFolder)
        guard mkdir(path(folder), 0o700) == 0 else { throw Failure.failed }
        do {
            try sync(parent)
        } catch {
            // Otherwise the next attempt would take the folder for permanent.
            rmdir(path(folder))
            throw error
        }
        return true
    }

    /// Names in the folder; nil when there is no such folder.
    func names(in folder: URL) throws -> [String]? {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: path(folder))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw Failure.failed
        }
    }

    // MARK: Single files

    /// Reads a regular file. Links are not followed.
    func read(_ url: URL, limit: Int) throws -> Data {
        guard isRegularFile(url) else { throw Failure.notAFile }
        let file = open(path(url), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw Failure.failed }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do { return try handle.read(upToCount: limit) ?? Data() } catch { throw Failure.failed }
    }

    /// Removes a file or an empty folder. Fine when it is already gone.
    func remove(_ url: URL) throws {
        try check(.remove)
        guard Darwin.remove(path(url)) == 0 || errno == ENOENT else { throw Failure.failed }
    }

    /// Never replaces anything.
    func move(_ url: URL, to target: URL) throws {
        try check(.rename)
        guard renamex_np(path(url), path(target), UInt32(RENAME_EXCL)) == 0 else { throw Failure.failed }
    }

    /// True as well when it cannot be told, so that nothing is taken for gone.
    func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(path(url), &info) == 0 || errno != ENOENT
    }

    func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(path(url), &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    // MARK: Temporary files

    private static func temporaryName() -> String { ".\(UUID().uuidString).tmp" }

    static func isTemporary(_ name: String) -> Bool {
        name.hasPrefix(".") && name.hasSuffix(".tmp") && UUID(uuidString: String(name.dropFirst().dropLast(4))) != nil
    }

    // MARK: Backup

    /// Sets the exclusion if it is missing and reads it back.
    func excludeFromBackup(_ folder: URL) -> Bool {
        if isExcludedFromBackup(folder) { return true }
        guard (try? check(.excludeFromBackup)) != nil else { return false }
        var url = fresh(folder)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return isExcludedFromBackup(folder)
    }

    func isExcludedFromBackup(_ folder: URL) -> Bool {
        (try? fresh(folder).resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
    }

    /// Resource values are cached per URL.
    private func fresh(_ url: URL) -> URL { URL(fileURLWithPath: path(url), isDirectory: true) }

    private func path(_ url: URL) -> String { url.path(percentEncoded: false) }
}

/// Keeps a second running Arın away from the history folder. The lock is on the folder
/// itself, so there is no lock file that could be deleted or left behind, and the
/// system releases it when the app quits or crashes. Stores in the same process share it.
final class FolderLock: Sendable {
    enum Failure: Error { case missing, inUse, failed }

    private struct Key: Hashable { let device: dev_t, inode: ino_t }
    private struct Held { let file: Int32; var owners: Int }

    private static let held = OSAllocatedUnfairLock<[Key: Held]>(initialState: [:])
    private let key: Key

    init(_ folder: URL) throws {
        let file = open(folder.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard file >= 0 else { throw errno == ENOENT ? Failure.missing : Failure.failed }
        var info = stat()
        guard fstat(file, &info) == 0 else { close(file); throw Failure.failed }
        let key = Key(device: info.st_dev, inode: info.st_ino)
        let failure: Failure? = Self.held.withLock { held in
            if held[key] != nil {
                held[key]?.owners += 1
                close(file)
                return nil
            }
            guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
                let failure = errno == EWOULDBLOCK ? Failure.inUse : .failed
                close(file)
                return failure
            }
            held[key] = Held(file: file, owners: 1)
            return nil
        }
        if let failure { throw failure }
        self.key = key
    }

    deinit {
        Self.held.withLock { [key] held in
            guard let current = held[key] else { return }
            if current.owners > 1 {
                held[key]?.owners -= 1
            } else {
                held[key] = nil
                close(current.file)
            }
        }
    }

    /// False when the folder was deleted or replaced meanwhile.
    func covers(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.path(percentEncoded: false), &info) == 0 && Key(device: info.st_dev, inode: info.st_ino) == key
    }
}
