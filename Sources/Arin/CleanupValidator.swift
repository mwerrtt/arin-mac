import Foundation

/// Checks a scanned item against the disk and the current rules, right before it
/// is planned or acted on. Reads metadata only and changes nothing.
///
/// Order: disk, identity, rules, content, permissions, then the disk once more. The
/// first failing check gives the reason.
struct CleanupValidator: Sendable {
    enum Check: Equatable {
        case passed(CleanupFingerprint)
        case skipped(CleanupSkipReason)

        var reason: CleanupSkipReason? {
            if case let .skipped(reason) = self { return reason }
            return nil
        }
    }

    var volumes: any VolumeIdentifying = SystemVolumeIdentity()
    let rules: ScanRules
    private let roots: [String]
    private let apps: any RunningApplications

    /// - Parameters:
    ///   - request: The scan's request with the user's *current* protection list,
    ///     so locations protected after the scan are honoured.
    ///   - apps: Running apps; an item whose owner app is open is left alone.
    init(request: ScanRequest, apps: any RunningApplications = WorkspaceApplications()) {
        rules = ScanRules(request: request)
        roots = (request.roots + request.projects).map(ScanRules.path)
        self.apps = apps
    }

    /// Nil when the item may be cleaned, otherwise why not.
    func validate(_ item: ScanItem) -> CleanupSkipReason? {
        check(item).reason
    }

    /// - Parameter expected: The fingerprint to match, such as the one taken when the
    ///   plan was made. Defaults to the scan's fingerprint. Any difference skips the
    ///   item as `modified`.
    func check(_ item: ScanItem, expected: ItemFingerprint? = nil) -> Check {
        let expected = expected ?? item.fingerprint
        let url = item.location.standardizedFileURL

        // Identity: the same file, at the same path, still there.
        let entry: ScanEntry
        switch ScanEntry.read(url) {
        case let .success(value): entry = value
        case .failure(.vanished): return .skipped(.missing)
        case .failure(.denied): return .skipped(.permissionDenied)
        case .failure(.failed): return .skipped(.readFailed)
        }
        if entry.isSymbolicLink { return .skipped(.typeChanged) }
        if let problem = volumeProblem(item, at: url) { return .skipped(problem) }
        // Volume and file number: a moved-in replacement has a different one.
        guard entry.id == item.id else { return .skipped(.identityChanged) }
        guard entry.isDirectory || entry.isRegularFile else { return .skipped(.typeChanged) }

        // Rules, with the current settings. Protection comes first.
        if rules.isExcluded(url) { return .skipped(.nowExcluded) }
        switch rules.ancestorRule(of: url) {
        case .protect?: return .skipped(.nowProtected)
        case .unsupported?, .skip?: return .skipped(.unsupportedLocation)
        case .descend?, .candidate?, nil: break
        }
        if entry.isDirectory {
            switch rules.directory(url, hasSibling: ScanRules.siblingExists(of: url)) {
            case .protect: return .skipped(.nowProtected)
            case .unsupported, .skip: return .skipped(.unsupportedLocation)
            case .descend: return .skipped(.noLongerCandidate)
            case let .candidate(category, _, reason):
                guard category == item.category, reason == item.reason else { return .skipped(.noLongerCandidate) }
            }
        } else {
            guard let match = rules.file(url, size: entry.logicalSize, atTopLevel: isTopLevel(url)),
                  match.category == item.category else { return .skipped(.noLongerCandidate) }
        }

        // The owner app must be closed, so it is not writing into the item.
        if CleanupOwners.bundleIdentifiers(for: item).contains(where: apps.isRunning) {
            return .skipped(.ownerAppRunning)
        }

        // Content: everything inside must be readable and unchanged since the scan.
        // Protected content inside a folder is reported first, as the more useful reason.
        let content: Content
        switch measure(entry) {
        case let .measured(value): content = value
        case let .failed(reason): return .skipped(reason)
        }
        guard content.logical == item.logicalSize else { return .skipped(.modified) }
        guard let modified = item.modified, entry.modified == modified else { return .skipped(.modified) }
        // Locks and permissions also change ctime, so they are checked before the
        // fingerprint, which would only say "modified".
        if let problem = permissionProblem(entry) { return .skipped(problem) }
        if let expected, expected != content.fingerprint { return .skipped(.modified) }
        // Measuring a large folder takes a while: the disk may have been swapped since.
        if let problem = volumeProblem(item, at: url) { return .skipped(problem) }
        return .passed(content.fingerprint)
    }

