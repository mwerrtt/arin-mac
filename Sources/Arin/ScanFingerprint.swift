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
        records.append("\(path)\t\(entry.mode)\t\(entry.id)\t\(entry.logicalSize)\t\(entry.modifiedStamp)\t\(entry.changedStamp)")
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
