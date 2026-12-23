import Foundation

/// Read-only scanner for the locations the user granted. Reads metadata only:
/// it lists directories and calls `lstat`, and never opens, moves or deletes files.
struct FileScanEngine: ScanEngine {
    var progressInterval: Duration = .milliseconds(100)
    /// Test hook: runs after a directory is listed, before its entries are inspected.
    var didList: (@Sendable (URL) -> Void)?
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()

    func start(_ request: ScanRequest) -> ScanSession {
        let hook = didList
        let volumes = volumes
        return ScanSession(request: request, totalItems: nil, progressInterval: progressInterval) { run in
            let walker = ScanWalker(request: request, run: run, didList: hook, volumes: volumes)
            try await walker.scan()
        }
    }
}

/// Metadata of one path, from `lstat`. Symbolic links are never followed.
struct ScanEntry {
    enum Failure: Error { case vanished, denied, failed }

    let url: URL
    let device: Int32
    let inode: UInt64
    let mode: mode_t
    let owner: uid_t
    /// BSD file flags, such as the immutable (locked) flag.
    let flags: UInt32
    let links: Int
    let logicalSize: Int64
    let allocatedSize: Int64
    let modified: Date
    /// Modification and status-change times in nanoseconds. The status-change time
    /// (ctime) moves on every write or metadata change and cannot be set back.
    let modifiedStamp: Int64
    let changedStamp: Int64

    /// Volume and file number: hard links and overlapping roots share it.
    var id: ScanItem.ID { .init("\(device):\(inode)") }
    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    var isRegularFile: Bool { mode & S_IFMT == S_IFREG }
    var isSymbolicLink: Bool { mode & S_IFMT == S_IFLNK }

    static func read(_ url: URL) -> Result<ScanEntry, Failure> {
        var info = stat()
        let code: Int32 = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return ENOENT }
            return lstat(path, &info) == 0 ? 0 : errno
        }
        switch code {
        case 0: break
        case ENOENT, ENOTDIR: return .failure(.vanished)
        case EACCES, EPERM: return .failure(.denied)
        default: return .failure(.failed)
        }
        let time = info.st_mtimespec
        let change = info.st_ctimespec
        return .success(ScanEntry(
            url: url, device: info.st_dev, inode: info.st_ino, mode: info.st_mode,
            owner: info.st_uid, flags: info.st_flags, links: Int(info.st_nlink), logicalSize: Int64(info.st_size),
            allocatedSize: Int64(info.st_blocks) * 512,
            modified: Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9),
            modifiedStamp: Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec),
            changedStamp: Int64(change.tv_sec) * 1_000_000_000 + Int64(change.tv_nsec)))
    }
}

/// One scan's traversal state. Lives inside a single task.
final class ScanWalker {
    private let request: ScanRequest
    private let rules: ScanRules
    private let run: ScanRun
    private let didList: (@Sendable (URL) -> Void)?
    /// Directories entered or measured, so loops and overlapping roots are visited once.
    private var visitedDirectories = Set<ScanItem.ID>()
    /// Files with several hard links whose space is already counted.
    private var countedLinks = Set<ScanItem.ID>()
    private var pending = 0
    private let volumes: any VolumeIdentifying
    /// The disk of the root being scanned; nothing on another disk is listed. Asked for
    /// every root, not kept by device number, which another disk can take over.
    private var volume = ScanVolume.unavailable

    init(request: ScanRequest, run: ScanRun, didList: (@Sendable (URL) -> Void)?, volumes: any VolumeIdentifying) {
        self.volumes = volumes
        self.request = request
        self.rules = ScanRules(request: request)
        self.run = run
        self.didList = didList
    }

    func scan() async throws {
        // Security-scoped access is held for the whole scan and released at the end.
        let granted = (request.roots + request.projects).filter { $0.startAccessingSecurityScopedResource() }
        defer { granted.forEach { $0.stopAccessingSecurityScopedResource() } }

        for root in await roots() {
            try await run.checkpoint()
            volume = ScanVolume(volumes.volumeID(of: root.url))
            try await start(root)
        }
        await flush()
    }

    /// A root gets the same rules as a folder found during the scan, and its
    /// ancestors are checked too: a folder picked inside a protected location is protected.
    private func start(_ root: ScanEntry) async throws {
        switch rootRule(root) {
        case let .protect(reason):
            if root.isDirectory {
                try await list(root, category: .other, risk: .protected, reason: reason, root: root)
            } else {
                await flush()
                await run.record(ScanItem(id: root.id, location: root.url, volume: volume, parentID: nil, category: .other,
                                          logicalSize: root.logicalSize, allocatedSize: root.allocatedSize,
                                          modified: root.modified, risk: .protected, reason: reason))
            }
        case .unsupported, .skip:
            await run.record(ScanIssue(kind: .unsupportedLocation, location: root.url))
        case let .candidate(category, risk, reason):
            if request.includes(category) {
                try await list(root, category: category, risk: risk, reason: reason, root: root)
            } else {
                await count()
            }
        case .descend:
            if root.isDirectory {
                try await directory(root, root: root, depth: 0)
            } else if root.isRegularFile {
                try await file(root, atTopLevel: true)
            }
        }
    }

