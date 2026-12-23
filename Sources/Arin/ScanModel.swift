import Foundation

// Data contract between the scan engine and the SwiftUI layer.
// Sizes are bytes as Int64. Categories, risks and reasons are language-independent
// codes: the interface turns them into Turkish, English or German text.

enum ScanCategory: String, CaseIterable, Hashable, Sendable {
    case cache, installer, developer, largeFile, other
}

enum ScanRisk: String, Hashable, Sendable {
    /// Verified, regenerable data. The interface may preselect it.
    case low
    /// Shown for the user's own judgement and never preselected.
    case review
    /// Never selectable and left out of every total.
    case protected
}

enum ScanReason: String, Hashable, Sendable {
    // Candidates
    case regenerableCache, installerImage, buildOutput, dependencyFolder, largeFile
    // Protected locations
    case sourceCode, versionControl, mailArchive, virtualMachine, containerData, userProtected
    /// Recognised by no rule. Never recommended automatically.
    case unknown
}

struct ScanRequest: Hashable, Sendable {
    /// Locations the user granted access to.
    var roots: [URL]
    /// Locations the user excluded. Always take precedence over `roots`.
    var excluded: [URL] = []
    /// Empty means every category.
    var categories: Set<ScanCategory> = []
    /// Files at least this large are reported as `largeFile` when no other rule matches.
    var largeFileThreshold: Int64 = 1_000_000_000
    /// Project folders the user added by hand. Scanned like roots; their build and
    /// dependency folders become review candidates.
    var projects: [URL] = []
    /// Also treat any folder with project markers inside `roots` as a project.
    var discoverProjects = false

    func includes(_ category: ScanCategory) -> Bool {
        categories.isEmpty || categories.contains(category)
    }
}

struct ScanProgress: Hashable, Sendable {
    var processedItems: Int
    var activeCategory: ScanCategory?
    /// Running time, without the time spent paused.
    var elapsed: Duration
    /// Nil while the total amount of work is unknown.
    var totalItems: Int?

    /// Nil when the total is unknown: the interface must not invent a percentage.
    var fractionCompleted: Double? {
        guard let totalItems, totalItems > 0 else { return nil }
        return min(1, Double(processedItems) / Double(totalItems))
    }
}

struct ScanItem: Identifiable, Hashable, Sendable {
    /// Stable identity. The real scanner derives it from the volume and the file
    /// identifier, so hard links and overlapping roots resolve to the same value.
    struct ID: Hashable, Sendable, CustomStringConvertible {
        let rawValue: String
        init(_ rawValue: String) { self.rawValue = rawValue }
        var description: String { rawValue }
    }

    let id: ID
    let location: URL
    /// The disk it was on during the scan. Cleanup checks it again.
    var volume: ScanVolume = .notRecorded
    /// The nearest enclosing item that is also listed in this report, if any.
    let parentID: ID?
    let category: ScanCategory
    let logicalSize: Int64
    let allocatedSize: Int64
    let modified: Date?
    let risk: ScanRisk
    let reason: ScanReason
    /// Taken during the scan. Cleanup compares it, so any change after the scan,
    /// even one that keeps the size and date, is caught. Nil for sample data and
    /// when part of the item could not be read.
    var fingerprint: ItemFingerprint? = nil

    /// False when its disk could not be identified. It is listed with its size, but it
    /// cannot be selected and is in no total, whatever its risk.
    var isCleanable: Bool { risk != .protected && volume != .unavailable }
    var isRecommended: Bool { risk == .low && isCleanable }
}

struct ScanIssue: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case permissionDenied, itemVanished, readFailed, unsupportedLocation, symbolicLinkSkipped
    }

    let kind: Kind
    let location: URL
}

struct ScanReport: Sendable {
    enum Completion: String, Hashable, Sendable {
        case completed
        /// Partial results. The interface must not offer actions on them.
        case cancelled
        case failed
    }

    struct Total: Hashable, Sendable {
        var count = 0
        var logicalSize: Int64 = 0
        var allocatedSize: Int64 = 0

        static let zero = Total()

        mutating func add(_ item: ScanItem) {
            count += 1
            logicalSize += item.logicalSize
            allocatedSize += item.allocatedSize
        }
    }

    let sessionID: UUID
    /// Every item once, in discovery order. Items that cannot be cleaned are included
    /// for display.
    let items: [ScanItem]
    /// Skipped or unreadable locations.
    let issues: [ScanIssue]
    let completion: Completion
    let elapsed: Duration
    /// Deduplicated totals per category. Items that cannot be cleaned and
    /// items already covered by a listed ancestor are not counted.
    let totals: [ScanCategory: Total]
    /// Deduplicated total of low-risk items, which the interface may preselect.
    let recommended: Total

    init(sessionID: UUID, items: [ScanItem], issues: [ScanIssue],
         completion: Completion, elapsed: Duration) {
        var seen = Set<ScanItem.ID>()
        let unique = items.filter { seen.insert($0.id).inserted }
        var totals: [ScanCategory: Total] = [:]
        var recommended = Total.zero
        for item in Self.countable(unique) {
            totals[item.category, default: .zero].add(item)
            if item.isRecommended { recommended.add(item) }
        }
        self.sessionID = sessionID
        self.items = unique
        self.issues = issues
        self.completion = completion
        self.elapsed = elapsed
        self.totals = totals
        self.recommended = recommended
    }

    var total: Total {
        totals.values.reduce(into: .zero) {
            $0.count += $1.count
            $0.logicalSize += $1.logicalSize
            $0.allocatedSize += $1.allocatedSize
        }
    }

    /// Items whose space is counted: cleanable, and not inside another listed
    /// item. An ancestor already includes the child's size, and a protected ancestor
    /// protects everything below it.
    static func countable(_ items: [ScanItem]) -> [ScanItem] {
        let listed = Set(items.map(\.id))
        return items.filter { item in
            guard item.isCleanable else { return false }
            if let parent = item.parentID, parent != item.id, listed.contains(parent) { return false }
            return true
        }
    }
}
