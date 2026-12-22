import Foundation

// Data contract between the disk usage analysis and the SwiftUI layer.
// Read-only and in memory only: names and locations are never written to disk.
// Not related to `ScanCategory`: nothing here is a cleanup suggestion.

enum DiskCategory: String, CaseIterable, Hashable, Sendable {
    case applications, documents, developer, other
}

struct DiskSize: Hashable, Sendable {
    /// Size of the contents.
    var logical: Int64 = 0
    /// Space taken up on disk. The map and all sorting use this value.
    var allocated: Int64 = 0

    static let zero = DiskSize()

    static func + (a: DiskSize, b: DiskSize) -> DiskSize {
        DiskSize(logical: a.logical + b.logical, allocated: a.allocated + b.allocated)
    }
    static func += (a: inout DiskSize, b: DiskSize) { a = a + b }
}

struct DiskMapRequest: Hashable, Sendable {
    /// Folders the user picked. `/Applications` and `/Library` are always added.
    var folders: [URL] = []
    var projects: [URL] = []
    /// The user's protection list: measured, but not opened.
    var excluded: [URL] = []
}

/// What the system reports about the volume, before anything is scanned.
struct DiskVolume: Hashable, Sendable {
    var volumeID: String?
    var name: String
    var capacity: Int64
    /// Free right now, without purgeable data. Same value as on the home screen.
    var available: Int64
    var purgeable: Int64 = 0
    /// Used by the macOS volumes next to the data volume.
    var system: Int64
}

/// Fills the capacity completely:
/// `capacity = available + system + categories + unmeasured - sharedExcess`.
struct DiskSummary: Hashable, Sendable {
    let volumeID: String?
    let volumeName: String
    let capacity: Int64
    let available: Int64
    /// For information. Not part of `available`.
    let purgeable: Int64
    let system: Int64
    /// Every category is present, with zero when nothing was found.
    let categories: [DiskCategory: DiskSize]
    /// Used space that was not measured, for whatever reason. Never negative.
    let unmeasured: Int64
    /// How far the measured sizes exceed the used space. Files that share space
    /// (APFS clones) are the likely cause, but not a certain one: say "may".
    let sharedExcess: Int64

    var used: Int64 { capacity - available }

    init(volume: DiskVolume, categories: [DiskCategory: DiskSize]) {
        volumeID = volume.volumeID
        volumeName = volume.name
        capacity = max(0, volume.capacity)
        available = min(max(0, volume.available), capacity)
        purgeable = max(0, volume.purgeable)
        system = min(max(0, volume.system), capacity - available)
        self.categories = Dictionary(uniqueKeysWithValues: DiskCategory.allCases.map { ($0, categories[$0] ?? .zero) })
        let rest = capacity - available - system - categories.values.reduce(0) { $0 + $1.allocated }
        unmeasured = max(0, rest)
        sharedExcess = max(0, -rest)
    }
}

struct DiskNode: Identifiable, Hashable, Sendable {
    /// Valid only inside the map it came from. Use `location` to find the same
    /// folder again after a new analysis.
    struct ID: Hashable, Sendable { let rawValue: Int }

    enum Kind: Hashable, Sendable {
        case folder
        /// Shown as one item, such as an application.
        case package
        case file
        /// Files of the parent folder that are too small for a row of their own.
        case smallFiles
    }

    enum Access: Hashable, Sendable {
        case complete
        /// Something inside was not measured: the size is a minimum.
        case partial
        /// Could not be listed: the size is unknown, not zero.
        case denied
    }

    let id: ID
    let parentID: ID?
    let name: String
    /// Nil for `smallFiles`.
    let location: URL?
    let kind: Kind
    let category: DiskCategory
    /// Everything inside included, whatever its category.
    let size: DiskSize
    /// Files and folders inside, without the node itself; 1 for a file.
    let itemCount: Int
    let childCount: Int
    let access: Access
    /// On the protection list or covered by a built-in protection. Its size is
    /// measured, but its contents are never part of the map.
    let isProtected: Bool
    /// The contents are in iCloud only.
    let cloudOnly: Bool
    /// A hard link whose space is counted at another place.
    let linkedElsewhere: Bool
}

/// One of the topmost folders of a category.
struct DiskCategoryEntry: Identifiable, Hashable, Sendable {
    /// `node.size` is the folder's total.
    let node: DiskNode
    /// The part that belongs to the category. Over all entries of a category this
    /// adds up to `DiskSummary.categories`.
    let categorySize: DiskSize
    var id: DiskNode.ID { node.id }
}

