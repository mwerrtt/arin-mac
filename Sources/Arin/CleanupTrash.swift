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
/// conflict that the user resolves with "keep both" or "skip".
struct TrashRestorer: Sendable {
    /// - Parameter decide: Asked once per conflict, unless an earlier answer had
    ///   `applyToAll`. Called off the main thread; hop to the main actor for UI.
    ///   The "apply to all" answer lasts for this call only.
    func restore(_ records: [TrashRecord],
                 decide: @escaping @Sendable (RestoreConflict) async -> RestoreDecision) async -> RestoreResult {
        var remembered: RestoreDecision.Choice?
        var outcomes: [RestoreOutcome] = []
        for record in records {
            outcomes.append(RestoreOutcome(record: record,
                                           status: await restore(record, remembered: &remembered, decide: decide)))
        }
        return RestoreResult(outcomes: outcomes)
    }

    private func restore(_ record: TrashRecord, remembered: inout RestoreDecision.Choice?,
                         decide: @Sendable (RestoreConflict) async -> RestoreDecision) async -> RestoreOutcome.Status {
        // Still the same item in the Trash?
        let trashed: ScanEntry
        switch ScanEntry.read(record.trashed) {
        case let .success(entry): trashed = entry
        case .failure(.vanished): return .skipped(.notInTrash)
        case .failure(.denied): return .skipped(.permissionDenied)
        case .failure(.failed): return .failed(.other)
        }
        guard trashed.id == record.item.id else { return .skipped(.identityChanged) }

        // The folder it came from must still be there; it is never recreated.
        guard case let .success(parent) = ScanEntry.read(record.original.deletingLastPathComponent()),
              parent.isDirectory else { return .skipped(.originalFolderMissing) }

        switch ExclusiveMove.move(record.trashed, to: record.original) {
        case 0: return .restored(record.original)
        case EEXIST, ENOTEMPTY: break
        case let code: return Self.status(for: code)
        }

        // The original location is taken.
        let choice: RestoreDecision.Choice
        if let remembered {
            choice = remembered
        } else {
            let decision = await decide(RestoreConflict(record: record, existing: record.original))
            if decision.applyToAll { remembered = decision.choice }
            choice = decision.choice
        }
        guard choice == .keepBoth else { return .skipped(.conflictSkipped) }
        for number in 2...999 {
            let candidate = ExclusiveMove.numbered(record.original, number, isDirectory: trashed.isDirectory)
            switch ExclusiveMove.move(record.trashed, to: candidate) {
            case 0: return .restoredAsCopy(candidate)
            case EEXIST, ENOTEMPTY: continue
            case let code: return Self.status(for: code)
            }
        }
        return .failed(.other)
    }

    private static func status(for code: Int32) -> RestoreOutcome.Status {
        switch code {
        case EACCES, EPERM, EROFS: .skipped(.permissionDenied)
        case ENOENT: .skipped(.notInTrash)
        default: .failed(.other)
        }
    }
}
