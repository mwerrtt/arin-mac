import XCTest
@testable import Arin

/// Real folders in a temporary place, made-up disks. No personal folder, bookmark, Trash
/// or Keychain is used.
final class FolderAccessTests: XCTestCase {
    /// Folders below a mount point are on its disk; everything else is on none.
    private final class Disks: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String: String] = [:]

        func set(_ id: String?, at url: URL) { lock.withLock { ids[url.lastPathComponent] = id } }

        func volumeID(of url: URL) -> String? {
            lock.withLock { ids.first { url.pathComponents.contains($0.key) }?.value }
        }

        var connected: [MountedVolume] { lock.withLock { ids.map { MountedVolume(id: $0.value, name: $0.key, root: "/Volumes/\($0.key)") } } }
    }

    private var base: URL!
    private var disks: Disks!
    private var authorizer: FolderAuthorizer!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "ArinFolderTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let disks = Disks()
        self.disks = disks
        for (name, id) in [("Birinci", "V1"), ("Ikinci", "V2")] {
            try make(disk(name))
            disks.set(id, at: disk(name))
        }
        authorizer = FolderAuthorizer(volumes: disks, connected: { disks.connected })
    }

    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private func disk(_ name: String) -> URL { base.appending(path: name, directoryHint: .isDirectory) }
    private func make(_ url: URL) throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    /// The original folder, already recorded.
    private func original() async throws -> FolderPlace {
        let url = disk("Birinci").appending(path: "Ornek", directoryHint: .isDirectory)
        try make(url)
        let place = await authorizer.place(of: url)
        return try XCTUnwrap(place)
    }

    /// Deleted and made again, as apps do with their caches. The old one is kept around,
    /// so that the new one cannot get its number.
    private func recreate(_ place: FolderPlace) throws {
        try FileManager.default.moveItem(at: place.location, to: base.appending(path: "eski-\(UUID().uuidString)"))
        try make(place.location)
    }

    private func assertRefused(_ expected: FolderRefusal, line: UInt = #line, _ body: () async throws -> FolderPlace) async {
        do {
            _ = try await body()
            XCTFail("Klasör kabul edildi", line: line)
        } catch { XCTAssertEqual(error as? FolderRefusal, expected, line: line) }
    }

    // MARK: Comparing

    func testSameFolderNeedsNoConsent() async throws {
        let previous = try await original()
        let shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .same)
        XCTAssertFalse(shown.needsConsent || shown.isMoved)
        let folder = try await authorizer.authorize(shown)
        XCTAssertEqual(folder, previous)
    }

    func testMovedFolderIsTheSameAndItsNewPlaceIsShown() async throws {
        let previous = try await original()
        let new = disk("Birinci").appending(path: "Yeni ad", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: previous.location, to: new)
        let shown = await authorizer.compare(new, with: previous)
        XCTAssertEqual(shown.result, .same)
        XCTAssertTrue(shown.isMoved)
        XCTAssertEqual(shown.selected?.location.lastPathComponent, "Yeni ad")
        XCTAssertEqual(shown.selected?.identity, previous.identity)
    }

    func testRecreatedFolderNeedsConsent() async throws {
        let previous = try await original()
        try recreate(previous)
        let shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .recreated)
        XCTAssertTrue(shown.needsConsent)
        XCTAssertNotEqual(shown.selected?.identity, previous.identity)
        await assertRefused(.consentRequired) { try await self.authorizer.authorize(shown) }
        // Asking does not use it up.
        let folder = try await authorizer.authorize(shown, consent: true)
        XCTAssertEqual(folder, shown.selected)
    }

    /// The same number and even the same name mean nothing on another disk.
    func testOtherDiskIsNeverAccepted() async throws {
        let previous = try await original()
        disks.set("V2", at: disk("Birinci"))
        disks.set("V1", at: disk("Ikinci"))
        let shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .otherVolume)
        XCTAssertEqual(shown.selected?.identity.inode, previous.identity.inode)
        await assertRefused(.notAccepted(.otherVolume)) { try await self.authorizer.authorize(shown, consent: true) }
    }

    func testDeniedFolderIsNotCalledMissing() async throws {
        let previous = try await original()
        let path = previous.location.path(percentEncoded: false)
        XCTAssertEqual(chmod(path, 0), 0)
        defer { chmod(path, 0o700) }
        let shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .accessDenied)
        XCTAssertNil(shown.selected)
        await assertRefused(.notAccepted(.accessDenied)) { try await self.authorizer.authorize(shown, consent: true) }
    }

    func testAnotherFolderOnTheSameDiskIsNotAccepted() async throws {
        let previous = try await original()
        let other = disk("Birinci").appending(path: "Baska", directoryHint: .isDirectory)
        try make(other)
        let file = disk("Birinci").appending(path: "dosya")
        try Data("x".utf8).write(to: file)
        for url in [other, file] {
            let shown = await authorizer.compare(url, with: previous)
            XCTAssertEqual(shown.result, .otherFolder, url.lastPathComponent)
            await assertRefused(.notAccepted(.otherFolder)) { try await self.authorizer.authorize(shown, consent: true) }
        }
    }

    /// A link at the original place, or further up, leads somewhere else.
    func testLinksAreNotARecreatedFolder() async throws {
        let parent = disk("Birinci").appending(path: "Ust", directoryHint: .isDirectory)
        let folder = parent.appending(path: "Ornek", directoryHint: .isDirectory)
        try make(folder)
        let recorded = await authorizer.place(of: folder)
        let previous = try XCTUnwrap(recorded)
        let target = disk("Birinci").appending(path: "Hedef/Ornek", directoryHint: .isDirectory)
        try make(target)

        try FileManager.default.moveItem(at: folder, to: base.appending(path: "eski"))
        try FileManager.default.createSymbolicLink(atPath: parent.path(percentEncoded: false) + "Ornek",
                                                   withDestinationPath: target.path(percentEncoded: false))
        var shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .otherFolder)

        // Leading to the original folder, wherever that is now, it is that folder in its real place.
        let link = parent.appending(path: "Ornek", directoryHint: .notDirectory)
        try FileManager.default.removeItem(at: link)
        let moved = disk("Birinci").appending(path: "Tasinan", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: base.appending(path: "eski"), to: moved)
        try FileManager.default.createSymbolicLink(atPath: link.path(percentEncoded: false),
                                                   withDestinationPath: moved.path(percentEncoded: false))
        shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .same)
        XCTAssertTrue(shown.isMoved)
        XCTAssertEqual(shown.selected?.location.lastPathComponent, "Tasinan")

        try FileManager.default.moveItem(at: parent, to: base.appending(path: "eski-ust"))
        try FileManager.default.createSymbolicLink(atPath: disk("Birinci").path(percentEncoded: false) + "Ust",
                                                   withDestinationPath: target.deletingLastPathComponent().path(percentEncoded: false))
        shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .otherFolder)
        XCTAssertTrue(shown.selected?.location.path(percentEncoded: false).contains("Hedef") == true)
    }

    func testMissingFolderDependsOnItsDisk() async throws {
        let previous = try await original()
        try FileManager.default.removeItem(at: previous.location)
        var shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .missing)
        disks.set(nil, at: disk("Birinci"))
        shown = await authorizer.compare(previous.location, with: previous)
        XCTAssertEqual(shown.result, .volumeOffline)
    }

    /// No identity, a blank one, or two disks with the same one prove nothing.
    func testUnknownDiskIsNotAccepted() async throws {
        let previous = try await original()
        for id in [nil, "", " "] {
            disks.set(id, at: disk("Birinci"))
            let shown = await authorizer.compare(previous.location, with: previous)
            XCTAssertEqual(shown.result, .volumeUnidentified)
            await assertRefused(.notAccepted(.volumeUnidentified)) { try await self.authorizer.authorize(shown, consent: true) }
            let place = await authorizer.place(of: previous.location)
            XCTAssertNil(place)
        }
    }

    // MARK: Consent

    func testConsentWorksOnce() async throws {
        let previous = try await original()
        try recreate(previous)
        let shown = await authorizer.compare(previous.location, with: previous)
        _ = try await authorizer.authorize(shown, consent: true)
        await assertRefused(.expired) { try await self.authorizer.authorize(shown, consent: true) }
        // Neither does it work for the next look, or in another authorizer.
        let next = await authorizer.compare(previous.location, with: previous)
        await assertRefused(.consentRequired) { try await self.authorizer.authorize(next) }
        let disks = disks!
        let other = FolderAuthorizer(volumes: disks, connected: { disks.connected })
        await assertRefused(.expired) { try await other.authorize(next, consent: true) }
    }

    /// Whatever happens between the question and the move, consent covers the shown folder only.
    func testFolderIsCheckedAgainRightBeforeUse() async throws {
        let changes: [(String, FolderRefusal, (FolderPlace) throws -> Void)] = [
            ("yeniden oluşturuldu", .changed, { try self.recreate($0) }),
            ("silindi", .changed, { try FileManager.default.removeItem(at: $0.location) }),
            ("taşındı", .changed, { try FileManager.default.moveItem(at: $0.location, to: self.base.appending(path: "t-\(UUID().uuidString)")) }),
            ("disk değişti", .notAccepted(.otherVolume), { _ in self.disks.set("V3", at: self.disk("Birinci")) }),
            ("kimlik kayboldu", .notAccepted(.volumeUnidentified), { _ in self.disks.set(nil, at: self.disk("Birinci")) }),
            ("erişim kapandı", .notAccepted(.accessDenied), { chmod($0.location.path(percentEncoded: false), 0) })
        ]
        for recreatedFirst in [false, true] {
            for (name, expected, change) in changes {
                disks.set("V1", at: disk("Birinci"))
                let previous = try await original()
                if recreatedFirst { try recreate(previous) }
                let shown = await authorizer.compare(previous.location, with: previous)
                XCTAssertEqual(shown.result, recreatedFirst ? .recreated : .same, name)
                try change(previous)
                await assertRefused(expected) { try await self.authorizer.authorize(shown, consent: true) }
                chmod(previous.location.path(percentEncoded: false), 0o700)
                try? FileManager.default.removeItem(at: previous.location)
            }
        }
    }

    func testPrintingRevealsNoPath() async throws {
        let previous = try await original()
        let shown = await authorizer.compare(previous.location, with: previous)
        var dumped = ""
        dump(shown, to: &dumped)
        for text in [dumped, "\(shown)", String(reflecting: shown), "\(previous)"] {
            XCTAssertFalse(text.contains("Ornek") || text.contains("V1"), text)
        }
    }

    /// The real disk of this Mac, without a personal folder.
    func testRealDiskIsIdentified() async throws {
        let startup = try XCTUnwrap(StartupVolume.current())
        let place = await FolderAuthorizer().place(of: URL(filePath: "/Users"))
        XCTAssertEqual(place?.location.path(percentEncoded: false), "/Users/")
        XCTAssertEqual(place?.identity.volumeID, startup.id)
    }

    // MARK: Tickets

    private func ticket(in folder: String = "/Users/ornek/Downloads", volume: String = "V1", bookmark: Bool = true,
                        identity: FileIdentity? = nil) -> RestoreTicket {
        RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: volume, inode: 42),
                      original: folder + "/Gizli.dmg", folderBookmark: bookmark ? Data("yer-imi".utf8) : nil,
                      folderIdentity: identity, at: Date(timeIntervalSince1970: 1_800_000_000))
    }

    func testTicketKnowsItsFolderOnlyWithAnIdentity() throws {
        let identity = FileIdentity(volumeID: "V1", inode: 7)
        let place = FolderPlace(ticket(identity: identity))
        XCTAssertEqual(place?.identity, identity)
        XCTAssertEqual(place?.location.path(percentEncoded: false), "/Users/ornek/Downloads/")
        XCTAssertNil(FolderPlace(ticket()))
        XCTAssertNil(FolderPlace(ticket(identity: FileIdentity(volumeID: "V2", inode: 7))))
        // Tickets from before this field still open.
        let old = ticket()
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("folderIdentity"))
        XCTAssertEqual(try JSONDecoder().decode(RestoreTicket.self, from: data), old)
    }

    private func store(_ keys: FakeRestoreKeys, _ faults: StoreFaults = StoreFaults()) -> HistoryStore {
        HistoryStore(folder: base.appending(path: "History", directoryHint: .isDirectory), retentionDays: { 90 },
                     now: { Date(timeIntervalSince1970: 1_800_000_000) }, keys: keys, files: faults.files)
    }

    func testStoredAccessesAreListedByFolderAndRemoved() async throws {
        let keys = FakeRestoreKeys(), store = store(keys)
        let first = ticket(), second = ticket(), elsewhere = ticket(in: "/Users/ornek/Belgeler")
        let otherDisk = ticket(volume: "V2"), without = ticket(bookmark: false)
        for ticket in [first, second, elsewhere, otherDisk, without] { try await store.save(ticket) }
        let accesses = await store.storedFolderAccesses()
        XCTAssertEqual(accesses.map(\.tickets), [[elsewhere.id], [first.id, second.id], [otherDisk.id]])

        // Saved after the list was shown: not part of what the user removes.
        let late = ticket()
        try await store.save(late)
        let result = try await store.removeFolderAccesses([accesses[1]])
        XCTAssertEqual(result, FolderAccessRemoval(removed: 2, failed: 0))
        for store in [store, self.store(keys)] {
            let tickets = await store.restoreTickets()
            XCTAssertEqual(tickets.count, 6, "Geri alma kaydı kayboldu")
            XCTAssertEqual(Set(tickets.filter { $0.folderBookmark != nil }.map(\.id)), [elsewhere.id, otherDisk.id, late.id])
        }
        let again = try await store.removeFolderAccesses([accesses[1]])
        XCTAssertEqual(again, FolderAccessRemoval(removed: 0, failed: 0))
    }

    func testAccessThatCannotBeRemovedIsReported() async throws {
        let keys = FakeRestoreKeys(), faults = StoreFaults(), store = store(keys, faults)
        try await store.save(ticket())
        let accesses = await store.storedFolderAccesses()
        faults.fail([.create])
        let result = try await store.removeFolderAccesses(accesses)
        XCTAssertEqual(result, FolderAccessRemoval(removed: 0, failed: 1))
        var left = await store.storedFolderAccesses()
        XCTAssertEqual(left, accesses)
        faults.fail([])
        let retried = try await store.removeFolderAccesses(accesses)
        XCTAssertEqual(retried, FolderAccessRemoval(removed: 1, failed: 0))
        left = await store.storedFolderAccesses()
        XCTAssertTrue(left.isEmpty)
    }

    /// Without the key nobody can tell which accesses are stored. That must not look like success.
    func testUnreadableStoreIsNotEmpty() async throws {
        let keys = FakeRestoreKeys()
        try await store(keys).save(ticket())
        let accesses = await store(keys).storedFolderAccesses()
        XCTAssertEqual(accesses.count, 1)
        keys.replace(with: nil)
        do {
            _ = try await store(keys).removeFolderAccesses(accesses)
            XCTFail("Başarılı göründü")
        } catch { XCTAssertEqual(error as? HistoryError, .restoreUnavailable(.keyMissing)) }
    }
}