/// The immutable result of a finished or cancelled analysis.
struct DiskMap: Sendable {
    enum Completion: String, Hashable, Sendable {
        case completed
        /// Stopped by the user. Shown as incomplete; the rest is in `unmeasured`.
        case cancelled
        case failed
    }

    let id = UUID()
    let takenAt: Date
    let summary: DiskSummary
    let completion: Completion
    /// Places that could not be read. For anything inside a protected folder the
    /// location is that of the protected folder.
    let issues: [ScanIssue]
    /// Largest first.
    let roots: [DiskNode]

    /// A node's ID is its index. Parents come before their children.
    private let nodes: [DiskNode]
    /// Children of node `n`: `childIDs[childStart[n]..<childStart[n + 1]]`.
    private let childStart: [Int]
    private let childIDs: [Int]
    private let entries: [DiskCategory: [(id: Int, size: DiskSize)]]

    fileprivate init(takenAt: Date, summary: DiskSummary, completion: Completion, issues: [ScanIssue],
                     nodes: [DiskNode], entries: [DiskCategory: [(id: Int, size: DiskSize)]]) {
        self.takenAt = takenAt
        self.summary = summary
        self.completion = completion
        self.issues = issues
        self.nodes = nodes
        self.entries = entries.mapValues { list in
            list.sorted { ($1.size.allocated, nodes[$0.id].name) < ($0.size.allocated, nodes[$1.id].name) }
        }
        roots = nodes.filter { $0.parentID == nil }.sorted(by: Self.largerFirst)

        var start = [0]
        start.reserveCapacity(nodes.count + 1)
        for node in nodes { start.append(start[start.count - 1] + node.childCount) }
        var next = start
        var ids = [Int](repeating: 0, count: start[nodes.count])
        for node in nodes {
            guard let parent = node.parentID?.rawValue else { continue }
            ids[next[parent]] = node.id.rawValue
            next[parent] += 1
        }
        childStart = start
        childIDs = ids
    }

    func node(_ id: DiskNode.ID) -> DiskNode? {
        nodes.indices.contains(id.rawValue) ? nodes[id.rawValue] : nil
    }

    /// From the root to the node itself, for a breadcrumb bar.
    func path(to id: DiskNode.ID) -> [DiskNode] {
        var path: [DiskNode] = []
        var current = node(id)
        while let step = current {
            path.append(step)
            current = step.parentID.flatMap(node)
        }
        return path.reversed()
    }

    /// Largest first. Empty for files, packages without details and protected folders.
    func children(of id: DiskNode.ID, limit: Int = .max) -> [DiskNode] {
        guard nodes.indices.contains(id.rawValue) else { return [] }
        let range = childStart[id.rawValue]..<childStart[id.rawValue + 1]
        return Array(childIDs[range].map { nodes[$0] }.sorted(by: Self.largerFirst).prefix(max(0, limit)))
    }

    /// The topmost folders of a category, by their share of it, largest first.
    func top(in category: DiskCategory, limit: Int = .max) -> [DiskCategoryEntry] {
        (entries[category] ?? []).prefix(max(0, limit)).map {
            DiskCategoryEntry(node: nodes[$0.id], categorySize: $0.size)
        }
    }

    private static func largerFirst(_ a: DiskNode, _ b: DiskNode) -> Bool {
        (b.size.allocated, a.name) < (a.size.allocated, b.name)
    }
}

/// Collects measured items and does all the adding up, so every engine follows
/// the same accounting rules. Add a parent before its children.
struct DiskMapBuilder {
    private struct Draft {
        let name: String
        let location: URL?
        let parent: Int?
        let kind: DiskNode.Kind
        let category: DiskCategory
        var size: DiskSize
        var itemCount: Int
        var childCount = 0
        var access: DiskNode.Access
        let isProtected: Bool
        let cloudOnly: Bool
        let linkedElsewhere: Bool
    }

    let volume: DiskVolume
    private var drafts: [Draft] = []
    private var categories: [DiskCategory: DiskSize] = [:]
    private var issues: [ScanIssue] = []
    private(set) var processedItems = 0

    init(volume: DiskVolume) { self.volume = volume }

    /// What was measured so far.
    var summary: DiskSummary { DiskSummary(volume: volume, categories: categories) }

