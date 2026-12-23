import XCTest
@testable import Arin

/// Uses a temporary folder and synthetic items only.
final class HistoryStoreTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
        private var zone = TimeZone(identifier: "UTC")!
        private var retention = 90
        var now: Date { lock.withLock { date } }
        var timeZone: TimeZone { lock.withLock { zone } }
        var days: Int { lock.withLock { retention } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
        func move(to identifier: String) { lock.withLock { zone = TimeZone(identifier: identifier)! } }
        func keep(days: Int) { lock.withLock { retention = days } }
    }

    private enum Failure: String { case permissionDenied }

    private let hour: TimeInterval = 3_600
    private let day: TimeInterval = 86_400
    private var folder: URL!
    private var clock: Clock!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "ArinHistoryTests-\(UUID().uuidString)/History", directoryHint: .isDirectory)
        clock = Clock()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
    }

    private var file: URL { folder.appending(path: "summary.json") }

    /// A new store on the same folder stands for a relaunch.
    private func open() -> HistoryStore {
        let clock = clock!
        return HistoryStore(folder: folder, retentionDays: { clock.days }, now: { clock.now },
                            timeZone: { clock.timeZone })
    }

    private func item(_ name: String, _ size: Int64) -> ScanItem {
        ScanItem(id: .init("16777234:\(name.hashValue)"), location: URL(filePath: "/Users/ornek/Downloads/\(name)"),
                 parentID: nil, category: .installer, logicalSize: size, allocatedSize: size * 2, modified: nil,
                 risk: .review, reason: .installerImage)
    }

    private func sample(_ available: Int64, capacity: Int64 = 1_000) -> VolumeSample {
        VolumeSample(takenAt: clock.now, available: available, availableForImportantUsage: available, capacity: capacity)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
    }

    // MARK: Cleanups

    func testCleanupSurvivesRelaunch() async throws {
        let store = open()
        let run = try await store.begin([item("a.dmg", 10), item("b.dmg", 20), item("c.dmg", 40)],
                                        volumes: ["V"], appVersion: "0.2.0")
        try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)
        try await store.record(.skipped(.modified), for: run.items[1].id, in: run.id)
        try await store.record(.failed(Failure.permissionDenied), for: run.items[2].id, in: run.id)
        clock.advance(5)
        try await store.finish(run.id, freeSpaceChange: -3)

        let before = await store.runs()
        let after = await open().runs()
        XCTAssertEqual(after, before)
        let saved = try XCTUnwrap(after.first)
        XCTAssertEqual(saved.state, .completed)
        XCTAssertEqual(saved.finishedAt, clock.now)
        XCTAssertEqual(saved.items.map(\.status.code), [nil, "modified", "permissionDenied"])
        XCTAssertEqual(saved.selected, .init(count: 3, logicalSize: 70, allocatedSize: 140))
        XCTAssertEqual(saved.moved, .init(count: 1, logicalSize: 10, allocatedSize: 20))
        XCTAssertEqual(saved.freeSpaceChange, -3)
    }

    func testNewestRunComesFirst() async throws {
        let store = open()
        var ids: [UUID] = []
        for _ in 0..<3 {
            let run = try await store.begin([], volumes: [])
            try await store.finish(run.id, stopped: true)
            ids.append(run.id)
            clock.advance(60)
        }
        let latest = await store.runs(limit: 2)
        XCTAssertEqual(latest.map(\.id), [ids[2], ids[1]])
        XCTAssertEqual(latest.first?.state, .stopped)
    }

    func testCrashLeavesInterruptedRunWithUnknownItems() async throws {
        let store = open()
        let run = try await store.begin([item("a.dmg", 10), item("b.dmg", 20)], volumes: [])
        try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)

        let reopened = open()
        let runs = await reopened.runs()
        let saved = try XCTUnwrap(runs.first)
        XCTAssertEqual(saved.state, .interrupted)
        XCTAssertNil(saved.finishedAt)
        XCTAssertEqual(saved.items.map(\.status), [.movedToTrash, .unknown])
        await assertThrows(.notRunning) { try await reopened.finish(run.id) }
        await assertThrows(.notFound) { try await reopened.finish(UUID()) }
    }

    func testFileHoldsNoPathsOrNames() async throws {
        let store = open()
        let secret = item("Gizli-Belge.dmg", 10)
        let run = try await store.begin([secret], volumes: ["V"])
        try await store.record(.skipped(.missing), for: run.items[0].id, in: run.id)
        try await store.finish(run.id)
        try await store.add(sample(5), on: "V")
        let text = try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "\\/", with: "/")
        for word in ["Gizli", "ornek", "Users", "Downloads", secret.id.rawValue] {
            XCTAssertFalse(text.contains(word), word)
        }
    }

    // MARK: Results and comparison

    func testFiguresAreKeptApart() async throws {
        let store = open()
        let sizes: [Int64] = [1, 10, 100, 1_000, 10_000]
        let run = try await store.begin(sizes.map { item("\($0).dmg", $0) }, volumes: ["V"])
        try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)
        try await store.record(.skipped(.modified), for: run.items[1].id, in: run.id)
        try await store.record(.skipped(.cancelled), for: run.items[2].id, in: run.id)
        try await store.record(.failed(Failure.permissionDenied), for: run.items[3].id, in: run.id)
        try await store.finish(run.id)                                  // the last outcome was never saved

        let saved = await open().runs()
        let figures = try XCTUnwrap(saved.first).figures
        XCTAssertEqual(figures.selected, .init(count: 5, logicalSize: 11_111, allocatedSize: 22_222))
        XCTAssertEqual(figures.moved, .init(count: 1, logicalSize: 1, allocatedSize: 2))
        XCTAssertEqual(figures.skipped, .init(count: 2, logicalSize: 110, allocatedSize: 220))
        XCTAssertEqual(figures.failed, .init(count: 1, logicalSize: 1_000, allocatedSize: 2_000))
        XCTAssertEqual(figures.unknown, .init(count: 1, logicalSize: 10_000, allocatedSize: 20_000))
        XCTAssertNil(figures.freeSpaceChange, "Not measured is not zero")
    }

    func testPreviousCleanupIsCompletedEarlierAndOnTheSameDisk() async throws {
        let store = open()
        func cleanup(_ volumes: [String], stopped: Bool = false) async throws -> UUID {
            clock.advance(60)
            let run = try await store.begin([], volumes: volumes)
            try await store.finish(run.id, stopped: stopped, freeSpaceChange: 5)
            return run.id
        }
        let first = try await cleanup(["V"])
        let second = try await cleanup(["V"])
        _ = try await cleanup(["V"], stopped: true)
        _ = try await cleanup(["W"])
        let both = try await cleanup(["V", "W"])
        clock.advance(60)
        let current = try await store.begin([], volumes: ["V"])

        let whileRunning = await store.previousCompleted(on: ["V"], before: current.id)
        XCTAssertEqual(whileRunning?.id, second, "Not the stopped one, not another disk")
        try await store.finish(current.id)
        let afterwards = await store.previousCompleted(on: ["V"], before: current.id)
        XCTAssertEqual(afterwards?.id, second, "Never the cleanup itself")
        let ofSecond = await store.previousCompleted(on: ["V"], before: second)
        XCTAssertEqual(ofSecond?.id, first)
        let ofFirst = await store.previousCompleted(on: ["V"], before: first)
        XCTAssertNil(ofFirst)
        let dryRun = await store.previousCompleted(on: ["V"])
        XCTAssertEqual(dryRun?.id, current.id)
        let anyOrder = await store.previousCompleted(on: ["W", "V"])
        XCTAssertEqual(anyOrder?.id, both)
    }

    func testNoComparisonWithoutAKnownDisk() async throws {
        let store = open()
        for volumes in [[], [""], ["V", " "]] {
            let run = try await store.begin([], volumes: volumes)
            try await store.finish(run.id)
            let previous = await store.previousCompleted(on: volumes)
            XCTAssertNil(previous)
        }
        let run = try await store.begin([], volumes: ["V"])
        try await store.finish(run.id)
        let unknown = await store.previousCompleted(on: ["V"], before: UUID())
        XCTAssertNil(unknown, "A cleanup that is not in the history has no known position")
        let other = await store.previousCompleted(on: ["X"])
        XCTAssertNil(other)
    }

    func testInterruptedCleanupIsNotCompared() async throws {
        _ = try await open().begin([], volumes: ["V"])
        let previous = await open().previousCompleted(on: ["V"])
        XCTAssertNil(previous)
    }

    // MARK: Measurements

    func testDailyChangeUsesFirstAndLastSample() async throws {
        let store = open()
        let single = try await store.add(sample(100), on: "V")
        XCTAssertNil(single.difference)
        XCTAssertFalse(single.isCelebration)
        clock.advance(60)
        try await store.add(sample(20), on: "V")
        clock.advance(60)
        let rise = try await store.add(sample(160), on: "V")
        XCTAssertEqual(rise.difference, 60)
        XCTAssertTrue(rise.isCelebration)
        clock.advance(60)
        let drop = try await store.add(sample(70), on: "V")
        XCTAssertEqual(drop.difference, -30)
        XCTAssertFalse(drop.isCelebration)
    }

    func testVolumesAndDaysAreSeparate() async throws {
        let store = open()
        try await store.add(sample(100), on: "V")
        try await store.add(sample(500), on: "W")
        clock.advance(15 * hour + 59 * 60)                              // 23:59
        let late = try await store.add(sample(150), on: "V")
        XCTAssertEqual(late.difference, 50)
        let other = await store.today(on: "W")
        XCTAssertNil(try XCTUnwrap(other).difference)
        clock.advance(60)                                               // midnight
        let none = await store.today(on: "V")
        XCTAssertNil(none)
        let next = try await store.add(sample(400), on: "V")
        XCTAssertEqual(next.day, "2027-01-16")
        XCTAssertNil(next.difference)
    }

    func testDayFollowsLocalTimeZone() async throws {
        let store = open()
        let utc = try await store.add(sample(100), on: "V")
        clock.move(to: "Pacific/Kiritimati")                            // UTC+14, 22:00
        let same = try await store.add(sample(120), on: "V")
        XCTAssertEqual(utc.day, same.day)
        clock.advance(2 * hour)                                         // local midnight, 10:00 UTC
        let next = try await store.add(sample(130), on: "V")
        XCTAssertEqual(next.day, "2027-01-16")
    }

    func testResizedVolumeRestartsTheDay() async throws {
        let store = open()
        try await store.add(sample(100), on: "V")
        let resized = try await store.add(sample(900, capacity: 2_000), on: "V")
        XCTAssertNil(resized.difference)
        XCTAssertEqual(resized.first.available, 900)
    }

    func testRepeatedSamplesAreSavedAtMostEveryFifteenMinutes() async throws {
        let store = open()
        try await store.add(sample(100), on: "V")
        clock.advance(60)
        try await store.add(sample(110), on: "V")
        let inMemory = await store.today(on: "V")
        XCTAssertEqual(inMemory?.difference, 10)
        var onDisk = await open().today(on: "V")
        XCTAssertNil(try XCTUnwrap(onDisk).difference)
        clock.advance(HistoryStore.sampleInterval)
        try await store.add(sample(120), on: "V")
        onDisk = await open().today(on: "V")
        XCTAssertEqual(onDisk?.difference, 20)
    }

    func testDaysReturnsOnlyTheChosenVolumeOldestFirst() async throws {
        let store = open()
        let start = clock.now
        try await store.add(sample(100), on: "V")
        try await store.add(sample(500), on: "W")
        clock.advance(day)
        try await store.add(sample(200), on: "V")
        clock.advance(day)
        try await store.add(sample(600), on: "W")
        clock.advance(-3 * day)                                         // clock set back: saved last, still oldest
        try await store.add(sample(50), on: "V")

        let end = start + 3 * day
        let chosen = await store.days(on: "V", from: start - day, to: end)
        XCTAssertEqual(chosen.map(\.day), ["2027-01-14", "2027-01-15", "2027-01-16"])
        XCTAssertEqual(chosen.map(\.first.available), [50, 100, 200])
        let other = await store.days(on: "W", from: start - day, to: end)
        XCTAssertEqual(other.map(\.day), ["2027-01-15", "2027-01-17"])
        let unknown = await store.days(on: "X", from: start - day, to: end)
        XCTAssertEqual(unknown, [])
        let reopened = await open().days(on: "V", from: start - day, to: end)
        XCTAssertEqual(reopened, chosen)
    }

    func testDaysIncludesStartAndExcludesEndByLocalDay() async throws {
        clock.move(to: "Europe/Istanbul")                               // UTC+3, 11:00
        let store = open()
        let midnight = clock.now - 11 * hour
        clock.advance(-11 * hour)                                       // 00:00 on the 15th
        try await store.add(sample(1), on: "V")
        clock.advance(day - 1)                                          // 23:59:59 on the 15th
        try await store.add(sample(2), on: "V")
        clock.advance(1)                                                // 00:00 on the 16th
        try await store.add(sample(3), on: "V")

        let only15 = await store.days(on: "V", from: midnight, to: midnight + day)
        XCTAssertEqual(only15.map(\.day), ["2027-01-15"])
        XCTAssertEqual(only15.first?.difference, 1)
        // The time of day does not matter, only the local day.
        let late = await store.days(on: "V", from: midnight + 20 * hour, to: midnight + day + 20 * hour)
        XCTAssertEqual(late, only15)
        let both = await store.days(on: "V", from: midnight, to: midnight + 2 * day)
        XCTAssertEqual(both.map(\.day), ["2027-01-15", "2027-01-16"])
        let sameDay = await store.days(on: "V", from: midnight, to: midnight + hour)
        XCTAssertEqual(sameDay, [])
        let reversed = await store.days(on: "V", from: midnight + 2 * day, to: midnight)
        XCTAssertEqual(reversed, [])
    }

    func testDaysLeavesGapsAndTellsSingleSampleFromZeroChange() async throws {
        let store = open()
        let start = clock.now
        try await store.add(sample(100), on: "V")                       // single measurement
        clock.advance(3 * day)
        try await store.add(sample(100), on: "V")
        clock.advance(60)
        try await store.add(sample(100), on: "V")                       // measured, no change

        let days = await store.days(on: "V", from: start, to: start + 7 * day)
        XCTAssertEqual(days.map(\.day), ["2027-01-15", "2027-01-18"])
        XCTAssertEqual(days.map(\.difference), [nil, 0])
    }

    func testMeasuresRealVolume() async throws {
        guard let (_, sample) = VolumeSample.measure(at: FileManager.default.temporaryDirectory) else {
            throw XCTSkip("Birimin kalıcı kimliği yok")
        }
        XCTAssertGreaterThan(sample.capacity, 0)
        XCTAssertLessThanOrEqual(sample.available, sample.availableForImportantUsage)
        XCTAssertNil(VolumeSample.measure(at: folder.appending(path: "yok")))
    }

    // MARK: Retention

    func testOldSummariesAreRemovedAndPeriodCanChange() async throws {
        let store = open()
        let old = try await store.begin([], volumes: [])
        try await store.finish(old.id)
        try await store.add(sample(1), on: "V")
        clock.advance(89 * day)
        let recent = try await store.begin([], volumes: [])
        try await store.finish(recent.id)
        var kept = await store.runs()
        XCTAssertEqual(kept.count, 2)

        clock.advance(2 * day)
        kept = await open().runs()
        XCTAssertEqual(kept.map(\.id), [recent.id])
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("2027-01-15"))

        clock.keep(days: 1)
        try await store.applyRetention()
        kept = await store.runs()
        XCTAssertEqual(kept, [])
    }

    func testRetentionSettingFallsBackToNinetyDays() throws {
        let suite = "ArinTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(HistoryRetention.days(defaults), 90)
        defaults.set(-5, forKey: HistoryRetention.key)
        XCTAssertEqual(HistoryRetention.days(defaults), 90)
        defaults.set(30, forKey: HistoryRetention.key)
        XCTAssertEqual(HistoryRetention.days(defaults), 30)
    }

    // MARK: File problems

    func testDamagedFileIsSetAsideAndDeletedWithHistory() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let damaged = Data("{\"schemaVersion\":1,\"runs\":[{".utf8)
        try damaged.write(to: file)
        let store = open()
        let issue = await store.issue()
        XCTAssertEqual(issue, .damaged)
        let aside = try XCTUnwrap(names().first { $0.hasPrefix("summary.corrupt-") })
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: aside)), damaged)

        _ = try await store.begin([], volumes: [])                      // still usable
        XCTAssertEqual(try names().count, 2)
        try Data("x".utf8).write(to: folder.appending(path: "baska.txt"))
        try await store.deleteAll()
        XCTAssertEqual(try names(), ["baska.txt"])
        let runs = await store.runs()
        let cleared = await store.issue()
        XCTAssertEqual(runs, [])
        XCTAssertNil(cleared)
    }

    func testNewerFileIsLeftAlone() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let newer = Data("{\"schemaVersion\":99,\"other\":true}".utf8)
        try newer.write(to: file)
        let store = open()
        await assertThrows(.unavailable(.newerVersion)) { _ = try await store.begin([], volumes: []) }
        let reading = sample(1)
        await assertThrows(.unavailable(.newerVersion)) { try await store.add(reading, on: "V") }
        XCTAssertEqual(try Data(contentsOf: file), newer)
    }

    func testUnreadableFileIsLeftAlone() async throws {
        // A folder in place of the file cannot be read as data.
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        let store = open()
        await assertThrows(.unavailable(.unreadable)) { _ = try await store.begin([], volumes: []) }
        XCTAssertEqual(try names(), ["summary.json"])
    }

    func testFailedSaveChangesNothing() async throws {
        let store = open()
        let run = try await store.begin([item("a.dmg", 1)], volumes: [])
        let path = folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path) }
        do {
            try await store.finish(run.id)
            XCTFail("Kayıt başarısız olmalıydı")
        } catch {}
        let runs = await store.runs()
        XCTAssertEqual(runs, [run])
    }

    func testDeletingEmptyHistoryIsFine() async throws {
        try await open().deleteAll()
    }

    /// G93. The summary is already gone when another file cannot be deleted. The next
    /// measurement must not write the old history back from memory.
    func testHistoryStaysDeletedWhenDeletingStopsHalfway() async throws {
        let store = open()
        let old = try await store.begin([item("a.dmg", 10)], volumes: ["V"])
        try await store.finish(old.id)
        try await store.add(sample(100), on: "V")
        let locked = try lockedFileAfterSummary()
        defer { chflags(locked.path(percentEncoded: false), 0) }

        do {
            try await store.deleteAll()
            XCTFail("Silme eksik kaldığını bildirmeliydi")
        } catch {}
        let inMemory = await store.runs()
        XCTAssertEqual(inMemory, [], "Silinen geçmiş bellekte kaldı")
        clock.advance(HistoryStore.sampleInterval)
        _ = try? await store.add(sample(70), on: "V")
        if let saved = try? String(contentsOf: file, encoding: .utf8) {
            XCTAssertFalse(saved.contains(old.id.uuidString), "Silinen geçmiş diske geri yazıldı")
        }
        XCTAssertEqual(chflags(locked.path(percentEncoded: false), 0), 0)
        let reopened = await open().runs()
        XCTAssertEqual(reopened, [], "Silinen geçmiş yeniden açılınca geri geldi")
    }

    /// A damaged summary that cannot be deleted and that the folder lists after the
    /// real one. The order depends on the name, so names are tried until it fits.
    private func lockedFileAfterSummary() throws -> URL {
        for _ in 0..<200 {
            let url = folder.appending(path: "summary.corrupt-\(UUID().uuidString).json")
            try Data("x".utf8).write(to: url)
            let listed = try names()
            if let summary = listed.firstIndex(of: "summary.json"),
               let aside = listed.firstIndex(of: url.lastPathComponent), summary < aside {
                XCTAssertEqual(chflags(url.path(percentEncoded: false), UInt32(UF_IMMUTABLE)), 0)
                return url
            }
            try FileManager.default.removeItem(at: url)
        }
        throw XCTSkip("Klasör sırası uygun bir ad vermedi")
    }

    // MARK: Concurrency

    func testParallelWritesAreAllKept() async throws {
        let store = open()
        let run = try await store.begin((0..<50).map { item("\($0).dmg", 1) }, volumes: [])
        try await withThrowingTaskGroup(of: Void.self) { group in
            for item in run.items {
                group.addTask { try await store.record(.movedToTrash, for: item.id, in: run.id) }
            }
            try await group.waitForAll()
        }
        try await store.finish(run.id)
        let saved = await open().runs()
        XCTAssertEqual(saved.first?.moved.count, 50)
    }

    func testChangesAreAnnounced() async throws {
        let store = open()
        var changes = await store.changes().makeAsyncIterator()
        try await store.add(sample(1), on: "V")
        let change: Void? = await changes.next()
        XCTAssertNotNil(change)
        // A repeated measurement that is not written to disk yet is announced as well.
        clock.advance(60)
        try await store.add(sample(2), on: "V")
        let repeated: Void? = await changes.next()
        XCTAssertNotNil(repeated)
        let days = await store.days(on: "V", from: clock.now, to: clock.now + day)
        XCTAssertEqual(days.first?.difference, 1)
    }

    /// These codes are on users' disks.
    func testStoredCodesAreStable() {
        XCTAssertEqual(ScanCategory.allCases.map(\.rawValue), ["cache", "installer", "developer", "largeFile", "other"])
        XCTAssertEqual([ScanRisk.low, .review, .protected].map(\.rawValue), ["low", "review", "protected"])
        XCTAssertEqual([ScanReason.regenerableCache, .installerImage, .buildOutput, .dependencyFolder, .largeFile,
                        .sourceCode, .versionControl, .mailArchive, .virtualMachine, .containerData, .userProtected,
                        .unknown].map(\.rawValue),
                       ["regenerableCache", "installerImage", "buildOutput", "dependencyFolder", "largeFile",
                        "sourceCode", "versionControl", "mailArchive", "virtualMachine", "containerData",
                        "userProtected", "unknown"])
        XCTAssertEqual([HistoryStatus.Kind.pending, .movedToTrash, .skipped, .failed, .unknown].map(\.rawValue),
                       ["pending", "movedToTrash", "skipped", "failed", "unknown"])
        XCTAssertEqual([HistoryRun.State.running, .completed, .stopped, .interrupted].map(\.rawValue),
                       ["running", "completed", "stopped", "interrupted"])
    }

    private func assertThrows(_ expected: HistoryError, _ body: () async throws -> Void,
                              line: UInt = #line) async {
        do {
            try await body()
            XCTFail("Hata bekleniyordu", line: line)
        } catch {
            XCTAssertEqual(error as? HistoryError, expected, line: line)
        }
    }
}
