import XCTest
@testable import Arin

/// Made-up disks, a fake key and a temporary folder. No real disk is looked at.
final class RestoreOverviewTests: XCTestCase {
    /// Connects and disconnects made-up disks.
    private final class Disks: @unchecked Sendable {
        private let lock = NSLock()
        private var volumes: [MountedVolume] = []
        private var listeners: [AsyncStream<Void>.Continuation] = []
        private(set) var looks = 0
        private(set) var ended = 0

        var connected: [MountedVolume] { lock.withLock { looks += 1; return volumes } }

        func set(_ volumes: [MountedVolume]) {
            let listeners = lock.withLock { self.volumes = volumes; return self.listeners }
            listeners.forEach { $0.yield() }
        }

        func events() -> AsyncStream<Void> {
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            continuation.onTermination = { [weak self] _ in self?.end() }
            lock.withLock { listeners.append(continuation) }
            return stream
        }

        private func end() { lock.withLock { ended += 1 } }
        var endedCount: Int { lock.withLock { ended } }
        var lookCount: Int { lock.withLock { looks } }
    }

    private let startup = MountedVolume(id: "D", name: "Macintosh HD", root: "/")
    private let data = MountedVolume(id: "D", name: "Data", root: "/System/Volumes/Data")
    private let archive = MountedVolume(id: "A", name: "Arşiv SSD", root: "/Volumes/Arşiv SSD")
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var base: URL!
    private var keys: FakeRestoreKeys!
    private var disks: Disks!

    override func setUp() {
        base = FileManager.default.temporaryDirectory.appending(path: "ArinOverviewTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        keys = FakeRestoreKeys()
        disks = Disks()
        disks.set([startup, data])
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private func open(_ faults: StoreFaults = StoreFaults()) -> HistoryStore {
        let start = start
        return HistoryStore(folder: base.appending(path: "History", directoryHint: .isDirectory), retentionDays: { 90 },
                            now: { start }, keys: keys, files: faults.files)
    }

    private func monitor(_ store: HistoryStore) -> RestoreMonitor {
        let disks = disks!
        return RestoreMonitor(store: store, connected: { disks.connected }, events: { disks.events() })
    }

    private func ticket(on volume: String, _ state: RestoreTicket.State = .inTrash) -> RestoreTicket {
        var ticket = RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: volume, inode: 42),
                                   original: "/Users/ornek/Downloads/Gizli.dmg", at: start)
        guard state != .pending else { return ticket }
        ticket.found(in: .init(path: "/Users/ornek/.Trash/Gizli.dmg", movedAt: start, fingerprint: "f1"), at: start)
        if state != .inTrash { ticket.change(to: state, at: start) }
        return ticket
    }

    private func status(_ state: RestoreStoreState, damaged: Int = 0, unopened: Int = 0) -> HistoryStoreStatus {
        HistoryStoreStatus(state: state, summaries: nil, remaining: [], damagedTickets: damaged, unopenedTickets: unopened,
                           isExcludedFromBackup: nil)
    }

    // MARK: Overview

    func testOpenTicketsAreCountedForEachDisk() async throws {
        let store = open()
        for ticket in [ticket(on: "D"), ticket(on: "D", .accessDenied), ticket(on: "D", .restored), ticket(on: "A", .volumeOffline),
                       ticket(on: "A", .pending), ticket(on: "B", .notInTrash)] { try await store.save(ticket) }
        let overview = await monitor(store).overview()
        XCTAssertEqual(overview.disks.map(\.id), ["D", "A"])
        XCTAssertEqual(overview.disks.map(\.connection), [.connected, .disconnected])
        XCTAssertEqual(overview.disks.map(\.name), ["Macintosh HD", nil])
        XCTAssertEqual(overview.disks.map(\.waiting), [2, 2])
        XCTAssertEqual(overview.disks[0].open, [.inTrash: 1, .accessDenied: 1])
        XCTAssertEqual(overview.disks[1].open, [.volumeOffline: 1, .pending: 1])
        XCTAssertEqual(overview.waiting, 4)
        XCTAssertEqual(overview.store.state, .ready)
    }

