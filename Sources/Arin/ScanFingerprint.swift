import CryptoKit
import Foundation

/// Metadata digest of an item: the relative path, type, file number, size,
/// modification time and status-change time (ctime) of the item and everything
/// inside it. ctime moves on every write or metadata change and cannot be set
/// back, so a same-size rewrite, a rename inside a folder or a restored
/// modification date all change the digest. No file content is read.
struct ItemFingerprint: Hashable, Sendable {
    let digest: String
}

/// Kept for code written against v0.2.0's first cleanup PR.
typealias CleanupFingerprint = ItemFingerprint

/// Collects records in any order; the digest does not depend on traversal order.
/// The scanner and `CleanupValidator` must add the same entries for the same tree:
/// the item itself at path "" and every listed child, links and other volumes included.
struct FingerprintBuilder {
    private var records: [String] = []

    mutating func add(_ entry: ScanEntry, path: String) {
        add(entry, path: path, file: entry.id.rawValue)
    }

    fileprivate mutating func add(_ entry: ScanEntry, path: String, file: String) {
        records.append("\(path)\t\(entry.mode)\t\(file)\t\(entry.logicalSize)\t\(entry.modifiedStamp)\t\(entry.changedStamp)")
    }

    func finish() -> ItemFingerprint {
        let digest = SHA256.hash(data: Data(records.sorted().joined(separator: "\n").utf8))
        return ItemFingerprint(digest: digest.map { String(format: "%02x", $0) }.joined())
    }

    static func single(_ entry: ScanEntry) -> ItemFingerprint {
        var builder = FingerprintBuilder()
        builder.add(entry, path: "")
        return builder.finish()
    }
}

extension ItemFingerprint {
    /// Digest of an item in the Trash, taken after the move and compared before a restore.
    /// The one from before the move cannot be compared: moving changes the item's ctime.
    ///
    /// Contains no device number, unlike a scan's digest: the same disk gets another one
    /// when it is connected again. Which disk it is must be checked by its UUID. No cleanup
    /// rules apply, and links and other disks inside a folder are recorded but not entered.
    static func ofTrashed(_ url: URL) -> Result<ItemFingerprint, ScanEntry.Failure> {
        let top: ScanEntry
        switch ScanEntry.read(url) {
        case let .success(entry): top = entry
        case let .failure(failure): return .failure(failure)
        }
        func file(_ entry: ScanEntry) -> String {
            entry.device == top.device ? "\(entry.inode)" : "other disk"
        }
        var builder = FingerprintBuilder()
        builder.add(top, path: "", file: file(top))
        var stack = top.isDirectory ? [(url: url, path: "")] : []
        var visited: Set = [top.inode]
        while let folder = stack.popLast() {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))
            } catch {
                switch CleanupFailure(error) {
                case .permissionDenied: return .failure(.denied)
                case .notFound: return .failure(.vanished)
                case .trashUnavailable, .other: return .failure(.failed)
                }
            }
            for name in names {
                let child = folder.url.appending(path: name, directoryHint: .notDirectory)
                let path = folder.path.isEmpty ? name : folder.path + "/" + name
                switch ScanEntry.read(child) {
                case let .success(entry):
                    builder.add(entry, path: path, file: file(entry))
                    if entry.isDirectory, entry.device == top.device, visited.insert(entry.inode).inserted {
                        stack.append((child, path))
                    }
                case let .failure(failure): return .failure(failure)
                }
            }
        }
        return .success(builder.finish())
    }
}
