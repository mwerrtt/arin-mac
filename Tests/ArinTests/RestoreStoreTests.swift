import CryptoKit
import XCTest
@testable import Arin

/// The encrypted restore store with a fake key, synthetic tickets and a temporary folder.
/// The numbers (G48 …) are the scenarios in docs/architecture/restore-store.md. No Trash,
/// Keychain or bookmark is used.
final class RestoreStoreTests: XCTestCase {
    /// Lives in the test target only.
    private final class FakeKeys: RestoreKeyProvider, @unchecked Sendable {
        private struct Refused: Error {}
        private let lock = NSLock()
        private var key: RestoreKey?
        private var refuses = false
        private var keepsKey = false
        private var creations = 0

        var current: RestoreKey? { lock.withLock { key } }
        var created: Int { lock.withLock { creations } }
        func refuse(_ value: Bool) { lock.withLock { refuses = value } }
        func keepKey(_ value: Bool) { lock.withLock { keepsKey = value } }
        func replace(with new: RestoreKey?) { lock.withLock { key = new } }

        func load() throws -> RestoreKey? {
            try lock.withLock {
                if refuses { throw Refused() }
                return key
            }
        }

        func create() throws -> RestoreKey {
            try lock.withLock {
                if refuses { throw Refused() }
                if let key { return key }
                creations += 1
                let new = RestoreKey(id: UUID(), key: SymmetricKey(size: .bits256))
                key = new
                return new
            }
        }

        func delete() throws {
            try lock.withLock {
                if refuses || keepsKey { throw Refused() }
                key = nil
            }
        }
    }

    /// Lets chosen file steps fail, or everything from one step on, as in a crash.
    private final class Faults: @unchecked Sendable {
        private struct Injected: Error {}
        private let lock = NSLock()
        private var failing: Set<DurableFiles.Step> = []
        private var remaining: Int?
        private var crashStep: DurableFiles.Step?
        private var crashed = false
        private var hook: (@Sendable (DurableFiles.Step) -> Void)?

        var hasCrashed: Bool { lock.withLock { crashed } }
        func fail(_ steps: Set<DurableFiles.Step>) { lock.withLock { failing = steps } }
        func crash(at step: DurableFiles.Step) { lock.withLock { crashStep = step } }
        func crash(after steps: Int) { lock.withLock { remaining = steps } }
        func onStep(_ body: (@Sendable (DurableFiles.Step) -> Void)?) { lock.withLock { hook = body } }

        var files: DurableFiles {
            DurableFiles { [self] step in
                lock.withLock { hook }?(step)
                try lock.withLock {
                    if let left = remaining {
                        if left == 0 { crashed = true } else { remaining = left - 1 }
                    }
                    if crashStep == step { crashed = true }
                    if crashed || failing.contains(step) { throw Injected() }
                }
            }
        }
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var base: URL!
    private var keys: FakeKeys!

    override func setUp() {
        base = FileManager.default.temporaryDirectory.appending(path: "ArinRestoreTests-\(UUID().uuidString)",
                                                                directoryHint: .isDirectory)
        keys = FakeKeys()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private var folder: URL { base.appending(path: "History", directoryHint: .isDirectory) }
    private var restore: URL { folder.appending(path: "Restore", directoryHint: .isDirectory) }
    private var aside: URL { restore.appending(path: "damaged", directoryHint: .isDirectory) }
    private var summary: URL { folder.appending(path: "summary.json") }
    private var marker: URL { folder.appending(path: "deleting") }

    /// A new store on the same folder stands for a relaunch.
    private func open(_ faults: Faults = Faults()) -> HistoryStore {
        let start = start
        return HistoryStore(folder: folder, retentionDays: { 90 }, now: { start }, keys: keys, files: faults.files)
    }

    private func ticket(run: UUID = UUID(), at seconds: TimeInterval = 0) -> RestoreTicket {
        RestoreTicket(runID: run, itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: "V", inode: 42),
                      original: "/Users/ornek/Downloads/Gizli.dmg", folderBookmark: Data("yer-imi".utf8), at: start + seconds)
    }

    private func moved(_ ticket: RestoreTicket) -> RestoreTicket {
        var ticket = ticket
        ticket.found(in: .init(path: "/Users/ornek/.Trash/Gizli.dmg", movedAt: start, fingerprint: "f1"), at: start)
        return ticket
    }

    private func item() -> ScanItem {
        ScanItem(id: .init("16777234:1"), location: URL(filePath: "/Users/ornek/Downloads/Gizli.dmg"), parentID: nil,
                 category: .installer, logicalSize: 10, allocatedSize: 20, modified: nil, risk: .review, reason: .installerImage)
    }

