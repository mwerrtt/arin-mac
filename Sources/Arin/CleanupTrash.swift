import AppKit
import Foundation

// MARK: Trash

/// Moves one item to the Trash and returns where it ended up. There is no delete
/// fallback anywhere: a failed move leaves the item in place.
protocol TrashService: Sendable {
    func moveToTrash(_ url: URL) throws -> URL
}

/// The system Trash. macOS picks a free name inside the Trash when needed.
struct SystemTrash: TrashService {
    func moveToTrash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        guard let resulting = resulting as URL? else { throw CocoaError(.fileWriteUnknown) }
        return resulting
    }
}

extension CleanupFailure {
    init(_ error: Error) {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain {
            switch error.code {
            case NSFileWriteNoPermissionError, NSFileReadNoPermissionError, NSFileWriteVolumeReadOnlyError:
                self = .permissionDenied
                return
            case NSFileNoSuchFileError, NSFileReadNoSuchFileError:
                self = .notFound
                return
            case NSFeatureUnsupportedError:
                self = .trashUnavailable
                return
            default: break
            }
        }
        let posix = error.domain == NSPOSIXErrorDomain ? Int32(error.code)
            : (error.userInfo[NSUnderlyingErrorKey] as? NSError).flatMap {
                $0.domain == NSPOSIXErrorDomain ? Int32($0.code) : nil
            } ?? 0
        switch posix {
        case EACCES, EPERM, EROFS: self = .permissionDenied
        case ENOENT: self = .notFound
        case ENOTSUP, EXDEV: self = .trashUnavailable
        default: self = .other
        }
    }
}

/// Renames without ever replacing what is at the destination (`RENAME_EXCL`).
/// Returns 0 or an errno value; EEXIST means the destination is taken.
enum ExclusiveMove {
    static func move(_ source: URL, to destination: URL) -> Int32 {
        source.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return EINVAL }
                return renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
    }

    /// Renames into exactly this folder, whatever its path leads to by now: the folder is
    /// opened, compared and used without going through its path again.
    /// - Returns: `ESTALE` when another folder is there; nothing was moved.
    static func move(_ source: URL, into folder: FolderPlace, as name: String) -> Int32 {
        let handle = Darwin.open(folder.location.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard handle >= 0 else { return errno }
        defer { close(handle) }
        var opened = stat()
        guard fstat(handle, &opened) == 0 else { return errno }
        guard UInt64(opened.st_ino) == folder.identity.inode else { return ESTALE }
        return source.withUnsafeFileSystemRepresentation { from in
            guard let from else { return EINVAL }
            return renameatx_np(AT_FDCWD, from, handle, name, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
        }
    }

    /// "Tool.dmg" → "Tool 2.dmg", "Tool 3.dmg"…; folders keep their whole name: "Build 2".
    static func numbered(_ url: URL, _ number: Int, isDirectory: Bool) -> URL {
        let folder = url.deletingLastPathComponent()
        let ext = isDirectory ? "" : url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        let name = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
        return folder.appending(path: name, directoryHint: isDirectory ? .isDirectory : .notDirectory)
    }
}

// MARK: Owner apps

/// Which apps are running, so items of an open app are left alone.
protocol RunningApplications: Sendable {
    func isRunning(_ bundleIdentifier: String) -> Bool
}

struct WorkspaceApplications: RunningApplications {
    func isRunning(_ bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleIdentifier }
    }
}

enum CleanupOwners {
    static let xcode = "com.apple.dt.Xcode"
    /// Caches of command-line tools, which have no app to check.
    static let toolCaches: Set<String> = ["Homebrew", "pip", "Yarn", "CocoaPods", "go-build"]

    /// Apps that must be closed before the item may be moved. Empty when no app
    /// owns it or the owner cannot be told.
    static func bundleIdentifiers(for item: ScanItem) -> [String] {
        let name = item.location.lastPathComponent
        switch (item.category, item.reason) {
        case (.cache, _):
            if name == "org.swift.swiftpm" { return [xcode] }
            if toolCaches.contains(name) { return [] }
            // ~/Library/Caches/<bundle identifier>
            let looksLikeBundleID = name.contains(".") && !name.contains(" ") && name.first?.isLetter == true
            return looksLikeBundleID ? [name] : []
        case (.developer, .buildOutput):
            return [xcode]
        default:
            return []
        }
    }
}

