import Foundation

/// Read-only scanner for the locations the user granted. Reads metadata only:
/// it lists directories and calls `lstat`, and never opens, moves or deletes files.
struct FileScanEngine: ScanEngine {
    var progressInterval: Duration = .milliseconds(100)
    /// Test hook: runs after a directory is listed, before its entries are inspected.
    var didList: (@Sendable (URL) -> Void)?

    func start(_ request: ScanRequest) -> ScanSession {
        let hook = didList
        return ScanSession(request: request, totalItems: nil, progressInterval: progressInterval) { run in
            let walker = ScanWalker(request: request, run: run, didList: hook)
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
    let links: Int
    let logicalSize: Int64
    let allocatedSize: Int64
    let modified: Date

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
        return .success(ScanEntry(
            url: url, device: info.st_dev, inode: info.st_ino, mode: info.st_mode,
            links: Int(info.st_nlink), logicalSize: Int64(info.st_size),
            allocatedSize: Int64(info.st_blocks) * 512,
            modified: Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9)))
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

    init(request: ScanRequest, run: ScanRun, didList: (@Sendable (URL) -> Void)?) {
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
            if root.isDirectory {
                try await directory(root, root: root, depth: 0)
            } else if root.isRegularFile {
                try await file(root, atTopLevel: true)
            }
        }
        await flush()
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
        await run.record(ScanItem(id: entry.id, location: entry.url, parentID: nil, category: match.category,
                                  logicalSize: entry.logicalSize, allocatedSize: entry.allocatedSize,
                                  modified: entry.modified, risk: match.risk, reason: match.reason))
    }

    /// Measures a directory as one unit and reports it.
    private func list(_ entry: ScanEntry, category: ScanCategory, risk: ScanRisk,
                      reason: ScanReason, root: ScanEntry) async throws {
        guard !visitedDirectories.contains(entry.id) else { return }
        await flush()
        await run.begin(category)
        let size = try await measure(entry, root: root)
        await flush()
        await run.record(ScanItem(id: entry.id, location: entry.url, parentID: nil, category: category,
                                  logicalSize: size.logical, allocatedSize: size.allocated,
                                  modified: entry.modified, risk: risk, reason: reason))
    }

    /// Adds up a directory's files without following links or leaving the volume.
    /// Unreadable subfolders are reported, so the size is known to be partial.
    private func measure(_ top: ScanEntry, root: ScanEntry) async throws -> (logical: Int64, allocated: Int64) {
        var logical: Int64 = 0
        var allocated: Int64 = 0
        var stack = [top]
        while let dir = stack.popLast() {
            guard visitedDirectories.insert(dir.id).inserted else { continue }
            try await run.checkpoint()
            let names: [String]
            switch Self.names(in: dir.url) {
            case let .success(list): names = list
            case let .failure(error) where error.kind == .itemVanished: continue
            case let .failure(error):
                await run.record(ScanIssue(kind: error.kind, location: dir.url))
                continue
            }
            for name in names {
                guard case let .success(entry) = ScanEntry.read(dir.url.appending(path: name, directoryHint: .notDirectory)),
                      entry.device == root.device, !entry.isSymbolicLink else {
                    await count()
                    continue
                }
                if entry.isDirectory {
                    stack.append(entry)
                } else if countLinks(entry) {
                    logical += entry.logicalSize
                    allocated += entry.allocatedSize
                }
                await count()
            }
        }
        return (logical, allocated)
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
