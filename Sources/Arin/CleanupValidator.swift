import Foundation

/// Checks a scanned item against the disk and the current rules, right before it
/// is planned or acted on. Reads metadata only and changes nothing.
///
/// Order: identity, then rules, then content, then permissions. The first
/// failing check gives the reason.
struct CleanupValidator: Sendable {
    let rules: ScanRules
    private let roots: [String]

    /// - Parameter request: The scan's request with the user's *current* protection
    ///   list, so locations protected after the scan are honoured.
    init(request: ScanRequest) {
        rules = ScanRules(request: request)
        roots = (request.roots + request.projects).map(ScanRules.path)
    }

    /// Nil when the item may be cleaned, otherwise why not.
    func validate(_ item: ScanItem) -> CleanupSkipReason? {
        let url = item.location.standardizedFileURL

        // Identity: the same file, at the same path, still there.
        let entry: ScanEntry
        switch ScanEntry.read(url) {
        case let .success(value): entry = value
        case .failure(.vanished): return .missing
        case .failure(.denied): return .permissionDenied
        case .failure(.failed): return .readFailed
        }
        if entry.isSymbolicLink { return .typeChanged }
        // Volume and file number: a moved-in replacement has a different one.
        guard entry.id == item.id else { return .identityChanged }
        guard entry.isDirectory || entry.isRegularFile else { return .typeChanged }

        // Rules, with the current settings. Protection comes first.
        if rules.isExcluded(url) { return .nowExcluded }
        switch rules.ancestorRule(of: url) {
        case .protect?: return .nowProtected
        case .unsupported?, .skip?: return .unsupportedLocation
        case .descend?, .candidate?, nil: break
        }
        if entry.isDirectory {
            switch rules.directory(url, hasSibling: ScanRules.siblingExists(of: url)) {
            case .protect: return .nowProtected
            case .unsupported, .skip: return .unsupportedLocation
            case .descend: return .noLongerCandidate
            case let .candidate(category, _, reason):
                guard category == item.category, reason == item.reason else { return .noLongerCandidate }
            }
        } else {
            guard let match = rules.file(url, size: entry.logicalSize, atTopLevel: isTopLevel(url)),
                  match.category == item.category else { return .noLongerCandidate }
        }

        // Content: unchanged since the scan. Protected content inside a folder is
        // reported first, as it is the more useful reason.
        if entry.isDirectory {
            guard let content = measure(entry) else { return .cancelled }
            if content.withheld { return .containsProtectedContent }
            guard content.logical == item.logicalSize else { return .modified }
        } else {
            guard entry.logicalSize == item.logicalSize else { return .modified }
        }
        guard let modified = item.modified, entry.modified == modified else { return .modified }

        return permissionProblem(entry)
    }

    private func isTopLevel(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent()
        return parent.lastPathComponent == "Downloads" || roots.contains(ScanRules.path(parent))
    }

    /// Adds up a folder the way the scanner does: no links followed, same volume,
    /// hard links once. Returns nil when the task is cancelled.
    private func measure(_ top: ScanEntry) -> (logical: Int64, withheld: Bool)? {
        var logical: Int64 = 0
        var withheld = false
        var stack = [top]
        var visited = Set<ScanItem.ID>()
        var links = Set<ScanItem.ID>()
        while let dir = stack.popLast() {
            if Task.isCancelled { return nil }
            guard visited.insert(dir.id).inserted,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: dir.url.path(percentEncoded: false))
            else { continue }
            for name in names {
                let url = dir.url.appending(path: name, directoryHint: .notDirectory)
                guard case let .success(entry) = ScanEntry.read(url),
                      entry.device == top.device, !entry.isSymbolicLink else { continue }
                if rules.isExcluded(url) {
                    withheld = true
                    continue
                }
                if entry.isDirectory {
                    switch rules.directory(url, hasSibling: { _ in false }) {
                    case .protect, .unsupported:
                        withheld = true
                        continue
                    case .descend, .skip, .candidate:
                        stack.append(entry)
                    }
                } else if entry.links < 2 || links.insert(entry.id).inserted {
                    logical += entry.logicalSize
                }
            }
        }
        return (logical, withheld)
    }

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