// MARK: Free space

enum FreeSpace {
    /// Available bytes (without purgeable space) per volume of the given items.
    /// Nil when any volume cannot be measured.
    static func measure(_ items: [ScanItem]) -> [String: Int64]? {
        var byVolume: [String: URL] = [:]
        for item in items {
            let volume = String(item.id.rawValue.prefix { $0 != ":" })
            byVolume[volume] = byVolume[volume] ?? item.location.deletingLastPathComponent()
        }
        var result: [String: Int64] = [:]
        for (volume, folder) in byVolume {
            var url = URL(fileURLWithPath: folder.path(percentEncoded: false), isDirectory: true)
            url.removeAllCachedResourceValues()
            guard let available = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            else { return nil }
            result[volume] = Int64(available)
        }
        return result
    }

    static func change(from before: [String: Int64]?, to after: [String: Int64]?) -> Int64? {
        guard let before, let after, Set(before.keys) == Set(after.keys) else { return nil }
        return before.keys.reduce(0) { $0 + after[$1]! - before[$1]! }
    }
}

// MARK: Restore

/// Puts items back from the Trash. Never overwrites: a taken location is a
/// conflict that the user resolves with "keep both", a new name or "skip".
///
/// Every attempt starts with the complete check, also the first one and every one after a
/// question: the item and its state in the Trash, its disk, and the folder it came from.
struct TrashRestorer: Sendable {
    var volumes: any VolumeIdentifying = SystemVolumeIdentity()
    var connected: @Sendable () -> [MountedVolume] = { MountedVolume.connected() }
    /// Called before every attempt; false refuses it. An item with a saved record needs a
    /// `RestoreSession`, which updates that record.
    var beforeMove: @Sendable (TrashRecord) async -> Bool = { $0.ticket == nil }

    /// - Parameters:
    ///   - confirmFolder: Asked when the original folder was recreated, once per item, also
    ///     with `applyToAll`. Without it such an item stays in the Trash.
    ///   - decide: Asked once per conflict, and again when the chosen name cannot be used.
    ///     Not asked when an earlier answer had `applyToAll`, which lasts for this call only.
    ///
    ///   Both are called off the main thread; hop to the main actor for UI.
    func restore(_ records: [TrashRecord],
                 confirmFolder: @escaping @Sendable (RestoreFolderQuestion) async -> Bool = { _ in false },
                 decide: @escaping @Sendable (RestoreConflict) async -> RestoreDecision) async -> RestoreResult {
        let folders = FolderAuthorizer(volumes: volumes, connected: connected)
        var remembered: RestoreDecision.Choice?
        var outcomes: [RestoreOutcome] = []
        for record in records {
            // A cancelled task finishes the item it is at and leaves the rest in the Trash.
            let status = Task.isCancelled ? .skipped(.cancelled)
                : await restore(record, folders: folders, remembered: &remembered,
                                confirmFolder: confirmFolder, decide: decide)
            outcomes.append(RestoreOutcome(record: record, status: status))
        }
        let isStopped = outcomes.contains { $0.status == .skipped(.cancelled) }
        return RestoreResult(outcomes: outcomes, completion: isStopped ? .stopped : .completed)
    }