    /// Same name and place, another disk: the tickets keep waiting for theirs.
    func testNameAndPlaceDoNotMakeADisk() {
        let other = MountedVolume(id: "X", name: archive.name, root: archive.root)
        let overview = RestoreOverview(status(.ready), tickets: ["A": [.inTrash: 3]], volumes: [startup, other])
        XCTAssertEqual(overview.disks.map(\.id), ["D", "X", "A"])
        XCTAssertEqual(overview.disks.map(\.connection), [.connected, .connected, .disconnected])
        XCTAssertEqual(overview.disks.map(\.waiting), [0, 0, 3])
    }

    func testDisksThatCannotBeToldApart() {
        let copy = MountedVolume(id: "A", name: "Kopya", root: "/Volumes/Kopya")
        let blank = MountedVolume(id: " ", name: "Boş", root: "/Volumes/Boş"), none = MountedVolume(id: nil, name: "Yok", root: "/Volumes/Yok")
        let overview = RestoreOverview(status(.ready), tickets: ["A": [.inTrash: 3]], volumes: [startup, data, archive, copy, blank, none])
        XCTAssertEqual(overview.disks.count, 4)
        XCTAssertEqual(overview.disks.filter { $0.connection == .connected }.map(\.id), ["D"])
        XCTAssertEqual(overview.disks.first { $0.id == "A" }?.connection, .unidentified)
        XCTAssertEqual(overview.disks.first { $0.id == "A" }?.waiting, 3)
        XCTAssertEqual(overview.disks.filter { $0.name == "Boş" || $0.name == "Yok" }.map(\.waiting), [nil, nil])
        XCTAssertEqual(Set(overview.disks.map(\.id)).count, 4)
        XCTAssertEqual(overview.waiting, 3)
    }

    /// The system's own volumes are only listed when a ticket is on them.
    func testVolumesOfTheSystemAreHidden() {
        let hidden = MountedVolume(id: "P", name: "Preboot", root: "/System/Volumes/Preboot")
        XCTAssertEqual(RestoreOverview(status(.ready), tickets: [:], volumes: [startup, data, hidden]).disks.map(\.id), ["D"])
        let overview = RestoreOverview(status(.ready), tickets: ["P": [.inTrash: 1]], volumes: [startup, hidden])
        XCTAssertEqual(overview.disks.map(\.connection), [.connected, .connected])
    }

    func testUnknownIsNeverZero() {
        for state in RestoreStoreState.allCases {
            let isListed = ![.inUse, .deletionIncomplete, .storageFailed].contains(state)
            for (damaged, unopened) in [(0, 0), (1, 0), (0, 1)] {
                let overview = RestoreOverview(status(state, damaged: damaged, unopened: unopened), tickets: [:], volumes: [startup])
                let expected = isListed && damaged + unopened == 0 ? 0 : nil
                XCTAssertEqual(overview.waiting, expected, "\(state) \(damaged) \(unopened)")
                XCTAssertEqual(overview.disks[0].waiting, expected, "\(state) \(damaged) \(unopened)")
            }
        }
    }

    func testMissingKeyLeavesTheNumberOpen() async throws {
        try await open().save(ticket(on: "D"))
        keys.replace(with: nil)
        let overview = await monitor(open()).overview()
        XCTAssertEqual(overview.store.state, .keyMissing)
        XCTAssertFalse(overview.isComplete)
        XCTAssertNil(overview.waiting)
    }

    func testPrintingRevealsNoDisk() {
        let before = RestoreOverview(status(.ready), tickets: [:], volumes: [startup])
        let after = RestoreOverview(status(.keyMissing), tickets: ["GIZLI-UUID": [.inTrash: 1]],
                                    volumes: [startup, MountedVolume(id: "GIZLI-2", name: "Gizli disk", root: "/Volumes/Gizli disk")])
        let update = RestoreUpdate(overview: after, changes: after.changes(since: before))
        var dumped = ""
        dump(update, to: &dumped)
        for text in [dumped, "\(update)", String(reflecting: update), "\(after.disks)", "\(update.changes)"] {
            XCTAssertFalse(text.contains("GIZLI") || text.contains("Gizli") || text.contains("Macintosh") || text.contains("/Volumes"), text)
        }
        XCTAssertTrue("\(update.changes)".contains("store(ready → keyMissing)"))
    }

