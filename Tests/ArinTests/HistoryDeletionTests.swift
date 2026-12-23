import CryptoKit
import XCTest
@testable import Arin

/// Deleting part of the history, with a fake key and a temporary folder only.
final class HistoryDeletionTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000.123456789)   // 2027-01-15 08:00 UTC; real times have fractions
        var now: Date { lock.withLock { date } }
        func advance(hours: Double) { lock.withLock { date += hours * 3_600 } }
    }

    private var base: URL!
    private var keys: FakeRestoreKeys!
    private var clock: Clock!

    override func setUp() {
        base = FileManager.default.temporaryDirectory.appending(path: "ArinDeletionTests-\(UUID().uuidString)",
                                                                directoryHint: .isDirectory)
        keys = FakeRestoreKeys()
        clock = Clock()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private var folder: URL { base.appending(path: "History", directoryHint: .isDirectory) }
    private var restore: URL { folder.appending(path: "Restore", directoryHint: .isDirectory) }
    private var scopeFile: URL { folder.appending(path: "deleting-scope") }

    private func open(_ faults: StoreFaults = StoreFaults()) -> HistoryStore {
        let clock = clock!
        return HistoryStore(folder: folder, retentionDays: { 90 }, now: { clock.now },
                            timeZone: { TimeZone(identifier: "UTC")! }, keys: keys, files: faults.files)
    }

    private func item() -> ScanItem {
        ScanItem(id: .init("16777234:1"), location: URL(filePath: "/Users/ornek/Downloads/Gizli.dmg"), parentID: nil,
                 category: .installer, logicalSize: 10, allocatedSize: 20, modified: nil, risk: .review, reason: .installerImage)
    }

    private func sample(_ available: Int64) -> VolumeSample {
        VolumeSample(takenAt: clock.now, available: available, availableForImportantUsage: available, capacity: 1_000)
    }

    private func ticket(_ run: UUID, closed: Bool = false) -> RestoreTicket {
        var ticket = RestoreTicket(runID: run, itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: "V", inode: 42),
                                   original: "/Users/ornek/Downloads/Gizli.dmg", at: clock.now)
        ticket.found(in: .init(path: "/Users/ornek/.Trash/Gizli.dmg", movedAt: clock.now, fingerprint: "f1"), at: clock.now)
        if closed { ticket.change(to: .restored, at: clock.now) }
        return ticket
    }

    private func url(_ ticket: RestoreTicket) -> URL { restore.appending(path: "\(ticket.id.uuidString).ticket") }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    private struct Filled {
        var runs: [HistoryRun] = []
        /// Same order as `runs`: one active, one closed, one active …
        var tickets: [RestoreTicket] = []
    }

    /// A cleanup with a ticket and a measurement 40 days, 20 days, 3 days and 2 hours ago.
    @discardableResult
    private func fill() async throws -> Filled {
        let store = open()
        var filled = Filled()
        for (index, wait) in ([0, 480, 408, 70] as [Double]).enumerated() {
            clock.advance(hours: wait)
            let run = try await store.begin([item()], volumes: ["V"])
            let ticket = ticket(run.id, closed: index % 2 == 1)
            try await store.save(ticket)
            try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)
            try await store.finish(run.id)
            try await store.add(sample(Int64(index)), on: "V")
            filled.runs.append(run)
            filled.tickets.append(ticket)
        }
        clock.advance(hours: 2)
        return filled
    }

    private struct Contents: Equatable {
        let runs: Set<UUID>, tickets: Set<UUID>, samples: Set<Int64>
    }

    private func contents(_ store: HistoryStore) async -> Contents {
        let days = await store.days(on: "V", from: .distantPast, to: clock.now + 400 * 86_400)
        return await Contents(runs: Set(store.runs().map(\.id)), tickets: Set(store.restoreTickets().map(\.id)),
                              samples: Set(days.flatMap { [$0.first, $0.last].compactMap { $0?.available } }))
    }

    private func expected(_ filled: Filled, _ kept: [Int]) -> Contents {
        Contents(runs: Set(kept.map { filled.runs[$0].id }), tickets: Set(kept.map { filled.tickets[$0].id }),
                 samples: Set(kept.map(Int64.init)))
    }

    private func assertThrows(_ expected: HistoryError, _ message: String = "", line: UInt = #line,
                              _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("Hata bekleniyordu \(message)", line: line)
        } catch {
            XCTAssertEqual(error as? HistoryError, expected, message, line: line)
        }
    }

    // MARK: Preview

    func testPeriodIncludesBothEnds() {
        let now = clock.now
        for (period, hours) in [(DeletionPeriod.day, 24.0), (.week, 168), (.month, 720)] {
            let start = now - hours * 3_600
            XCTAssertTrue(period.contains(start, now: now) && period.contains(now, now: now))
            XCTAssertFalse(period.contains(start - 1, now: now) || period.contains(now + 1, now: now))
        }
        XCTAssertTrue(DeletionPeriod.all.contains(now + 1, now: now))
        XCTAssertTrue(DeletionPeriod.all.contains(.distantPast, now: now))
    }

    func testPreviewCountsAndDeletionRemovesTheSame() async throws {
        let cases: [(DeletionPeriod, kept: [Int], active: Int, closed: Int)] = [
            (.day, [0, 1, 2], 0, 1), (.week, [0, 1], 1, 1), (.month, [0], 1, 2), (.all, [], 2, 2)]
        for (period, kept, active, closed) in cases {
            try? FileManager.default.removeItem(at: folder)
            keys.replace(with: nil)
            let filled = try await fill()
            let store = open()
            let before = await contents(store)
            let preview = try await store.previewDeletion(of: period)
            XCTAssertEqual([preview.summaries, preview.measurements, preview.tickets], Array(repeating: 4 - kept.count, count: 3),
                           "\(period)")
            XCTAssertEqual([preview.activeTickets, preview.closedTickets], [active, closed], "\(period)")
            XCTAssertEqual(preview.needsTicketConsent, active > 0)
            let unchanged = await contents(store)
            XCTAssertEqual(unchanged, before, "Önizleme bir şeyi değiştirdi")

            let result = try await store.delete(preview, givesUpRestoring: true)
            XCTAssertEqual([result.summaries, result.measurements, result.tickets],
                           [preview.summaries, preview.measurements, preview.tickets], "\(period)")
            for store in [store, open()] {
                let left = await contents(store)
                XCTAssertEqual(left, expected(filled, kept), "\(period)")
            }
            XCTAssertFalse(exists(scopeFile))
            // Only `all` leaves no use for the key.
            XCTAssertEqual(keys.current == nil, period == .all)
            let status = await store.status()
            XCTAssertEqual(status.state, .ready)
        }
    }

    func testPreviewOfNothing() async throws {
        let store = open()
        for period in DeletionPeriod.allCases {
            let preview = try await store.previewDeletion(of: period)
            XCTAssertTrue(preview.isEmpty)
            XCTAssertFalse(exists(folder), "Önizleme klasör oluşturdu")
        }
        let preview = try await store.previewDeletion(of: .week)
        try await store.delete(preview, givesUpRestoring: false)
    }

    /// Yesterday's first measurement is older than 24 hours, its last one is not.
    func testMeasurementsAreDatedOneByOne() async throws {
        let store = open()
        try await store.add(sample(1), on: "V")                         // 08:00
        clock.advance(hours: 10)
        try await store.add(sample(2), on: "V")                         // 18:00
        clock.advance(hours: 20)                                        // 14:00, next day
        let preview = try await store.previewDeletion(of: .day)
        XCTAssertEqual(preview.measurements, 1)
        try await store.delete(preview, givesUpRestoring: false)
        let days = await open().days(on: "V", from: .distantPast, to: clock.now + 86_400)
        XCTAssertEqual(days.map(\.first.available), [1])
        XCTAssertEqual(days.map(\.last), [nil])
    }

    /// The date of the cleanup decides; a ticket without one has its own.
    func testTicketsFollowTheirCleanup() async throws {
        let store = open()
        let run = try await store.begin([item()], volumes: [])
        clock.advance(hours: 5)
        let late = ticket(run.id), orphan = ticket(UUID())
        try await store.save(late)
        try await store.save(orphan)
        try await store.finish(run.id)
        clock.advance(hours: 20)                                        // The cleanup is 25 hours old, the tickets 20.
        let preview = try await store.previewDeletion(of: .day)
        XCTAssertEqual([preview.summaries, preview.tickets], [0, 1])
        try await store.delete(preview, givesUpRestoring: true)
        let left = await store.restoreTickets()
        XCTAssertEqual(left.map(\.id), [late.id])
        await assertThrows(.deleted) { try await store.save(orphan) }
    }

    // MARK: Consent

    func testActiveTicketsNeedTheirOwnConsent() async throws {
        let filled = try await fill()
        let store = open()
        let week = try await store.previewDeletion(of: .week)
        await assertThrows(.ticketConsentRequired) { try await store.delete(week, givesUpRestoring: false) }
        let unchanged = await contents(store)
        XCTAssertEqual(unchanged, expected(filled, [0, 1, 2, 3]))
        XCTAssertFalse(exists(scopeFile))
        // Closed tickets cannot be restored anyway.
        let day = try await store.previewDeletion(of: .day)
        try await store.delete(day, givesUpRestoring: false)
        let left = await contents(store)
        XCTAssertEqual(left, expected(filled, [0, 1, 2]))
    }

    /// Records saved after the preview are not covered by the consent, in any period.
    func testNewRecordsAreNotPartOfAnEarlierPreview() async throws {
        for period in DeletionPeriod.allCases {
            try? FileManager.default.removeItem(at: folder)
            keys.replace(with: nil)
            let filled = try await fill()
            let store = open()
            let preview = try await store.previewDeletion(of: period)
            let run = try await store.begin([item()], volumes: ["V"])
            let new = ticket(run.id), late = ticket(filled.runs[3].id)
            try await store.save(new)
            try await store.save(late)
            try await store.finish(run.id)
            // The first adds to a day that is listed, the second is saved after it.
            try await store.add(sample(70), on: "V")
            try await store.add(sample(80), on: "W")
            let result = try await store.delete(preview, givesUpRestoring: true)
            XCTAssertEqual([result.summaries, result.measurements, result.tickets],
                           [preview.summaries, preview.measurements, preview.tickets], "\(period)")
            for store in [store, open()] {
                let left = await contents(store)
                XCTAssertTrue(left.runs.contains(run.id), "\(period): yeni özet silindi")
                XCTAssertTrue(left.tickets.isSuperset(of: [new.id, late.id]), "\(period): yeni geri alma kaydı silindi")
                XCTAssertTrue(left.samples.contains(70), "\(period): yeni ölçüm silindi")
                let other = await store.today(on: "W")
                XCTAssertEqual(other?.first.available, 80)
            }
            XCTAssertNotNil(keys.current, "\(period): yeni kaydın anahtarı silindi")
            // The kept ticket can still change, the deleted ones cannot come back.
            var closed = late
            closed.change(to: .restored, at: clock.now)
            try await store.save(closed)
            await assertThrows(.deleted) { try await store.save(filled.tickets[3]) }
            await assertThrows(.deleted) { try await store.save(ticket(filled.runs[3].id)) }
        }
    }

    func testDeletingTwiceRemovesNothingMore() async throws {
        let filled = try await fill()
        let store = open()
        let week = try await store.previewDeletion(of: .week), month = try await store.previewDeletion(of: .month)
        try await store.delete(week, givesUpRestoring: true)
        let again = try await store.delete(week, givesUpRestoring: true)
        XCTAssertEqual(again, HistoryDeletionResult(summaries: 0, measurements: 0, tickets: 0))
        let rest = try await store.delete(month, givesUpRestoring: true)
        XCTAssertEqual(rest, HistoryDeletionResult(summaries: 1, measurements: 1, tickets: 1))
        let left = await contents(store)
        XCTAssertEqual(left, expected(filled, [0]))
    }

    func testRunningCleanupStopsPreviewAndDeletion() async throws {
        let filled = try await fill()
        let store = open()
        let preview = try await store.previewDeletion(of: .week)
        let run = try await store.begin([item()], volumes: [])
        await assertThrows(.cleanupRunning) { _ = try await store.previewDeletion(of: .week) }
        await assertThrows(.cleanupRunning) { try await store.delete(preview, givesUpRestoring: true) }
        try await store.finish(run.id)
        let left = await contents(store)
        XCTAssertTrue(left.tickets == expected(filled, [0, 1, 2, 3]).tickets)
        try await store.delete(preview, givesUpRestoring: true)
    }

    // MARK: Unreadable records

    func testUnreadableTicketsOnlyBelongToAll() async throws {
        let filled = try await fill()
        try Data("bozuk".utf8).write(to: url(filled.tickets[3]))
        let data = try Data(contentsOf: url(filled.tickets[2]))
        var foreign = data
        foreign[10] ^= 1
        try foreign.write(to: url(filled.tickets[2]))
        let aside = folder.appending(path: "summary.corrupt-\(UUID().uuidString).json")
        try Data("x".utf8).write(to: aside)
        let store = open()
        let week = try await store.previewDeletion(of: .week)
        XCTAssertEqual([week.summaries, week.tickets, week.keptUnreadableTickets], [2, 0, 2])
        try await store.delete(week, givesUpRestoring: false)
        var status = await store.status()
        XCTAssertEqual([status.damagedTickets, status.unopenedTickets], [1, 1])
        XCTAssertTrue(exists(aside))

        let all = try await store.previewDeletion(of: .all)
        XCTAssertEqual([all.activeTickets, all.closedTickets, all.unreadableTickets, all.keptUnreadableTickets], [1, 1, 2, 0])
        XCTAssertTrue(all.needsTicketConsent)
        let result = try await store.delete(all, givesUpRestoring: true)
        XCTAssertEqual(result.tickets, 4)
        status = await store.status()
        XCTAssertEqual([status.damagedTickets, status.unopenedTickets], [0, 0])
        XCTAssertFalse(exists(aside))
        XCTAssertNil(keys.current)
    }

    /// Nobody can tell whether tickets without their key are active.
    func testMissingKeyNeedsConsentForAll() async throws {
        try await fill()
        keys.replace(with: nil)
        let store = open()
        let day = try await store.previewDeletion(of: .day)
        XCTAssertEqual([day.summaries, day.tickets, day.keptUnreadableTickets], [1, 0, 4])
        let all = try await store.previewDeletion(of: .all)
        XCTAssertEqual(all.unreadableTickets, 4)
        await assertThrows(.ticketConsentRequired) { try await store.delete(all, givesUpRestoring: false) }
        try await store.delete(all, givesUpRestoring: true)
        let status = await store.status()
        XCTAssertEqual(status.state, .ready)
    }

    func testDeletionIsNotOfferedWhenTicketsCannotBeListed() async throws {
        try await fill()
        XCTAssertEqual(chmod(restore.path(percentEncoded: false), 0), 0)
        defer { chmod(restore.path(percentEncoded: false), 0o700) }
        let store = open()
        await assertThrows(.restoreUnavailable(.storageFailed)) { _ = try await store.previewDeletion(of: .week) }
    }

    // MARK: Interruptions

    /// Stops after every single step in turn and launches again.
    func testInterruptedDeletionFinishesTheSameScope() async throws {
        for period in [DeletionPeriod.week, .all] {
            var steps = 0, untouched = 0, finished = 0
            while true {
                try? FileManager.default.removeItem(at: folder)
                keys.replace(with: nil)
                let filled = try await fill()
                let faults = StoreFaults()
                let store = open(faults)
                let preview = try await store.previewDeletion(of: period)
                // Saved after the preview: must survive the crash as well.
                let new = ticket(UUID())
                try await store.save(new)
                faults.crash(after: steps)
                _ = try? await store.delete(preview, givesUpRestoring: true)
                if !faults.hasCrashed { break }
                let started = exists(scopeFile)
                if started {
                    let text = try String(contentsOf: scopeFile, encoding: .utf8)
                    XCTAssertFalse(text.contains("ornek") || text.contains("Gizli"))
                }

                let reopened = open()
                let left = await contents(reopened)
                let status = await reopened.status()
                XCTAssertEqual(status.state, .ready, "\(period), adım \(steps)")
                XCTAssertFalse(exists(scopeFile))
                XCTAssertTrue(left.tickets.contains(new.id), "\(period), adım \(steps): kapsam dışı kayıt silindi")
                XCTAssertNotNil(keys.current)
                let isWhole = left.runs.count == 4
                if started { XCTAssertFalse(isWhole, "\(period), adım \(steps): silme tamamlanmadı") }
                let whole = expected(filled, isWhole ? [0, 1, 2, 3] : period == .all ? [] : [0, 1])
                XCTAssertEqual(left, Contents(runs: whole.runs, tickets: whole.tickets.union([new.id]), samples: whole.samples),
                               "\(period), adım \(steps): yarım kaldı")
                if isWhole { untouched += 1 } else { finished += 1 }
                steps += 1
                XCTAssertLessThan(steps, 60)
            }
            XCTAssertGreaterThanOrEqual(untouched, 4, "\(period)")
            XCTAssertGreaterThanOrEqual(finished, 8, "\(period)")
        }
    }

    func testFileThatCannotBeDeletedKeepsTheHistoryClosedUntilRetried() async throws {
        let filled = try await fill()
        let faults = StoreFaults()
        let store = open(faults)
        let preview = try await store.previewDeletion(of: .week)
        let locked = url(filled.tickets[2]).path(percentEncoded: false)
        XCTAssertEqual(chflags(locked, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(locked, 0) }
        await assertThrows(.deletionIncomplete([.files])) { try await store.delete(preview, givesUpRestoring: true) }
        // What is not affected stays visible, and nothing deleted is.
        let runs = await store.runs()
        XCTAssertEqual(Set(runs.map(\.id)), expected(filled, [0, 1]).runs)
        await assertThrows(.deletionIncomplete([.files])) { try await store.add(sample(9), on: "V") }
        await assertThrows(.deletionIncomplete([.files])) { _ = try await store.previewDeletion(of: .all) }
        var status = await store.retry()
        XCTAssertEqual(status.state, .deletionIncomplete)
        XCTAssertEqual(status.remaining, [.files])
        chflags(locked, 0)
        status = await store.retry()
        XCTAssertEqual(status.state, .ready)
        for store in [store, open()] {
            let left = await contents(store)
            XCTAssertEqual(left, expected(filled, [0, 1]))
        }
    }

    func testKeyThatCannotBeDeletedIsReported() async throws {
        try await fill()
        let store = open()
        let preview = try await store.previewDeletion(of: .all)
        keys.keepKey(true)
        await assertThrows(.deletionIncomplete([.key])) { try await store.delete(preview, givesUpRestoring: true) }
        keys.keepKey(false)
        let status = await open().status()
        XCTAssertEqual(status.state, .ready)
        XCTAssertNil(keys.current)
    }

    /// The user may want everything gone after a part has failed.
    func testEverythingCanBeDeletedAfterAnIncompletePart() async throws {
        let filled = try await fill()
        let store = open()
        let preview = try await store.previewDeletion(of: .week)
        let locked = url(filled.tickets[2]).path(percentEncoded: false)
        XCTAssertEqual(chflags(locked, UInt32(UF_IMMUTABLE)), 0)
        defer { chflags(locked, 0) }
        await assertThrows(.deletionIncomplete([.files])) { try await store.delete(preview, givesUpRestoring: true) }
        chflags(locked, 0)
        try await store.deleteAll()
        XCTAssertFalse(exists(scopeFile))
        let left = await contents(open())
        XCTAssertEqual(left, Contents(runs: [], tickets: [], samples: []))
    }

    func testDeletionThatCannotBeRecordedChangesNothing() async throws {
        let filled = try await fill()
        for step in [DurableFiles.Step.create, .syncFile, .rename] {
            let faults = StoreFaults()
            let store = open(faults)
            let preview = try await store.previewDeletion(of: .week)
            faults.fail([step])
            await assertThrows(.deletionNotStarted, "\(step)") { try await store.delete(preview, givesUpRestoring: true) }
            faults.fail([])
            let left = await contents(open())
            XCTAssertEqual(left, expected(filled, [0, 1, 2, 3]), "\(step)")
            try await store.add(sample(3), on: "V")
        }
    }

    /// A scope that is damaged or comes from a newer version must not delete by guesswork.
    func testUnknownScopeDeletesNothing() async throws {
        let filled = try await fill()
        for text in ["", "{", "{\"version\":2,\"runs\":[],\"measurements\":[],\"ticketFiles\":[],\"setAside\":[],\"includesKey\":true}"] {
            try Data(text.utf8).write(to: scopeFile)
            let left = await contents(open())
            XCTAssertEqual(left, expected(filled, [0, 1, 2, 3]))
            XCTAssertNotNil(keys.current)
        }
    }

    /// The names in the scope come from a file and must not lead anywhere else.
    func testScopeCannotReachOtherFiles() async throws {
        try await fill()
        let outside = folder.appending(path: "\(UUID().uuidString).ticket"), other = base.appending(path: "baska.txt")
        try Data("a".utf8).write(to: outside)
        try Data("b".utf8).write(to: other)
        var scope = HistoryDeletionScope()
        scope.ticketFiles = ["../\(outside.lastPathComponent)", "damaged/../../\(outside.lastPathComponent)", "../../baska.txt"]
        scope.setAside = ["../baska.txt", "summary.corrupt-/../../baska.txt", "summary.json"]
        try JSONEncoder().encode(scope).write(to: scopeFile)
        let left = await contents(open())
        XCTAssertEqual(left.runs.count, 4)
        XCTAssertTrue(exists(outside) && exists(other))
    }
}