    private func sample(_ available: Int64 = 100) -> VolumeSample {
        VolumeSample(takenAt: start, available: available, availableForImportantUsage: available, capacity: 1_000)
    }

    private func url(_ ticket: RestoreTicket) -> URL { restore.appending(path: "\(ticket.id.uuidString).ticket") }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    private func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).sorted()
    }

    /// Every file below the history folder with its contents.
    private func contents() throws -> [String: Data] {
        var result: [String: Data] = [:]
        for path in FileManager.default.subpaths(atPath: folder.path(percentEncoded: false)) ?? [] {
            let url = folder.appending(path: path)
            if DurableFiles().isRegularFile(url) { result[path] = try Data(contentsOf: url) }
        }
        return result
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

    // MARK: Saving

    func testTicketsSurviveRelaunchInFilesOfTheirOwn() async throws {
        let store = open()
        let first = ticket(), second = moved(ticket(at: 1))
        try await store.save(first)
        try await store.save(second)
        try await store.save(moved(first))
        XCTAssertEqual(names(restore), [url(first), url(second)].map(\.lastPathComponent).sorted())

        let reopened = open()
        let saved = await reopened.restoreTickets()
        XCTAssertEqual(saved, [moved(first), second])
        try await reopened.removeRestoreTicket(first.id)
        try await reopened.removeRestoreTicket(UUID())
        let left = await open().restoreTickets()
        XCTAssertEqual(left, [second])
        XCTAssertEqual(names(restore), [url(second).lastPathComponent])
    }

    func testFilesArePrivateToTheUser() async throws {
        let ticket = ticket()
        let store = open()
        _ = try await store.begin([item()], volumes: [])
        try await store.save(ticket)
        for (url, mode) in [(folder, 0o700), (restore, 0o700), (url(ticket), 0o600), (summary, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
            XCTAssertEqual(attributes[.posixPermissions] as? Int, mode, url.lastPathComponent)
        }
    }

    func testKeyIsMadeOnceWithTheFirstTicket() async throws {
        let store = open()
        let fresh = await store.status()
        XCTAssertEqual(fresh.state, .ready)
        XCTAssertTrue(fresh.allowsMoves)
        XCTAssertNil(fresh.isExcludedFromBackup)
        _ = try await store.begin([item()], volumes: [])
        XCTAssertEqual(keys.created, 0)
        try await store.save(ticket())
        try await store.save(ticket())
        try await open().save(ticket())
        XCTAssertEqual(keys.created, 1)
    }

    func testSameTicketNeverLooksTheSame() async throws {
        let store = open()
        let ticket = ticket()
        try await store.save(ticket)
        let before = try Data(contentsOf: url(ticket))
        try await store.save(ticket)
        XCTAssertNotEqual(try Data(contentsOf: url(ticket)), before)
    }

    /// G67
    func testNothingRevealsAPath() async throws {
        let store = open()
        let run = try await store.begin([item()], volumes: ["V"])
        let ticket = moved(ticket(run: run.id))
        try await store.save(ticket)
        try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)
        let files = try contents()
        XCTAssertEqual(files.count, 2)
        for (name, data) in files {
            for word in ["Gizli", "ornek", "Downloads", ".Trash", "yer-imi", ticket.itemID.uuidString] {
                XCTAssertNil(data.range(of: Data(word.utf8)), "\(name): \(word)")
            }
        }

        let key = try XCTUnwrap(keys.current)
        XCTAssertEqual("\(key)" + String(reflecting: key), "RestoreKeyRestoreKey")
        var dumped = ""
        dump(key, to: &dumped)
        XCTAssertFalse(dumped.contains("SymmetricKey"))
        let folder = folder.path(percentEncoded: false)
        XCTAssertEqual(chmod(restore.path(percentEncoded: false), 0o500), 0)
        defer { chmod(restore.path(percentEncoded: false), 0o700) }
        do {
            try await store.save(ticket)
            XCTFail("Kayıt başarısız olmalıydı")
        } catch {
            for text in ["\(error)", error.localizedDescription, String(reflecting: error)] {
                XCTAssertFalse(text.contains(folder) || text.contains("ornek"), text)
            }
        }
    }

    // MARK: Interrupted and uncertain writes

    /// G48
    func testInterruptedWriteLeavesOneCompleteVersion() async throws {
        let expected: [(DurableFiles.Step, HistoryError)] = [
            (.create, .notSaved), (.write, .notSaved), (.syncFile, .notSaved), (.rename, .uncertain), (.syncFolder, .uncertain)]
        for (step, error) in expected {
            let pending = ticket(), faults = Faults()
            let store = open(faults)
            try await store.save(pending)
            faults.crash(at: step)
            await assertThrows(error, "\(step)") { try await store.save(moved(pending)) }
            XCTAssertTrue(faults.hasCrashed)
            let reopened = open()
            let saved = await reopened.restoreTickets().filter { $0.id == pending.id }
            XCTAssertEqual(saved, [step == .syncFolder ? moved(pending) : pending], "\(step)")
            let status = await reopened.status()
            XCTAssertEqual([status.damagedTickets, status.unopenedTickets], [0, 0], "\(step)")
            XCTAssertFalse(names(restore).contains(where: DurableFiles.isTemporary), "\(step): yarım dosya kaldı")
        }
    }

    /// G78, G80
    func testUncertainTicketStopsNewMovesUntilItIsWrittenAgain() async throws {
        let faults = Faults()
        let store = open(faults)
        let other = ticket(at: 1), pending = ticket()
        try await store.save(other)
        faults.fail([.syncFolder])
        await assertThrows(.uncertain) { try await store.save(pending) }
        var status = await store.status()
        XCTAssertEqual(status.state, .writeUncertain)
        XCTAssertFalse(status.allowsMoves)

        faults.fail([])
        await assertThrows(.restoreUnavailable(.writeUncertain)) { try await store.save(ticket()) }
        await assertThrows(.uncertain) { try await store.removeRestoreTicket(pending.id) }
        XCTAssertTrue(exists(url(pending)), "Belirsiz kayıt silindi")
        // What happened to a known item may still be recorded, but proves nothing for the other.
        try await store.save(moved(other))
        status = await store.status()
        XCTAssertEqual(status.state, .writeUncertain)

        // Each of the four steps has to succeed.
        for step in [DurableFiles.Step.create, .write, .syncFile, .rename, .syncFolder] {
            faults.fail([step])
            status = await store.retry()
            XCTAssertEqual(status.state, .writeUncertain, "\(step)")
        }
        faults.fail([])
        let before = try Data(contentsOf: url(pending))
        status = await store.retry()
        XCTAssertEqual(status.state, .ready)
        XCTAssertNotEqual(try Data(contentsOf: url(pending)), before, "Kayıt baştan yazılmadı")
        try await store.save(ticket())
        try await store.removeRestoreTicket(pending.id)
    }

    /// G79. Whichever version survives, the ticket is there after a relaunch.
    func testUncertainOutcomeKeepsATicketEitherWay() async throws {
        for step in [DurableFiles.Step.rename, .syncFolder] {
            let faults = Faults(), pending = ticket()
            let store = open(faults)
            try await store.save(pending)
            faults.fail([step])
            await assertThrows(.uncertain) { try await store.save(moved(pending)) }
            let known = await store.restoreTickets().first { $0.id == pending.id }
            XCTAssertEqual(known?.state, .inTrash)
            await assertThrows(.restoreUnavailable(.writeUncertain)) { try await store.save(ticket()) }
            let saved = await open().restoreTickets().first { $0.id == pending.id }
            XCTAssertTrue(saved == pending || saved == moved(pending), "\(step)")
        }
    }

    func testFailedWriteKeepsTheOldTicketAndStopsNewOnes() async throws {
        let faults = Faults()
        let store = open(faults)
        let pending = ticket()
        try await store.save(pending)
        let before = try contents()
        faults.fail([.write])
        await assertThrows(.notSaved) { try await store.save(moved(pending)) }
        XCTAssertEqual(try contents(), before)
        var status = await store.status()
        XCTAssertEqual(status.state, .storageFailed)
        await assertThrows(.restoreUnavailable(.storageFailed)) { try await store.save(ticket()) }
        status = await store.retry()
        XCTAssertEqual(status.state, .storageFailed)
        faults.fail([])
        status = await store.retry()
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(try contents(), before)
        try await store.save(moved(pending))
    }

    func testUncertainRemovalIsReported() async throws {
        let faults = Faults()
        let store = open(faults)
        let pending = ticket()
        try await store.save(pending)
        faults.fail([.remove])
        await assertThrows(.notSaved) { try await store.removeRestoreTicket(pending.id) }
        let kept = await store.restoreTickets()
        XCTAssertEqual(kept, [pending])
        faults.fail([.syncFolder])
        await assertThrows(.uncertain) { try await store.removeRestoreTicket(pending.id) }
        var status = await store.status()
        XCTAssertEqual(status.state, .writeUncertain)
        faults.fail([])
        status = await store.retry()
        XCTAssertEqual(status.state, .ready)
    }

    /// A summary counts as saved only when it is permanent: no cleanup starts without it.
    func testCleanupDoesNotStartWithoutAPermanentSummary() async throws {
        let faults = Faults()
        let store = open(faults)
        let first = try await store.begin([], volumes: [])
        for (step, error) in [(DurableFiles.Step.syncFile, HistoryError.notSaved), (.syncFolder, .uncertain)] {
            faults.fail([step])
            await assertThrows(error) { _ = try await store.begin([item()], volumes: []) }
            let runs = await store.runs()
            XCTAssertEqual(runs, [first])
        }
        faults.fail([])
        try await store.finish(first.id)
        let runs = await open().runs()
        XCTAssertEqual(runs.map(\.id), [first.id], "Başlamamış temizlik geçmişte kaldı")
    }

    // MARK: Damaged and foreign tickets

    /// G57. One changed bit, anywhere in the file.
    func testDamagedTicketDoesNotAffectOthers() async throws {
        let healthy = ticket()
        try await open().save(healthy)
        let store = open()
        var cases: [(RestoreTicket, Data, isDamaged: Bool)] = []
        // Signature, start and end of the nonce, middle, last byte of the tag. The key
        // number and the version cannot be told from another key or a newer Arın.
        for position in [0, 24, 35, 120, -1] {
            let ticket = ticket()
            try await store.save(ticket)
            var data = try Data(contentsOf: url(ticket))
            data[position < 0 ? data.count + position : position] ^= 1
            cases.append((ticket, data, true))
        }
        for data in [Data(), Data("ArinTkt".utf8), Data("ArinTkt\u{1}".utf8)] { cases.append((ticket(), data, true)) }
        let foreign = ticket()
        try await store.save(foreign)
        var data = try Data(contentsOf: url(foreign))
        data[10] ^= 1
        cases.append((foreign, data, false))
        for (ticket, data, _) in cases { try data.write(to: url(ticket)) }

        let reopened = open()
        let saved = await reopened.restoreTickets()
        XCTAssertEqual(saved, [healthy])
        let status = await reopened.status()
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(status.damagedTickets, cases.count - 1)
        XCTAssertEqual(status.unopenedTickets, 1)
        for (ticket, data, isDamaged) in cases {
            let place = isDamaged ? aside.appending(path: url(ticket).lastPathComponent) : url(ticket)
            XCTAssertEqual(try Data(contentsOf: place), data, "Bozuk kayıt olduğu gibi saklanmadı")
        }
        try await reopened.save(ticket())
        let again = await open().status()
        XCTAssertEqual(again.damagedTickets, cases.count - 1)
    }

    /// G58
    func testSwappedFilesDoNotOpen() async throws {
        let store = open()
        let a = ticket(), b = ticket(at: 1), c = ticket(at: 2)
        for ticket in [a, b, c] { try await store.save(ticket) }
        let (first, second) = (try Data(contentsOf: url(a)), try Data(contentsOf: url(b)))
        try second.write(to: url(a))
        try first.write(to: url(b))
        let reopened = open()
        let saved = await reopened.restoreTickets()
        XCTAssertEqual(saved, [c])
        let status = await reopened.status()
        XCTAssertEqual(status.damagedTickets, 2)
    }

    func testDamagedTicketNeverReplacesAnEarlierOne() async throws {
        let ticket = ticket()
        try await open().save(ticket)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        let earlier = aside.appending(path: url(ticket).lastPathComponent)
        try Data("önceki".utf8).write(to: earlier)
        try Data("sonraki".utf8).write(to: url(ticket))
        let status = await open().status()
        XCTAssertEqual(status.damagedTickets, 2)
        XCTAssertEqual(try Data(contentsOf: earlier), Data("önceki".utf8))
        let again = await open().status()
        XCTAssertEqual(again.damagedTickets, 2)
    }

    func testTicketFromANewerVersionIsLeftAloneAndStopsMoves() async throws {
        let own = ticket(), newer = ticket()
        let store = open()
        try await store.save(own)
        try await store.save(newer)
        var data = try Data(contentsOf: url(newer))
        data[7] = 2
        try data.write(to: url(newer))
        let before = try contents()
        let reopened = open()
        let status = await reopened.status()
        XCTAssertEqual(status.state, .newerVersion)
        XCTAssertFalse(status.state.canRetry)
        let saved = await reopened.restoreTickets()
        XCTAssertEqual(saved, [own])
        await assertThrows(.restoreUnavailable(.newerVersion)) { try await reopened.save(ticket()) }
        XCTAssertEqual(try contents(), before)
    }

    // MARK: Key

    /// G59, G98
    func testMissingKeyIsNotReplacedWhileThereAreTickets() async throws {
        let old = ticket()
        try await open().save(old)
        let key = keys.current
        keys.replace(with: nil)
        let before = try contents()
        let store = open()
        var status = await store.status()
        XCTAssertEqual(status.state, .keyMissing)
        XCTAssertEqual(status.unopenedTickets, 1)
        XCTAssertEqual(status.damagedTickets, 0)
        await assertThrows(.restoreUnavailable(.keyMissing)) { try await store.save(ticket()) }
        status = await store.retry()
        XCTAssertEqual(status.state, .keyMissing)
        XCTAssertEqual(keys.created, 1)
        XCTAssertNil(keys.current)
        XCTAssertEqual(try contents(), before)
        // Measuring does not depend on the key.
        try await store.add(sample(), on: "V")
        keys.replace(with: key)
        let saved = await open().restoreTickets()
        XCTAssertEqual(saved, [old])
    }

    func testTicketsOfAnotherKeyStayWhereTheyAre() async throws {
        let old = ticket(), new = ticket()
        try await open().save(old)
        let data = try Data(contentsOf: url(old))
        keys.replace(with: RestoreKey(id: UUID(), key: SymmetricKey(size: .bits256)))
        let store = open()
        let status = await store.status()
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(status.unopenedTickets, 1)
        try await store.save(new)
        await assertThrows(.restoreUnavailable(.ready)) { try await store.save(old) }
        XCTAssertEqual(try Data(contentsOf: url(old)), data)
    }

    /// G60, G97
    func testRefusedKeyIsNotTakenForMissing() async throws {
        let old = ticket()
        try await open().save(old)
        let before = try contents()
        keys.refuse(true)
        let store = open()
        var status = await store.status()
        XCTAssertEqual(status.state, .keyUnavailable)
        XCTAssertFalse(status.allowsMoves)
        await assertThrows(.restoreUnavailable(.keyUnavailable)) { try await store.save(ticket()) }
        XCTAssertEqual(try contents(), before)
        XCTAssertEqual(keys.created, 1)
        keys.refuse(false)
        status = await store.retry()
        XCTAssertEqual(status.state, .ready)
        let saved = await store.restoreTickets()
        XCTAssertEqual(saved, [old])
    }

    func testRefusalWhenMakingTheFirstKeySavesNothing() async throws {
        let store = open()
        let status = await store.status()
        XCTAssertEqual(status.state, .ready)
        keys.refuse(true)
        await assertThrows(.restoreUnavailable(.keyUnavailable)) { try await store.save(ticket()) }
        XCTAssertEqual(names(restore), [])
    }

    /// The app has no key provider yet: everything but real moves works.
    func testWithoutAKeyProviderOnlyMovesAreOff() async throws {
        let start = start
        let store = HistoryStore(folder: folder, now: { start })
        let status = await store.status()
        XCTAssertEqual(status.state, .keyUnavailable)
        XCTAssertFalse(status.allowsMoves)
        await assertThrows(.restoreUnavailable(.keyUnavailable)) { try await store.save(ticket()) }
        try await store.add(sample(), on: "V")
        let run = try await store.begin([item()], volumes: [])
        try await store.finish(run.id)
        try await store.deleteAll()
        XCTAssertEqual(names(folder), [])
    }

    func testUnreadableFolderIsNotTakenForEmpty() async throws {
        try await open().save(ticket())
        keys.replace(with: nil)
        XCTAssertEqual(chmod(restore.path(percentEncoded: false), 0), 0)
        defer { chmod(restore.path(percentEncoded: false), 0o700) }
        let store = open()
        let status = await store.status()
        XCTAssertEqual(status.state, .storageFailed)
        await assertThrows(.restoreUnavailable(.storageFailed)) { try await store.save(ticket()) }
        XCTAssertEqual(keys.created, 1, "Kayıtlar görülemezken yeni anahtar üretildi")
    }

    // MARK: Backup

    private func isExcluded() throws -> Bool? {
        try URL(fileURLWithPath: restore.path(percentEncoded: false), isDirectory: true)
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
    }

    /// G96
    func testTicketsStayOutOfTheBackup() async throws {
        let store = open()
        let pending = ticket()
        try await store.save(pending)
        XCTAssertEqual(try isExcluded(), true, "yazma")
        try await store.save(moved(pending))
        XCTAssertEqual(try isExcluded(), true, "değiştirme")
        try await store.removeRestoreTicket(pending.id)
        XCTAssertEqual(try isExcluded(), true, "silme")

        // The setting is lost with the folder; launching and each cleanup bring it back.
        try FileManager.default.removeItem(at: restore)
        try FileManager.default.createDirectory(at: restore, withIntermediateDirectories: false)
        XCTAssertEqual(try isExcluded(), false)
        _ = try await store.begin([], volumes: [])
        XCTAssertEqual(try isExcluded(), true, "oturum başı")
        try FileManager.default.removeItem(at: restore)
        try await store.save(ticket())
        XCTAssertEqual(try isExcluded(), true, "yeniden oluşturma")
        try FileManager.default.removeItem(at: restore)
        try FileManager.default.createDirectory(at: restore, withIntermediateDirectories: false)
        let status = await open().status()
        XCTAssertEqual(status.isExcludedFromBackup, true)
        XCTAssertEqual(try isExcluded(), true, "açılış")

        try FileManager.default.removeItem(at: restore)
        try FileManager.default.createDirectory(at: restore, withIntermediateDirectories: false)
        try await store.deleteAll()
        XCTAssertEqual(try isExcluded(), true, "geçmişi silme")
        let summaries = try URL(fileURLWithPath: folder.path(percentEncoded: false), isDirectory: true)
            .resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        XCTAssertEqual(summaries, false)
    }

    func testMissingBackupSettingIsReportedButStopsNothing() async throws {
        let faults = Faults()
        faults.fail([.excludeFromBackup])
        let store = open(faults)
        try await store.save(ticket())
        var status = await store.status()
        XCTAssertEqual(status.isExcludedFromBackup, false)
        XCTAssertTrue(status.allowsMoves)
        faults.fail([])
        try await store.save(ticket())
        status = await store.status()
        XCTAssertEqual(status.isExcludedFromBackup, true)
    }

    // MARK: Deleting

    /// A history with everything in it: summaries, a measurement, tickets and damaged files.
    private func fill() async throws -> HistoryRun {
        let store = open()
        let run = try await store.begin([item()], volumes: ["V"])
        try await store.save(moved(ticket(run: run.id)))
        try await store.finish(run.id)
        try await store.add(sample(), on: "V")
        let damaged = ticket()
        try await store.save(damaged)
        try Data("bozuk".utf8).write(to: url(damaged))
        try Data("yarım".utf8).write(to: restore.appending(path: ".\(UUID().uuidString).tmp"))
        try Data("bozuk".utf8).write(to: folder.appending(path: "summary.corrupt-\(UUID().uuidString).json"))
        return run
    }

    func testDeletingRemovesEverythingTogether() async throws {
        let run = try await fill()
        let key = try XCTUnwrap(keys.current)
        let store = open()
        let status = await store.status()
        XCTAssertEqual(status.damagedTickets, 1)
        try await store.deleteAll()
        XCTAssertEqual(try contents(), [:])
        XCTAssertNil(keys.current)
        for store in [store, open()] {
            let runs = await store.runs(), tickets = await store.restoreTickets(), today = await store.today(on: "V")
            XCTAssertEqual(runs, [])
            XCTAssertEqual(tickets, [])
            XCTAssertNil(today)
            let status = await store.status()
            XCTAssertEqual(status, HistoryStoreStatus(state: .ready, summaries: nil, remaining: [], damagedTickets: 0,
                                                      unopenedTickets: 0, isExcludedFromBackup: true))
        }
        // The new key is another one and is only made when it is needed.
        XCTAssertNil(keys.current)
        await assertThrows(.deleted) { try await store.save(ticket(run: run.id)) }
        try await store.save(ticket())
        XCTAssertNotEqual(try XCTUnwrap(keys.current).id, key.id)
    }

    /// G62, G95. Stops after every single step in turn and launches again.
    func testInterruptedDeletionIsFinishedAtLaunch() async throws {
        var steps = 0, untouched = 0, finished = 0
        while true {
            try? FileManager.default.removeItem(at: folder)
            keys.replace(with: nil)
            let run = try await fill()
            let faults = Faults()
            let store = open(faults)
            _ = await store.status()
            faults.crash(after: steps)
            do { try await store.deleteAll() } catch {}
            if !faults.hasCrashed { break }
            let started = exists(marker) || !exists(summary)

            let reopened = open()
            let runs = await reopened.runs(), tickets = await reopened.restoreTickets()
            let status = await reopened.status()
            XCTAssertEqual(status.state, .ready, "adım \(steps)")
            if started {
                finished += 1
                XCTAssertEqual(runs, [], "adım \(steps): geçmiş geri geldi")
                XCTAssertEqual(tickets, [], "adım \(steps)")
                XCTAssertNil(keys.current, "adım \(steps): anahtar kaldı")
                XCTAssertEqual(try contents(), [:], "adım \(steps)")
            } else {
                untouched += 1
                XCTAssertEqual(runs.map(\.id), [run.id], "adım \(steps): silme başlamadan veri kayboldu")
                XCTAssertEqual(tickets.count, 1, "adım \(steps)")
                XCTAssertNotNil(keys.current, "adım \(steps)")
            }
            // Either way it can be used again.
            try await reopened.add(sample(), on: "V")
            try await reopened.save(ticket())
            steps += 1
            XCTAssertLessThan(steps, 60)
        }
        XCTAssertGreaterThanOrEqual(untouched, 4)
        XCTAssertGreaterThanOrEqual(finished, 8)
    }

    func testDeletionThatCannotBeRecordedChangesNothing() async throws {
        let run = try await fill()
        for step in [DurableFiles.Step.create, .syncFile, .rename] {
            let faults = Faults()
            let store = open(faults)
            let before = await (store.runs(), store.restoreTickets(), store.status())
            let files = try contents()
            let epoch = store.currentEpoch
            faults.fail([step])
            await assertThrows(.deletionNotStarted, "\(step)") { try await store.deleteAll() }
            faults.fail([])
            XCTAssertEqual(try contents(), files, "\(step)")
            let after = await (store.runs(), store.restoreTickets(), store.status())
            XCTAssertTrue(before == after, "\(step)")
            XCTAssertNotNil(keys.current)
            // A write that was already waiting is still welcome.
            try await store.add(sample(), on: "V", epoch: epoch)
            let runs = await open().runs()
            XCTAssertEqual(runs.map(\.id), [run.id])
        }
    }

    /// The start may or may not be recorded: it must not delete later what is saved now.
    func testUncertainStartOfDeletionStopsWriting() async throws {
        _ = try await fill()
        let faults = Faults()
        let store = open(faults)
        faults.fail([.syncFolder])
        await assertThrows(.deletionIncomplete([.key, .files])) { try await store.deleteAll() }
        faults.fail([])
        await assertThrows(.deletionIncomplete([.key, .files])) { try await store.add(sample(), on: "V") }
        let status = await store.retry()
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(try contents(), [:])
        XCTAssertNil(keys.current)
    }

    /// G63
    func testKeyThatCannotBeDeletedIsReportedAndTriedAgain() async throws {
        let run = try await fill()
        keys.keepKey(true)
        let store = open()
        await assertThrows(.deletionIncomplete([.key])) { try await store.deleteAll() }
        XCTAssertEqual(try contents(), ["deleting": Data()], "Dosyalar yine de silinmeliydi")
        var status = await store.status()
        XCTAssertEqual(status.state, .deletionIncomplete)
        XCTAssertEqual(status.remaining, [.key])
        XCTAssertFalse(status.allowsMoves)
        await assertThrows(.deletionIncomplete([.key])) { _ = try await store.begin([item()], volumes: []) }
        await assertThrows(.deletionIncomplete([.key])) { try await store.save(ticket()) }
        await assertThrows(.deletionIncomplete([.key])) { try await store.finish(run.id) }

        let reopened = open()
        status = await reopened.status()
        XCTAssertEqual(status.remaining, [.key])
        let issue = await reopened.issue()
        XCTAssertEqual(issue, .unreadable)
        keys.keepKey(false)
        status = await reopened.retry()
        XCTAssertEqual(status.state, .ready)
        XCTAssertNil(keys.current)
        XCTAssertEqual(try contents(), [:])
        try await reopened.add(sample(), on: "V")
    }

    /// G64
    func testUnknownFilesAreNeitherReadNorDeleted() async throws {
        let own = ticket()
        try await open().save(own)
        try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
        let outside = base.appending(path: "disarida.txt")
        try Data("dışarıda".utf8).write(to: outside)
        let id = UUID().uuidString
        for (url, text) in [(folder.appending(path: "not.txt"), "a"), (restore.appending(path: "not.ticket"), "b"),
                            (restore.appending(path: "\(id).ticket.txt"), "c"),
                            (restore.appending(path: "\(id.lowercased()).ticket"), "d"),
                            (restore.appending(path: ".gizli.tmp"), "e"), (aside.appending(path: "not.txt"), "f")] {
            try Data(text.utf8).write(to: url)
        }
        let link = restore.appending(path: "\(UUID().uuidString).ticket")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let directory = restore.appending(path: "\(UUID().uuidString).ticket", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try Data("g".utf8).write(to: directory.appending(path: "icerik"))
        var before = try contents()

        let store = open()
        let status = await store.status()
        XCTAssertEqual([status.damagedTickets, status.unopenedTickets], [0, 0])
        XCTAssertEqual(status.state, .ready)
        XCTAssertEqual(try contents(), before)
        try await store.deleteAll()
        before["Restore/\(url(own).lastPathComponent)"] = nil
        XCTAssertEqual(try contents(), before)
        XCTAssertNoThrow(try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false)))
        XCTAssertEqual(try Data(contentsOf: outside), Data("dışarıda".utf8))
    }

    /// G94. A write that was called before the deletion and gets its turn after it.
    func testWaitingWritesOfTheOldHistoryAreRefused() async throws {
        let run = try await fill()
        let store = open()
        let open = try await store.begin([item()], volumes: [])
        let epoch = store.currentEpoch
        try await store.deleteAll()
        await assertThrows(.deleted) { try await store.add(sample(), on: "V", epoch: epoch) }
        await assertThrows(.deleted) { _ = try await store.begin([item()], volumes: [], appVersion: nil, epoch: epoch) }
        await assertThrows(.deleted) { try await store.save(ticket(), epoch: epoch) }
        // A cleanup that started before keeps reporting afterwards.
        await assertThrows(.deleted) { try await store.record(.movedToTrash, for: open.items[0].id, in: open.id) }
        await assertThrows(.deleted) { try await store.finish(open.id) }
        await assertThrows(.deleted) { try await store.save(ticket(run: open.id)) }
        await assertThrows(.deleted) { try await store.save(ticket(run: run.id)) }
        await assertThrows(.notFound) { try await store.finish(UUID()) }
        XCTAssertEqual(try contents(), [:])
        let runs = await self.open().runs()
        XCTAssertEqual(runs, [])
        let day = try await store.add(sample(70), on: "V")
        XCTAssertEqual(day.first.available, 70)
        XCTAssertNil(day.last, "Silinen ölçüm günün ilk ölçümü olarak kaldı")
    }

    /// The same with real waiting calls: they arrive while the files are being deleted.
    func testWritesDuringADeletionAreDropped() async throws {
        _ = try await fill()
        let faults = Faults()
        let store = open(faults)
        _ = await store.status()
        let deleting = expectation(description: "Silme başladı"), waiting = expectation(description: "Yazmalar bekliyor")
        waiting.expectedFulfillmentCount = 3
        let proceed = DispatchSemaphore(value: 0)
        faults.onStep { step in
            guard step == .deleteKey else { return }
            deleting.fulfill()
            proceed.wait()
        }
        let deletion = Task { try await store.deleteAll() }
        await fulfillment(of: [deleting], timeout: 10)
        let (sample, item, ticket) = (sample(), item(), ticket())
        let writes: [Task<Void, Error>] = [
            Task { waiting.fulfill(); try await store.add(sample, on: "V") },
            Task { waiting.fulfill(); _ = try await store.begin([item], volumes: []) },
            Task { waiting.fulfill(); try await store.save(ticket) }
        ]
        await fulfillment(of: [waiting], timeout: 10)
        // From the signal to the call itself.
        try await Task.sleep(for: .milliseconds(200))
        proceed.signal()
        try await deletion.value
        for write in writes { await assertThrows(.deleted) { try await write.value } }
        XCTAssertEqual(try contents(), [:])
    }

    // MARK: A second Arın

    /// G65. A lock of its own stands for another process.
    func testSecondInstanceCanNeitherReadNorWrite() async throws {
        let run = try await fill()
        let before = try contents()
        let other = Darwin.open(folder.path(percentEncoded: false), O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(other, LOCK_EX | LOCK_NB), 0)
        let store = open()
        var status = await store.status()
        XCTAssertEqual(status.state, .inUse)
        let runs = await store.runs()
        XCTAssertEqual(runs, [])
        await assertThrows(.inUse) { _ = try await store.begin([item()], volumes: []) }
        await assertThrows(.inUse) { try await store.add(sample(), on: "V") }
        await assertThrows(.inUse) { try await store.save(ticket()) }
        await assertThrows(.inUse) { try await store.deleteAll() }
        XCTAssertEqual(try contents(), before)

        close(other)                                                    // The other one quits.
        status = await store.retry()
        XCTAssertEqual(status.state, .ready)
        let saved = await store.runs()
        XCTAssertEqual(saved.map(\.id), [run.id])
        let second = Darwin.open(folder.path(percentEncoded: false), O_RDONLY | O_DIRECTORY)
        defer { close(second) }
        XCTAssertEqual(flock(second, LOCK_EX | LOCK_NB), -1, "Kilit tutulmuyor")
    }

    /// Nothing was there at launch, but another Arın has saved something since.
    func testLateFolderIsReadBeforeWriting() async throws {
        let store = open()
        let none = await store.runs()
        XCTAssertEqual(none, [])
        let run = try await fill()
        try await store.add(sample(), on: "V")
        let runs = await store.runs()
        XCTAssertEqual(runs.map(\.id), [run.id])
    }

    func testStateModelCoversEveryState() {
        XCTAssertEqual(Set(RestoreStoreState.allCases.filter(\.canRetry)),
                       [.keyUnavailable, .inUse, .writeUncertain, .storageFailed, .deletionIncomplete])
        for state in RestoreStoreState.allCases {
            for issue in [HistoryIssue?.none, .damaged, .unreadable, .newerVersion] {
                let status = HistoryStoreStatus(state: state, summaries: issue, remaining: [], damagedTickets: 0,
                                                unopenedTickets: 0, isExcludedFromBackup: nil)
                XCTAssertEqual(status.allowsMoves, state == .ready && (issue == nil || issue == .damaged))
            }
        }
    }
}