    // MARK: Changes

    /// Fails instead of hanging when nothing arrives.
    private func next(_ iterator: inout AsyncStream<RestoreUpdate>.Iterator, line: UInt = #line) async throws -> RestoreUpdate {
        let watchdog = Task {
            try await Task.sleep(for: .seconds(10))
            XCTFail("Bildirim gelmedi", line: line)
            exit(1)
        }
        defer { watchdog.cancel() }
        let update = await iterator.next()
        return try XCTUnwrap(update, line: line)
    }

    func testDiskAndTicketChangesAreReported() async throws {
        let store = open()
        try await store.save(ticket(on: "A"))
        var updates = monitor(store).updates().makeAsyncIterator()
        var update = try await next(&updates)
        XCTAssertEqual(update.changes, [])
        XCTAssertEqual(update.overview.disks.map(\.connection), [.connected, .disconnected])

        disks.set([startup, data, archive])
        update = try await next(&updates)
        XCTAssertEqual(update.changes, [.connected("A")])
        XCTAssertEqual(update.overview.disks.last?.waiting, 1)

        disks.set([startup, data])
        update = try await next(&updates)
        XCTAssertEqual(update.changes, [.disconnected("A")])

        try await store.save(ticket(on: "D"))
        update = try await next(&updates)
        XCTAssertEqual(update.changes, [.content])
        XCTAssertEqual(update.overview.waiting, 2)
    }

    func testStoreStateChangesAreReported() async throws {
        let faults = StoreFaults(), store = open(faults)
        try await store.save(ticket(on: "D"))
        var updates = monitor(store).updates().makeAsyncIterator()
        _ = try await next(&updates)
        faults.fail([.create])
        do { try await store.save(ticket(on: "D")) } catch {}
        var update = try await next(&updates)
        XCTAssertEqual(update.changes, [.store(from: .ready, to: .storageFailed)])
        XCTAssertNil(update.overview.waiting)
        faults.fail([])
        _ = await store.retry()
        update = try await next(&updates)
        XCTAssertEqual(update.changes, [.store(from: .storageFailed, to: .ready)])
        XCTAssertEqual(update.overview.waiting, 1)
    }

    /// An event without a difference, such as a disk image that is hidden, is not reported.
    func testNothingIsReportedWithoutADifference() async throws {
        let store = open()
        var updates = monitor(store).updates().makeAsyncIterator()
        _ = try await next(&updates)
        let looks = disks.lookCount
        disks.set([startup, data])
        while disks.lookCount == looks { try await Task.sleep(for: .milliseconds(5)) }
        disks.set([startup, data, archive])
        let update = try await next(&updates)
        XCTAssertEqual(update.changes, [.connected("A")])
    }

    /// Nothing is looked at without an event, and listening ends with its task.
    func testNoPollingAndNoListenerLeftBehind() async throws {
        let monitor = monitor(open()), disks = disks!
        let listener = Task { for await _ in monitor.updates() {} }
        while disks.lookCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(disks.lookCount, 1)
        listener.cancel()
        await listener.value
        for _ in 0..<400 where disks.endedCount == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(disks.endedCount, 1)
    }

    /// The disks of this Mac: volume information only.
    func testRealDisksAreListed() async throws {
        let current = try XCTUnwrap(StartupVolume.current())
        let overview = await RestoreMonitor(store: open()).overview()
        XCTAssertEqual(overview.disks.first?.id, current.id)
        XCTAssertEqual(overview.disks.first?.connection, .connected)
        XCTAssertEqual(overview.waiting, 0)
    }
}