    /// - Parameters:
    ///   - size: The item's own size, without anything that is added below it.
    ///   - items: How many files `size` stands for.
    ///   - category: Nil takes the parent's category.
    /// - Returns: The new node. Inside a protected folder nothing new is made: the
    ///   size goes to that folder, and its ID is returned.
    @discardableResult
    mutating func add(_ name: String, at location: URL?, in parent: DiskNode.ID? = nil, kind: DiskNode.Kind = .folder,
                      category: DiskCategory? = nil, size: DiskSize = .zero, items: Int = 1,
                      access: DiskNode.Access = .complete, isProtected: Bool = false,
                      cloudOnly: Bool = false, linkedElsewhere: Bool = false) -> DiskNode.ID {
        processedItems += items
        if access == .denied, let location { report(.init(kind: .permissionDenied, location: location), in: parent) }
        if let parent, drafts[parent.rawValue].isProtected {
            drafts[parent.rawValue].size += size
            drafts[parent.rawValue].itemCount += items
            categories[drafts[parent.rawValue].category, default: .zero] += size
            if access != .complete { markPartial(parent) }
            return parent
        }
        let category = category ?? parent.map { drafts[$0.rawValue].category } ?? .other
        categories[category, default: .zero] += size
        if let parent { drafts[parent.rawValue].childCount += 1 }
        // A folder counts what is inside; the folder itself is added by its parent.
        let own = kind == .folder || kind == .package ? items - 1 : items
        drafts.append(Draft(name: name, location: location, parent: parent?.rawValue, kind: kind, category: category,
                            size: size, itemCount: own, access: access, isProtected: isProtected,
                            cloudOnly: cloudOnly, linkedElsewhere: linkedElsewhere))
        return DiskNode.ID(rawValue: drafts.count - 1)
    }

    /// Records a place that could not be read, and marks the folder it is in as partial.
    mutating func report(_ issue: ScanIssue, in parent: DiskNode.ID? = nil) {
        guard let parent else { return issues.append(issue) }
        markPartial(parent)
        guard drafts[parent.rawValue].isProtected else { return issues.append(issue) }
        // Never reveal what is inside a protected folder. Use its own location, or that
        // of the nearest folder above it; without any, the folder is only marked partial.
        var outer: Int? = parent.rawValue
        while let index = outer, drafts[index].location == nil { outer = drafts[index].parent }
        guard let location = outer.flatMap({ drafts[$0].location }) else { return }
        let hidden = ScanIssue(kind: issue.kind, location: location)
        if !issues.contains(hidden) { issues.append(hidden) }
    }

    /// For a folder that was not finished. Folders above it become partial, too.
    mutating func markPartial(_ id: DiskNode.ID) {
        if drafts[id.rawValue].access == .complete { drafts[id.rawValue].access = .partial }
    }

    /// - Parameter volume: A fresh reading, since free space changes during the analysis.
    func finish(_ completion: DiskMap.Completion, volume: DiskVolume? = nil, at date: Date = Date()) -> DiskMap {
        var drafts = drafts
        // Share of each node's own category, and what is left to hand to the parent.
        var share = drafts.map(\.size)
        var entries: [DiskCategory: [(id: Int, size: DiskSize)]] = [:]
        // Children always have a higher index than their parent.
        for index in drafts.indices.reversed() {
            let draft = drafts[index]
            guard let parent = draft.parent else {
                entries[draft.category, default: []].append((index, share[index]))
                continue
            }
            drafts[parent].size += draft.size
            let isContainer = draft.kind == .folder || draft.kind == .package
            drafts[parent].itemCount += draft.itemCount + (isContainer ? 1 : 0)
            if draft.access != .complete, drafts[parent].access == .complete { drafts[parent].access = .partial }
            if drafts[parent].category == draft.category {
                share[parent] += share[index]
            } else {
                entries[draft.category, default: []].append((index, share[index]))
            }
        }
        let nodes = drafts.enumerated().map { index, draft in
            DiskNode(id: .init(rawValue: index), parentID: draft.parent.map(DiskNode.ID.init(rawValue:)),
                     name: draft.name, location: draft.location, kind: draft.kind, category: draft.category,
                     size: draft.size, itemCount: draft.itemCount, childCount: draft.childCount,
                     access: draft.access, isProtected: draft.isProtected, cloudOnly: draft.cloudOnly,
                     linkedElsewhere: draft.linkedElsewhere)
        }
        return DiskMap(takenAt: date, summary: DiskSummary(volume: volume ?? self.volume, categories: categories),
                       completion: completion, issues: issues, nodes: nodes, entries: entries)
    }
}
