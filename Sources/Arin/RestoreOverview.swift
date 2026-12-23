import Foundation

// Which disks have restore tickets waiting, and in what state the store is. Holds counts
// only: no path, file name or ticket. A disk's name and UUID are for the screen and are
// left out when a value is printed. Restores nothing and never looks into a disk.

struct RestoreOverview: Hashable, Sendable {
    struct Disk: Identifiable, Hashable, Sendable {
        /// Raw values may be logged.
        enum Connection: String, Hashable, Sendable {
            case connected
            /// Has open tickets but is away. They wait for it, however long that takes.
            case disconnected
            /// It has no identity, or several connected disks have the same one. Nothing
            /// can be restored to it.
            case unidentified
        }

        let id: String
        /// Nil for a disk that is not connected: Arın does not keep names.
        let name: String?
        let connection: Connection
        /// Open tickets by state. `pending` ones are checked at the next launch.
        let open: [RestoreTicket.State: Int]
        /// Nil when it is not known for certain, which must not be shown as zero.
        let waiting: Int?
    }

    let store: HistoryStoreStatus
    /// The startup disk first, then the other connected ones, then those that are away.
    let disks: [Disk]
    /// Whether every ticket could be read. Otherwise the numbers are only what is known.
    let isComplete: Bool

    /// Open tickets of every disk, nil when not known for certain.
    var waiting: Int? { isComplete ? disks.reduce(0) { $0 + $1.open.values.reduce(0, +) } : nil }
}

/// Something that is different from the previous overview.
enum RestoreChange: Hashable, Sendable {
    case store(from: RestoreStoreState, to: RestoreStoreState)
    /// The disk is there and can be told apart. Nothing is restored because of it.
    case connected(RestoreOverview.Disk.ID)
    /// Gone, or no longer to be told apart from another one.
    case disconnected(RestoreOverview.Disk.ID)
    /// The numbers, or anything else in the overview.
    case content
}

struct RestoreUpdate: Hashable, Sendable {
    let overview: RestoreOverview
    /// Empty for the first one.
    let changes: Set<RestoreChange>
}

/// Reports the overview and every change to it while the app is open. Polls nothing.
struct RestoreMonitor: Sendable {
    private let store: HistoryStore
    private let connected: @Sendable () -> [MountedVolume]
    private let events: @Sendable () -> AsyncStream<Void>

    init(store: HistoryStore = .shared,
         connected: @escaping @Sendable () -> [MountedVolume] = { MountedVolume.connected() },
         events: @escaping @Sendable () -> AsyncStream<Void> = { VolumeEvents.changes() }) {
        self.store = store
        self.connected = connected
        self.events = events
    }

    func overview() async -> RestoreOverview {
        let known = await store.openTickets()
        return RestoreOverview(known.status, tickets: known.tickets, volumes: connected())
    }

    /// The current overview, then a new one whenever something in it is different. Ends
    /// with the listening task. Another Arın letting go of the store is not noticed: that
    /// takes `HistoryStore.retry()`.
    func updates() -> AsyncStream<RestoreUpdate> {
        // Before the first look, so that no change in between is missed.
        let volumes = events()
        return AsyncStream { continuation in
            let task = Task {
                let history = await store.changes()
                let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { for await _ in volumes { signal.yield() } }
                    group.addTask { for await _ in history { signal.yield() } }
                    var last = await overview()
                    continuation.yield(RestoreUpdate(overview: last, changes: []))
                    for await _ in signals {
                        let next = await overview()
                        guard next != last, !Task.isCancelled else { continue }
                        continuation.yield(RestoreUpdate(overview: next, changes: next.changes(since: last)))
                        last = next
                    }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension HistoryStore {
    /// Status and open tickets of the same moment, by volume UUID. No ticket leaves the store.
    func openTickets() -> (status: HistoryStoreStatus, tickets: [String: [RestoreTicket.State: Int]]) {
        let tickets = restoreTickets().filter { !$0.state.isClosed }
        let counts = Dictionary(grouping: tickets, by: \.identity.volumeID).mapValues { tickets in
            Dictionary(grouping: tickets, by: \.state).mapValues(\.count)
        }
        return (status(), counts)
    }
}

extension RestoreOverview {
    /// - Parameter tickets: Open tickets by volume UUID and state.
    init(_ store: HistoryStoreStatus, tickets: [String: [RestoreTicket.State: Int]], volumes: [MountedVolume]) {
        self.store = store
        let isComplete = switch store.state {
        // The tickets could not be listed.
        case .inUse, .deletionIncomplete, .storageFailed: false
        case .ready, .keyUnavailable, .keyMissing, .newerVersion, .writeUncertain:
            store.unopenedTickets == 0 && store.damagedTickets == 0
        }
        self.isComplete = isComplete

        func disk(_ id: String, _ name: String?, _ connection: Disk.Connection, _ open: [RestoreTicket.State: Int]) -> Disk {
            Disk(id: id, name: name, connection: connection, open: open, waiting: isComplete ? open.values.reduce(0, +) : nil)
        }
        var disks: [Disk] = [], listed: Set<String> = []
        // macOS also mounts volumes of its own that nobody can clean up.
        let visible = volumes.filter { $0.root == StartupVolume.systemRoot || $0.root.hasPrefix("/Volumes/") }
            .sorted { ($0.root != StartupVolume.systemRoot ? 1 : 0, $0.name, $0.root) < ($1.root != StartupVolume.systemRoot ? 1 : 0, $1.name, $1.root) }
        for volume in visible {
            guard let id = volume.id, FileIdentity.isUsable(id) else {
                // Its tickets, if any, cannot be assigned to it.
                disks.append(Disk(id: volume.root, name: volume.name, connection: .unidentified, open: [:], waiting: nil))
                continue
            }
            // Copies with the same UUID are one entry: their tickets belong to one of them.
            guard listed.insert(id).inserted else { continue }
            let isUnique = MountedVolume.only(id, in: volumes) != nil
            disks.append(disk(id, volume.name, isUnique ? .connected : .unidentified, tickets[id] ?? [:]))
        }
        for id in tickets.keys.sorted() where !listed.contains(id) {
            let volume = MountedVolume.only(id, in: volumes)
            let isAway = !volumes.contains { FileIdentity.isSame($0.id, id) }
            disks.append(disk(id, volume?.name, volume != nil ? .connected : isAway ? .disconnected : .unidentified,
                              tickets[id] ?? [:]))
        }
        self.disks = disks
    }

    func changes(since old: RestoreOverview) -> Set<RestoreChange> {
        guard self != old else { return [] }
        var changes: Set<RestoreChange> = []
        if store.state != old.store.state { changes.insert(.store(from: old.store.state, to: store.state)) }
        func connected(_ overview: RestoreOverview) -> Set<Disk.ID> {
            Set(overview.disks.filter { $0.connection == .connected }.map(\.id))
        }
        let before = connected(old), now = connected(self)
        changes.formUnion(now.subtracting(before).map { .connected($0) })
        changes.formUnion(before.subtracting(now).map { .disconnected($0) })
        return changes.isEmpty ? [.content] : changes
    }
}

// MARK: Printing

extension RestoreOverview.Disk: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String { "Disk(\(connection.rawValue), waiting: \(waiting.map(String.init) ?? "unknown"))" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["connection": connection, "waiting": waiting as Any]) }
}

extension RestoreChange: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        switch self {
        case let .store(old, new): "store(\(old.rawValue) → \(new.rawValue))"
        case .connected: "connected"
        case .disconnected: "disconnected"
        case .content: "content"
        }
    }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