    /// Asks the system every time; an earlier answer proves nothing about now.
    private func volumeProblem(_ item: ScanItem, at url: URL) -> CleanupSkipReason? {
        guard case let .identified(expected) = item.volume, FileIdentity.isUsable(expected),
              case let .identified(current) = ScanVolume(volumes.volumeID(of: url)) else { return .volumeIdentityUnavailable }
        return FileIdentity.isSame(current, expected) ? nil : .volumeIdentityChanged
    }

    private func isTopLevel(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        return parent.lastPathComponent == "Downloads" || roots.contains(ScanRules.path(parent))
    }

    // MARK: Content

    private struct Content {
        let logical: Int64
        let fingerprint: ItemFingerprint
    }

    private enum Measurement {
        case measured(Content)
        case failed(CleanupSkipReason)
    }

    /// Adds up an item the way the scanner does (no links followed, same volume,
    /// hard links once) and fingerprints its metadata. Anything that cannot be read
    /// fails the check: a folder that cannot be fully seen cannot be verified.
    private func measure(_ top: ScanEntry) -> Measurement {
        var logical: Int64 = 0
        var fingerprint = FingerprintBuilder()
        fingerprint.add(top, path: "")
        var stack = [(entry: top, path: "")]
        var visited = Set<ScanItem.ID>()
        var links = Set<ScanItem.ID>()
        if top.isRegularFile { logical = top.logicalSize }

        while top.isDirectory, let (dir, base) = stack.popLast() {
            if Task.isCancelled { return .failed(.cancelled) }
            guard visited.insert(dir.id).inserted else { continue }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: dir.url.path(percentEncoded: false))
            } catch {
                return .failed(Self.reason(for: error))
            }
            for name in names {
                let url = dir.url.appending(path: name, directoryHint: .notDirectory)
                let path = base.isEmpty ? name : base + "/" + name
                let entry: ScanEntry
                switch ScanEntry.read(url) {
                case let .success(value): entry = value
                case .failure(.vanished): return .failed(.modified)
                case .failure(.denied): return .failed(.permissionDenied)
                case .failure(.failed): return .failed(.readFailed)
                }
                fingerprint.add(entry, path: path)
                guard entry.device == top.device, !entry.isSymbolicLink else { continue }
                if rules.isExcluded(url) { return .failed(.containsProtectedContent) }
                if entry.isDirectory {
                    switch rules.directory(url, hasSibling: { _ in false }) {
                    case .protect, .unsupported: return .failed(.containsProtectedContent)
                    case .descend, .skip, .candidate: stack.append((entry, path))
                    }
                } else if entry.links < 2 || links.insert(entry.id).inserted {
                    logical += entry.logicalSize
                }
            }
        }

        return .measured(Content(logical: logical, fingerprint: fingerprint.finish()))
    }

    private static func reason(for error: Error) -> CleanupSkipReason {
        let error = error as NSError
        var code: Int32 = 0
        if error.domain == NSPOSIXErrorDomain { code = Int32(error.code) }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            code = Int32(underlying.code)
        }
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { code = EACCES }
        if error.domain == NSCocoaErrorDomain,
           error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError { code = ENOENT }
        switch code {
        case EACCES, EPERM: return .permissionDenied
        case ENOENT, ENOTDIR: return .modified
        default: return .readFailed
        }
    }

    // MARK: Permissions

    /// Whether moving the item to the Trash would be allowed by the file system.
    private func permissionProblem(_ entry: ScanEntry) -> CleanupSkipReason? {
        let lockFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)
        if entry.flags & lockFlags != 0 { return .locked }
        let parentURL = entry.url.deletingLastPathComponent()
        guard case let .success(parent) = ScanEntry.read(parentURL) else { return .readFailed }
        if parent.flags & lockFlags != 0 { return .locked }
        guard Self.isWritable(parentURL) else { return .permissionDenied }
        // Moving a folder to another parent rewrites its own ".." entry.
        if entry.isDirectory, !Self.isWritable(entry.url) { return .permissionDenied }
        // In a sticky folder only the item's owner or the folder's owner may move it.
        let me = getuid()
        if parent.mode & mode_t(S_ISVTX) != 0, entry.owner != me, parent.owner != me { return .permissionDenied }
        return nil
    }

    private static func isWritable(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { access($0, W_OK) == 0 } ?? false
        }
    }
}