    /// The first protecting ancestor wins. Otherwise the root's own rule applies.
    private func rootRule(_ root: ScanEntry) -> ScanRules.Directory {
        if let rule = rules.ancestorRule(of: root.url) { return rule }
        guard root.isDirectory else { return .descend }
        return rules.directory(root.url, hasSibling: ScanRules.siblingExists(of: root.url))
    }

    /// Requested roots and projects without symbolic links, duplicates or nesting.
    private func roots() async -> [ScanEntry] {
        var accepted: [(path: String, entry: ScanEntry)] = []
        let candidates = (request.roots + request.projects)
            .map { ($0, ScanRules.path($0)) }
            .sorted { $0.1.count < $1.1.count }
        for (url, path) in candidates {
            guard !accepted.contains(where: { ScanRules.contains($0.path, path) }) else { continue }
            guard !rules.isExcluded(url) else { continue }
            switch ScanEntry.read(url.standardizedFileURL) {
            case let .success(entry) where entry.isSymbolicLink:
                await run.record(ScanIssue(kind: .symbolicLinkSkipped, location: url))
            case let .success(entry):
                if !accepted.contains(where: { $0.entry.id == entry.id }) { accepted.append((path, entry)) }
            case let .failure(failure):
                await run.record(ScanIssue(kind: Self.kind(failure), location: url))
            }
        }
        return accepted.map(\.entry)
    }

    // MARK: Traversal

    private func directory(_ dir: ScanEntry, root: ScanEntry, depth: Int) async throws {
        guard visitedDirectories.insert(dir.id).inserted else { return }
        try await run.checkpoint()
        let names: [String]
        switch Self.names(in: dir.url) {
        case let .success(list): names = list.sorted()
        case let .failure(error):
            await run.record(ScanIssue(kind: error.kind, location: dir.url))
            return
        }
        didList?(dir.url)
        let topLevel = depth == 0 || dir.url.lastPathComponent == "Downloads"
        let siblings = Set(names)

        for name in names {
            let url = dir.url.appending(path: name, directoryHint: .notDirectory)
            let entry: ScanEntry
            switch ScanEntry.read(url) {
            case let .success(value): entry = value
            case let .failure(failure):
                await run.record(ScanIssue(kind: Self.kind(failure), location: url))
                continue
            }
            if entry.isSymbolicLink || rules.isExcluded(url) {
                await count()
                continue
            }
            if entry.device != root.device {
                await run.record(ScanIssue(kind: .unsupportedLocation, location: url))
                continue
            }
            if entry.isDirectory {
                try await subdirectory(entry, root: root, depth: depth + 1, siblings: siblings)
            } else if entry.isRegularFile {
                try await file(entry, atTopLevel: topLevel)
            } else {
                await count()
            }
        }
    }

    private func subdirectory(_ entry: ScanEntry, root: ScanEntry, depth: Int, siblings: Set<String>) async throws {
        switch rules.directory(entry.url, hasSibling: siblings.contains) {
        case .descend:
            await count()
            try await directory(entry, root: root, depth: depth)
        case .skip:
            await count()
        case .unsupported:
            await run.record(ScanIssue(kind: .unsupportedLocation, location: entry.url))
        case let .protect(reason):
            try await list(entry, category: .other, risk: .protected, reason: reason, root: root)
        case let .candidate(category, risk, reason):
            if request.includes(category) {
                try await list(entry, category: category, risk: risk, reason: reason, root: root)
            } else {
                await count()
            }
        }
    }

    private func file(_ entry: ScanEntry, atTopLevel: Bool) async throws {
        guard let match = rules.file(entry.url, size: entry.logicalSize, atTopLevel: atTopLevel),
              request.includes(match.category) else {
            countLinks(entry)
            await count()
            return
        }
        // A hard link whose space is already counted elsewhere is not listed again.
        guard countLinks(entry) else {
            await count()
            return
        }
        await flush()
        await run.begin(match.category)
        await run.record(ScanItem(id: entry.id, location: entry.url, volume: volume, parentID: nil, category: match.category,
                                  logicalSize: entry.logicalSize, allocatedSize: entry.allocatedSize,
                                  modified: entry.modified, risk: match.risk, reason: match.reason,
                                  fingerprint: FingerprintBuilder.single(entry)))
    }

