import XCTest
@testable import Arin

final class PrivacyCenterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPeriodEdges() {
        for (period, days) in [(PrivacyPeriod.day, 1), (.week, 7), (.month, 30)] {
            let start = now.addingTimeInterval(-86400 * Double(days))
            XCTAssertTrue(period.contains(start, now: now))
            XCTAssertFalse(period.contains(start.addingTimeInterval(-1), now: now))
            XCTAssertFalse(period.contains(now.addingTimeInterval(1), now: now))
        }
    }

    func testConsentAndScope() {
        var data = PrivacyExample(now: now)
        XCTAssertEqual(data.selected(.month, now: now).count, 5)
        data.erase(.week, at: now, acknowledged: false)
        XCTAssertEqual(data.records.count, 6)
        data.erase(.week, at: now, acknowledged: true)
        XCTAssertEqual(data.records.map(\.id), [4, 5])
        data.erase(.all, at: now, acknowledged: true)
        XCTAssertTrue(data.records.isEmpty)
    }

    func testDuplicateAndReconnectedDisk() {
        let a = MountedVolume(id: "uuid1", name: "SSD", root: "/Volumes/A")
        let b = MountedVolume(id: "uuid1", name: "SSD", root: "/Volumes/B")
        let duplicate = RestoreOverview(ready, tickets: ["uuid1": [.inTrash: 3]], volumes: [a, b])
        XCTAssertEqual(duplicate.disks.first?.connection, .unidentified)
        let connected = RestoreOverview(ready, tickets: ["uuid1": [.inTrash: 3]], volumes: [b])
        XCTAssertEqual(connected.disks.first?.connection, .connected)
        XCTAssertEqual(connected.disks.first?.waiting, 3)
    }

    private var ready: HistoryStoreStatus {
        HistoryStoreStatus(state: .ready, summaries: nil, remaining: [], damagedTickets: 0,
                           unopenedTickets: 0, isExcludedFromBackup: nil)
    }

    func testReportOmitsDiskDetails() {
        let disk = MountedVolume(id: "secret-id", name: "private-name", root: "/Volumes/personal")
        let model = RestoreOverview(ready, tickets: ["secret-id": [.pending: 2]], volumes: [disk])
        let report = PrivacyOverview().diagnostic(events: 7, overview: model)
        for fragment in ["secret-id", "private-name", "personal", "/Volumes"] {
            XCTAssertFalse(report.contains(fragment))
        }
        XCTAssertTrue(report.contains("Oturum olayları · 7"))
    }

    func testSessionLogLimit() async {
        await MainActor.run {
            let scan = Inspection()
            for _ in 0..<52 { scan.logAccess(.finder) }
            scan.logAccess(.preview)
            XCTAssertEqual(scan.accessEvents.count, 50)
            XCTAssertEqual(scan.accessEvents.first?.event, .preview)
            scan.clearAccessLog()
            XCTAssertTrue(scan.accessEvents.isEmpty)
        }
    }
}

extension PrivacyCenterTests {
    @MainActor func testOnlyConfirmedSnapshotIsDeleted() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(folder: dir, keys: FakeRestoreKeys())
        let model = PrivacyDeletion(store: store)
        let ticket = RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file,
                                   identity: FileIdentity(volumeID: "test", inode: 1),
                                   original: "/private/example", at: .now)
        try await store.save(ticket)
        await model.load(.day)
        let first = try XCTUnwrap(model.preview)
        XCTAssertFalse(model.allowed(first))
        await model.confirm(first)
        let before = await store.privacySnapshot()
        XCTAssertEqual(before.openTickets, 1)
        model.consent = true
        await model.load(.all)
        XCTAssertFalse(model.consent)
        let current = try XCTUnwrap(model.preview)
        model.consent = true
        XCTAssertFalse(model.allowed(first))
        XCTAssertTrue(model.allowed(current))
        let newer = RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file,
                                  identity: FileIdentity(volumeID: "test", inode: 2),
                                  original: "/private/later", at: .now)
        try await store.save(newer)
        await model.confirm(current)
        let remaining = await store.restoreTickets()
        XCTAssertEqual(remaining.map(\.id), [newer.id])
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.consent)
    }

    func testPreviewPeriodsMatchExamples() {
        for period in PrivacyPeriod.allCases {
            for offset in [-720, -169, -24, 0, 1] {
                let day = now.addingTimeInterval(Double(offset) * 3600)
                XCTAssertEqual(period.contains(day, now: now), period.backend.contains(day, now: now))
            }
        }
    }
}

extension PrivacyCenterTests {
    func testAccessRemovalLeavesTicketAndDiagnosticPrivate() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = HistoryStore(folder: dir, keys: FakeRestoreKeys())
        let ticket = RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file,
                                   identity: FileIdentity(volumeID: "private-volume", inode: 8),
                                   original: "/private/secret-folder/private-file",
                                   folderBookmark: Data([1]), at: .now)
        try await store.save(ticket)
        let before = await store.privacySnapshot()
        XCTAssertEqual(before.accesses.count, 1)
        XCTAssertFalse(before.diagnostic(events: 1).contains("secret-folder"))
        let result = try await store.removeFolderAccesses(before.accesses)
        XCTAssertEqual(result.removed, 1)
        let after = await store.privacySnapshot()
        XCTAssertTrue(after.accesses.isEmpty)
        XCTAssertEqual(after.openTickets, 1)
    }
}