    /// One item. Shared by `restore(_:confirmFolder:decide:)` and `RestoreSession`.
    /// - Parameters: The questions answer nil when the restore was stopped meanwhile. The
    ///   item then stays in the Trash as `cancelled`.
    func restore(_ record: TrashRecord, folders: FolderAuthorizer, remembered: inout RestoreDecision.Choice?,
                 confirmFolder: @Sendable (RestoreFolderQuestion) async -> Bool?,
                 decide: @Sendable (RestoreConflict) async -> RestoreDecision?) async -> RestoreOutcome.Status {
        // Nothing is asked about an item that cannot be restored anyway.
        if let problem = itemProblem(record) { return problem }
        let shown = await folders.compare(record.folder.location, with: record.folder)
        guard shown.canBeAccepted, let folder = shown.selected else { return Self.status(for: shown) }
        if shown.needsConsent {
            switch await confirmFolder(RestoreFolderQuestion(record: record, comparison: shown)) {
            case true?: break
            case false?: return .skipped(.originalFolderChanged)
            case nil: return .skipped(.cancelled)
            }
        }
        let target = Target(folder: folder, consent: shown.needsConsent)
        let original = record.original.lastPathComponent

        switch await move(record, to: target, as: [original], folders: folders) {
        case .moved: return .restored(target.url(original, for: record))
        case .taken: break
        case .badName: return .failed(.other)
        case let .refused(status): return status
        }

        // The original location is taken.
        let existing = target.url(original, for: record)
        var conflict = RestoreConflict(record: record, existing: existing)
        for _ in 0..<Self.maximumQuestions {
            let choice: RestoreDecision.Choice
            if let remembered {
                choice = remembered
            } else {
                guard let decision = await decide(conflict) else { return .skipped(.cancelled) }
                remembered = decision.remembered
                choice = decision.choice
            }
            switch choice {
            case .skip:
                return .skipped(.conflictSkipped)
            case .keepBoth:
                let isDirectory = (try? ScanEntry.read(record.trashed).get())?.isDirectory == true
                let free = (2...999).lazy.map {
                    ExclusiveMove.numbered(record.original, $0, isDirectory: isDirectory).lastPathComponent
                }
                switch await move(record, to: target, as: free, folders: folders) {
                case let .moved(name): return .restoredAsCopy(target.url(name, for: record))
                case .taken, .badName: return .failed(.other)
                case let .refused(status): return status
                }
            case let .rename(name):
                if let problem = RestoreName.problem(in: name) {
                    conflict = RestoreConflict(record: record, existing: existing, problem: .invalidName(problem))
                    continue
                }
                let place = target.url(name, for: record)
                switch await move(record, to: target, as: [name], folders: folders) {
                case .moved: return name == original ? .restored(place) : .restoredAsCopy(place)
                case .taken:
                    // Taken, perhaps only a moment ago: ask again instead of picking a name.
                    conflict = RestoreConflict(record: record, existing: place, problem: .nameTaken)
                case .badName:
                    conflict = RestoreConflict(record: record, existing: existing, problem: .invalidName(.notSupported))
                case let .refused(status): return status
                }
            }
        }
        return .skipped(.conflictSkipped)
    }

    /// Ends a restore whose `decide` keeps giving an unusable name without a user involved.
    static let maximumQuestions = 100

    // MARK: Moving

    /// The folder an item may go to, and whether the user had to agree to it.
    private struct Target {
        let folder: FolderPlace
        let consent: Bool

        /// As the user knows the place: the system reports `/var` as `/private/var`.
        func url(_ name: String, for record: TrashRecord) -> URL {
            let original = record.original.deletingLastPathComponent()
            let isSame = FolderAuthorizer.isSamePath(folder.location, original)
            if isSame, name == record.original.lastPathComponent { return record.original }
            return (isSame ? original : folder.location).appending(path: name, directoryHint: .notDirectory)
        }
    }

    private enum Attempt {
        case moved(String)
        /// Every name is taken.
        case taken
        case badName
        case refused(RestoreOutcome.Status)
    }