    /// Measures a directory as one unit and reports it, then any protected
    /// folder found inside it as a separate protected item.
    private func list(_ entry: ScanEntry, category: ScanCategory, risk: ScanRisk, reason: ScanReason,
                      root: ScanEntry, parentID: ScanItem.ID? = nil) async throws {
        guard !visitedDirectories.contains(entry.id) else { return }
        await flush()
        await run.begin(category)
        let size = try await measure(entry, root: root, applyRules: risk != .protected)
        await flush()
        // A folder that holds excluded or protected content is never preselected.
        let risk: ScanRisk = size.withheld && risk == .low ? .review : risk
        await run.record(ScanItem(id: entry.id, location: entry.url, volume: volume, parentID: parentID, category: category,
                                  logicalSize: size.logical, allocatedSize: size.allocated,
                                  modified: entry.modified, risk: risk, reason: reason,
                                  fingerprint: size.complete ? size.fingerprint.finish() : nil))
        for (child, childReason) in size.protected {
            try await list(child, category: .other, risk: .protected, reason: childReason,
                           root: root, parentID: entry.id)
        }
    }

    private struct Measurement {
        var logical: Int64 = 0
        var allocated: Int64 = 0
        /// Excluded or protected content was left out of the size.
        var withheld = false
        /// False when something inside could not be read: no fingerprint then.
        var complete = true
        var fingerprint = FingerprintBuilder()
        var protected: [(ScanEntry, ScanReason)] = []
    }

    /// Adds up a directory's files without following links or leaving the volume.
    /// Excluded locations are left out. Unless the directory is protected itself,
    /// protected and unsupported folders inside it are left out too. Unreadable
    /// subfolders are reported, so the size is known to be partial.
    private func measure(_ top: ScanEntry, root: ScanEntry, applyRules: Bool) async throws -> Measurement {
        var result = Measurement()
        result.fingerprint.add(top, path: "")
        var stack = [(entry: top, path: "")]
        while let (dir, base) = stack.popLast() {
            guard visitedDirectories.insert(dir.id).inserted else { continue }
            try await run.checkpoint()
            let names: [String]
            switch Self.names(in: dir.url) {
            case let .success(list): names = list
            case let .failure(error) where error.kind == .itemVanished:
                result.complete = false
                continue
            case let .failure(error):
                result.complete = false
                await run.record(ScanIssue(kind: error.kind, location: dir.url))
                continue
            }
            for name in names {
                let url = dir.url.appending(path: name, directoryHint: .notDirectory)
                let path = base.isEmpty ? name : base + "/" + name
                guard case let .success(entry) = ScanEntry.read(url) else {
                    result.complete = false
                    await count()
                    continue
                }
                result.fingerprint.add(entry, path: path)
                guard entry.device == root.device, !entry.isSymbolicLink else {
                    await count()
                    continue
                }
                if rules.isExcluded(url) {
                    result.withheld = true
                    await count()
                    continue
                }
                if entry.isDirectory, applyRules {
                    switch rules.directory(url, hasSibling: { _ in false }) {
                    case let .protect(reason):
                        result.withheld = true
                        result.protected.append((entry, reason))
                        await count()
                        continue
                    case .unsupported:
                        result.withheld = true
                        await run.record(ScanIssue(kind: .unsupportedLocation, location: url))
                        continue
                    case .descend, .skip, .candidate:
                        break
                    }
                }
                if entry.isDirectory {
                    stack.append((entry, path))
                } else if countLinks(entry) {
                    result.logical += entry.logicalSize
                    result.allocated += entry.allocatedSize
                }
                await count()
            }
        }
        return result
    }

    // MARK: Helpers

    /// Returns false when this hard-linked file was already counted.
    @discardableResult
    private func countLinks(_ entry: ScanEntry) -> Bool {
        entry.links < 2 || countedLinks.insert(entry.id).inserted
    }

    private func count() async {
        pending += 1
        if pending >= 256 { await flush() }
    }

    private func flush() async {
        await run.skip(pending)
        pending = 0
    }

    private struct ListError: Error { let kind: ScanIssue.Kind }

    private static func names(in url: URL) -> Result<[String], ListError> {
        do {
            return .success(try FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false)))
        } catch {
            return .failure(ListError(kind: kind(error)))
        }
    }

    private static func kind(_ failure: ScanEntry.Failure) -> ScanIssue.Kind {
        switch failure {
        case .vanished: .itemVanished
        case .denied: .permissionDenied
        case .failed: .readFailed
        }
    }

    private static func kind(_ error: Error) -> ScanIssue.Kind {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain {
            if error.code == NSFileReadNoPermissionError { return .permissionDenied }
            if error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError { return .itemVanished }
        }
        let posix = (error.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap {
            $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil
        } ?? (error.domain == NSPOSIXErrorDomain ? Int32(error.code) : 0)
        switch posix {
        case EACCES, EPERM: return .permissionDenied
        case ENOENT, ENOTDIR: return .itemVanished
        default: return .readFailed
        }
    }
}