    /// Checks everything and moves right after it, under the first free name. A question
    /// may have taken minutes: what was true before it proves nothing now.
    private func move(_ record: TrashRecord, to target: Target, as names: some Sequence<String>,
                      folders: FolderAuthorizer) async -> Attempt {
        // Saving takes a moment, so it comes before the checks.
        guard await beforeMove(record) else { return .refused(.skipped(.recordUnavailable)) }
        if let problem = itemProblem(record) { return .refused(problem) }
        let now = await folders.compare(record.folder.location, with: record.folder)
        guard now.canBeAccepted else { return .refused(Self.status(for: now)) }
        // An agreement is about the folder that was shown, and about no other.
        guard now.selected == target.folder else { return .refused(.skipped(.originalFolderChanged)) }
        do {
            _ = try await folders.authorize(now, consent: target.consent)
        } catch FolderRefusal.notAccepted(let result) {
            return .refused(Self.status(for: FolderComparison(result: result, previous: now.previous, selected: now.selected)))
        } catch {
            return .refused(.skipped(.originalFolderChanged))
        }
        for name in names {
            switch ExclusiveMove.move(record.trashed, into: target.folder, as: name) {
            case 0: return .moved(name)
            case EEXIST, ENOTEMPTY: continue
            case ENAMETOOLONG, EILSEQ, EINVAL: return .badName
            case ESTALE: return .refused(.skipped(.originalFolderChanged))
            case EACCES, EPERM, EROFS: return .refused(.skipped(.permissionDenied))
            case ENOENT:
                // The item, the folder or the whole disk went away since the check: look which.
                if let problem = itemProblem(record) { return .refused(problem) }
                let gone = await folders.compare(record.folder.location, with: record.folder)
                return .refused(gone.canBeAccepted ? .failed(.other) : Self.status(for: gone))
            default: return .refused(.failed(.other))
            }
        }
        return .taken
    }

    // MARK: Checks

    /// Nil while the item is the one that was moved, unchanged and on the same disk.
    private func itemProblem(_ record: TrashRecord) -> RestoreOutcome.Status? {
        if let problem = identityProblem(record) { return problem }
        guard let expected = record.fingerprint else { return .skipped(.fingerprintUnavailable) }
        switch ItemFingerprint.ofTrashed(record.trashed) {
        case let .success(current): guard current == expected else { return .skipped(.modified) }
        case .failure(.vanished): return identityProblem(record) ?? .skipped(.modified)
        case .failure(.denied): return .skipped(.permissionDenied)
        case .failure(.failed): return .failed(.other)
        }
        // Looking through a large folder takes a while: the disk may have been swapped since.
        return identityProblem(record)
    }

    private func identityProblem(_ record: TrashRecord) -> RestoreOutcome.Status? {
        let trashed: ScanEntry
        switch ScanEntry.read(record.trashed) {
        case let .success(entry): trashed = entry
        case .failure(.vanished):
            // Only gone from the Trash if this still is the Trash of that disk.
            return .skipped(volumeProblem(record, at: record.trashed.deletingLastPathComponent()) ?? .notInTrash)
        case .failure(.denied): return .skipped(.permissionDenied)
        case .failure(.failed): return .failed(.other)
        }
        if let problem = volumeProblem(record, at: record.trashed) { return .skipped(problem) }
        // Not `trashed.id`: its device number changes when the same disk is connected again.
        return trashed.inode == record.item.fileNumber ? nil : .skipped(.identityChanged)
    }

    /// Asks the system every time, like the check before the move to the Trash.
    private func volumeProblem(_ record: TrashRecord, at url: URL) -> RestoreSkipReason? {
        guard case let .identified(expected) = record.item.volume, FileIdentity.isUsable(expected),
              case let .identified(current) = ScanVolume(volumes.volumeID(of: url)) else { return .volumeIdentityUnavailable }
        return FileIdentity.isSame(current, expected) ? nil : .volumeIdentityChanged
    }

    private static func status(for comparison: FolderComparison) -> RestoreOutcome.Status {
        switch comparison.result {
        case .same, .recreated: .skipped(.originalFolderChanged)
        // Not a folder at all, such as a file with its name.
        case .otherFolder: .skipped(comparison.selected == nil ? .originalFolderMissing : .originalFolderChanged)
        case .missing: .skipped(.originalFolderMissing)
        case .otherVolume: .skipped(.volumeIdentityChanged)
        case .volumeOffline, .volumeUnidentified: .skipped(.volumeIdentityUnavailable)
        case .accessDenied: .skipped(.permissionDenied)
        case .unreadable: .failed(.other)
        }
    }
}
