import XCTest
@testable import Arin

/// Decisions on synthetic tickets. The numbers (G1 …) are the scenarios in
/// docs/architecture/restore-records.md. No Trash, Keychain or bookmark is used.
final class RestoreTicketTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400
    private var later: Date { start + 60 }

    private func pending(run: UUID = UUID(), volume: String = "V") -> RestoreTicket {
        RestoreTicket(runID: run, itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: volume, inode: 42),
                      original: "/Users/ornek/Downloads/Gizli.dmg", folderIdentity: FileIdentity(volumeID: volume, inode: 7), at: start)
    }

    private func inTrash(run: UUID = UUID(), fingerprint: String? = "f1", volume: String = "V") -> RestoreTicket {
        var ticket = pending(run: run, volume: volume)
        ticket.found(in: .init(path: "/Users/ornek/.Trash/Gizli.dmg", movedAt: start, fingerprint: fingerprint), at: start)
        return ticket
    }

    private func closed(_ state: RestoreTicket.State, at date: Date) -> RestoreTicket {
        var ticket = inTrash()
        if state == .expiredUnverified { ticket.change(to: .accessDenied, at: date) }
        ticket.change(to: state, at: date)
        return ticket
    }

    private func found(_ fingerprint: String? = "f1") -> RestoreEvidence.Trash {
        .found(path: "/Users/ornek/.Trash/Gizli.dmg", fingerprint: fingerprint)
    }

    private func look(original: RestoreEvidence.Original, trash: RestoreEvidence.Trash, volume: String = "V") -> RestoreEvidence {
        .looked(volumeID: volume, original: original, trash: trash)
    }

    private func check(_ ticket: RestoreTicket, _ original: RestoreEvidence.Original, _ trash: RestoreEvidence.Trash)
        -> (state: RestoreTicket.State?, offer: RestoreOffer?) {
        let evidence = look(original: original, trash: trash)
        guard case let .keep(updated) = RestoreCheck.update(ticket, with: evidence, at: later) else { return (nil, nil) }
        return (updated.state, RestoreCheck.offer(for: updated, with: evidence))
    }

    // MARK: Launch after a crash

    func testCrashBeforeTheMoveDiscardsTheTicket() {                       // G1
        XCTAssertNil(check(pending(), .sameItem, .absent).state)
        XCTAssertNil(check(pending(), .sameItem, .accessDenied).state)
    }

    func testCrashAfterTheMoveCompletesTheTicket() throws {                 // G2
        let evidence = look(original: .free, trash: .found(path: "/Users/ornek/.Trash/Gizli 2.dmg", fingerprint: "f9"))
        guard case let .keep(ticket) = RestoreCheck.update(pending(), with: evidence, at: later) else { return XCTFail() }
        XCTAssertEqual(ticket.state, .inTrash)
        XCTAssertEqual(ticket.trashed?.path, "/Users/ornek/.Trash/Gizli 2.dmg")
        XCTAssertEqual(ticket.trashed?.fingerprint, "f9")
        XCTAssertEqual(ticket.trashed?.movedAt, start)
        XCTAssertEqual(RestoreCheck.offer(for: ticket, with: evidence), .restore(changed: false, conflict: false))
    }

    func testCrashWithoutTrashAccessStaysOpen() {                           // G3
        let result = check(pending(), .free, .accessDenied)
        XCTAssertEqual(result.state, .accessDenied)
        XCTAssertEqual(result.offer, .finder)
    }

    func testCrashAndItemGoneEverywhere() {                                 // G4
        XCTAssertEqual(check(pending(), .free, .absent).state, .notInTrash)
        XCTAssertEqual(check(pending(), .folderMissing, .absent).state, .notInTrash)
    }

    // MARK: Later checks

    func testUnchangedItemCanBeRestored() {                                 // G5
        XCTAssertEqual(check(inTrash(), .free, found()).offer, .restore(changed: false, conflict: false))
    }

    func testChangeInTheTrashIsReported() {                                 // G6
        XCTAssertEqual(check(inTrash(), .free, found("f2")).offer, .restore(changed: true, conflict: false))
        XCTAssertEqual(check(inTrash(), .free, found(nil)).offer, .restore(changed: nil, conflict: false))
        XCTAssertEqual(check(inTrash(fingerprint: nil), .free, found()).offer, .restore(changed: nil, conflict: false))
    }

    func testChangeIsStillReportedAtTheNextCheck() {                        // G6
        let evidence = look(original: .free, trash: found("f2"))
        var ticket = inTrash()
        for _ in 0..<2 {
            guard case let .keep(updated) = RestoreCheck.update(ticket, with: evidence, at: later) else { return XCTFail() }
            ticket = updated
            XCTAssertEqual(RestoreCheck.offer(for: ticket, with: evidence), .restore(changed: true, conflict: false))
        }
    }

    func testTakenPlaceIsAConflict() {                                      // G7
        XCTAssertEqual(check(inTrash(), .otherItem, found()).offer, .restore(changed: false, conflict: true))
    }

    func testMissingFolderOffersNothingButKeepsTheTicket() {                // G8
        let result = check(inTrash(), .folderMissing, found())
        XCTAssertEqual(result.state, .inTrash)
        XCTAssertEqual(result.offer, .unavailable(.folderMissing))
    }

    func testEmptiedTrashClosesTheTicket() {                                // G9
        for original in [RestoreEvidence.Original.free, .otherItem, .folderMissing] {
            let result = check(inTrash(), original, .absent)
            XCTAssertEqual(result.state, .notInTrash)
            XCTAssertEqual(result.offer, .unavailable(.closed))
        }
    }

    func testPutBackInFinderIsRecognised() {                                // G10
        XCTAssertEqual(check(inTrash(), .sameItem, .absent).state, .restored)
        XCTAssertEqual(check(inTrash(), .sameItem, .accessDenied).state, .restored)
    }

    func testNoAccessNeverMeansGone() {                                     // G11
        XCTAssertEqual(check(inTrash(), .free, .accessDenied).state, .accessDenied)
        XCTAssertEqual(check(inTrash(), .free, .accessDenied).offer, .finder)
        XCTAssertEqual(check(inTrash(), .accessDenied, .absent).state, .accessDenied)
        XCTAssertEqual(check(inTrash(), .accessDenied, found()).offer, .finder)
    }

    func testRecoversWhenAccessReturns() {                           // G12
        var ticket = inTrash()
        ticket.change(to: .accessDenied, at: start)
        XCTAssertEqual(check(ticket, .free, found()).offer, .restore(changed: false, conflict: false))
    }

    // MARK: Lasting loss of access

    private lazy var blocked = look(original: .free, trash: .accessDenied)

    private struct UnexpectedDiscard: Error {}

    private static func startup(_ id: String) -> StartupVolume? {
        .verified(system: .init(mountPoint: "/", id: id, isRoot: true, ownID: "system"),
                  data: .init(mountPoint: "/System/Volumes/Data", id: id, isRoot: true, ownID: id))
    }

    /// Checks one ticket on the given days after `start`.
    private func check(_ ticket: RestoreTicket, on days: [(Double, RestoreEvidence)], limit: Int?,
                       startup: StartupVolume? = RestoreTicketTests.startup("V")) throws -> RestoreTicket {
        try days.reduce(ticket) { ticket, step in
            guard case let .keep(updated) = RestoreCheck.update(ticket, with: step.1, at: start + step.0 * day,
                                                                startup: startup, unverifiedDays: limit) else {
                throw UnexpectedDiscard()
            }
            return updated
        }
    }

    func testLostAccessExpiresCountedFromTheFirstFailure() throws {         // G26
        for ticket in [inTrash(), pending()] {
            let open = try check(ticket, on: [(0, blocked), (50, blocked), (89.9, blocked)], limit: 90)
            XCTAssertEqual(open.state, .accessDenied)
            XCTAssertEqual(open.accessDeniedSince, start, "Başarısız denetim süreyi sıfırlamamalı")
            XCTAssertNil(open.closedAt)
            let expired = try check(open, on: [(90, blocked)], limit: 90)
            XCTAssertEqual(expired.state, .expiredUnverified)
            XCTAssertEqual(expired.closedAt, start + 90 * day)
            XCTAssertEqual(RestoreCheck.offer(for: expired, with: blocked), .unavailable(.expiredUnverified))
        }
    }

    func testRegainedAccessRestartsThePeriod() throws {                     // G27
        let seen = look(original: .free, trash: found())
        let back = try check(inTrash(), on: [(0, blocked), (80, seen)], limit: 90)
        XCTAssertEqual(back.state, .inTrash)
        XCTAssertNil(back.accessDeniedSince)
        let again = try check(back, on: [(85, blocked), (174, blocked)], limit: 90)
        XCTAssertEqual(again.state, .accessDenied)
        XCTAssertEqual(again.accessDeniedSince, start + 85 * day)
        XCTAssertEqual(try check(again, on: [(175, blocked)], limit: 90).state, .expiredUnverified)
    }

    /// The app was not opened for a long time: what the disk shows now decides.
    func testLateCheckPrefersWhatItFinds() throws {                         // G28
        let lost = try check(inTrash(), on: [(0, blocked)], limit: 90)
        let results: [(RestoreEvidence, RestoreTicket.State)] = [
            (look(original: .free, trash: found()), .inTrash),
            (look(original: .sameItem, trash: .accessDenied), .restored),
            (look(original: .free, trash: .absent), .notInTrash)
        ]
        for (evidence, state) in results {
            XCTAssertEqual(try check(lost, on: [(400, evidence)], limit: 90).state, state)
        }
    }

    func testExpiryIsOffUntilTheTestAccountResult() throws {                // G29
        XCTAssertNil(RestoreRetention.unverifiedDays)
        XCTAssertEqual(RestoreRetention.agreedUnverifiedDays, 90)
        var ticket = inTrash()
        for days in [0.0, 1000] {
            guard case let .keep(updated) = RestoreCheck.update(ticket, with: blocked, at: start + days * day,
                                                                startup: Self.startup("V")) else { return XCTFail() }
            ticket = updated
        }
        XCTAssertEqual(ticket.state, .accessDenied)
    }

    func testOnlyRefusedAccessCanExpire() {
        var ticket = inTrash()
        XCTAssertFalse(ticket.change(to: .expiredUnverified, at: later))
        XCTAssertEqual(ticket.state, .inTrash)
        XCTAssertFalse(RestoreRetention.isExpired(ticket, days: 1, startup: Self.startup("V"), now: start + 1000 * day))
    }

    /// The startup disk is another one, or could not be verified.
    func testOnlyTheVerifiedStartupDiskExpires() throws {                   // G38, G39
        for startup in [Self.startup("W"), nil] {
            let refused = try check(inTrash(), on: [(0, blocked), (90, blocked), (1000, blocked)], limit: 90, startup: startup)
            XCTAssertEqual(refused.state, .accessDenied)
            XCTAssertNil(refused.closedAt)
            XCTAssertEqual(RestoreCheck.offer(for: refused, with: blocked), .finder)
            XCTAssertEqual(RestoreRetention.kept([refused], days: 30, now: start + 1000 * day), [refused])
        }
        XCTAssertEqual(try check(inTrash(), on: [(0, blocked), (90, blocked)], limit: 90).state, .expiredUnverified)
    }

    func testOtherDisksStillCloseByWhatIsSeen() throws {                    // G40
        let external = Self.startup("W")
        for (evidence, state) in [(look(original: .sameItem, trash: .absent), RestoreTicket.State.restored),
                                  (look(original: .free, trash: .absent), .notInTrash)] {
            let ticket = try check(inTrash(), on: [(0, blocked), (50, .volumeOffline), (400, evidence)], limit: 90, startup: external)
            XCTAssertEqual(ticket.state, state)
            XCTAssertEqual(ticket.closedAt, start + 400 * day)
            XCTAssertEqual(RestoreRetention.kept([ticket], days: 30, now: start + 431 * day), [])
        }
    }

    // MARK: Volume not connected

    func testDisconnectedVolumeNeverExpires() throws {                      // G32
        for ticket in [inTrash(), pending()] {
            let away = try check(ticket, on: [(0, .volumeOffline), (91, .volumeOffline), (1000, .volumeOffline)], limit: 90)
            XCTAssertEqual(away.state, .volumeOffline)
            XCTAssertNil(away.accessDeniedSince)
            XCTAssertNil(away.closedAt)
            XCTAssertEqual(RestoreCheck.offer(for: away, with: .volumeOffline), .waitingForVolume)
            XCTAssertEqual(RestoreRetention.kept([away], days: 30, now: start + 1000 * day), [away])
            XCTAssertEqual(RestoreRetention.protectedRuns([away]), [away.runID])
        }
    }

    func testReconnectedVolumeCanBeRestoredFrom() throws {                  // G33
        let seen = look(original: .free, trash: found())
        let back = try check(inTrash(), on: [(0, .volumeOffline), (200, seen)], limit: 90)
        XCTAssertEqual(back.state, .inTrash)
        XCTAssertEqual(back.trashed?.movedAt, start)
        XCTAssertEqual(RestoreCheck.offer(for: back, with: seen), .restore(changed: false, conflict: false))
        let emptied = try check(inTrash(), on: [(0, .volumeOffline), (200, look(original: .free, trash: .absent))], limit: 90)
        XCTAssertEqual(emptied.state, .notInTrash)
    }

    func testDisconnectingResetsTheAccessPeriod() throws {                  // G34
        let away = try check(inTrash(), on: [(0, blocked), (80, blocked), (81, .volumeOffline)], limit: 90)
        XCTAssertEqual(away.state, .volumeOffline)
        XCTAssertNil(away.accessDeniedSince)
        let refused = try check(away, on: [(100, blocked), (189, blocked)], limit: 90)
        XCTAssertEqual(refused.state, .accessDenied)
        XCTAssertEqual(refused.accessDeniedSince, start + 100 * day)
        XCTAssertEqual(try check(refused, on: [(190, blocked)], limit: 90).state, .expiredUnverified)
    }

    func testVolumeIsRecognisedByIdentifierNotName() {                      // G35
        let ticket = inTrash()
        let same = MountedVolume(id: "V", name: "Arşiv 1", root: "/Volumes/Arşiv 1")
        let impostor = MountedVolume(id: "W", name: "Arşiv", root: "/Volumes/Arşiv")
        let unidentified = MountedVolume(id: nil, name: "Arşiv", root: "/Volumes/Arşiv")
        XCTAssertNil(MountedVolume.holding(ticket, in: []))
        XCTAssertNil(MountedVolume.holding(ticket, in: [impostor, unidentified]))
        XCTAssertEqual(MountedVolume.holding(ticket, in: [impostor, unidentified, same]), same)
        let copy = MountedVolume(id: "V", name: "Kopya", root: "/Volumes/Kopya")
        XCTAssertNil(MountedVolume.holding(ticket, in: [same, copy]))
    }

    /// Whatever another disk shows, it must not close, discard or restore the ticket.
    func testLookAtAnotherVolumeCountsAsOffline() throws {                  // G35
        let looks = [look(original: .free, trash: found(), volume: "W"), look(original: .sameItem, trash: .absent, volume: "W"),
                     look(original: .free, trash: .absent, volume: "W"), look(original: .free, trash: .accessDenied, volume: "W")]
        for wrong in looks {
            for ticket in [pending(), inTrash()] {
                let checked = try check(ticket, on: [(0, wrong), (200, wrong)], limit: 90)
                XCTAssertEqual(checked.state, .volumeOffline)
                XCTAssertEqual(RestoreCheck.offer(for: checked, with: wrong), .waitingForVolume)
            }
            XCTAssertEqual(RestoreCheck.offer(for: inTrash(), with: wrong), .waitingForVolume)
        }
    }

    /// Two missing identifiers are equal as text, but prove nothing.
    func testBlankVolumeIdentifierNeverMatches() throws {                   // G42
        for blank in ["", " ", "\t\n"] {
            let volume = MountedVolume(id: blank, name: "Arşiv", root: "/Volumes/Arşiv")
            let looks = [look(original: .free, trash: found(), volume: blank), look(original: .otherItem, trash: found(), volume: blank),
                         look(original: .sameItem, trash: .absent, volume: blank), look(original: .free, trash: .absent, volume: blank),
                         look(original: .free, trash: .accessDenied, volume: blank), look(original: .free, trash: found()),
                         .volumeOffline]
            for ticket in [pending(volume: blank), inTrash(volume: blank)] {
                XCTAssertNil(MountedVolume.holding(ticket, in: [volume]))
                for look in looks {
                    XCTAssertEqual(RestoreCheck.offer(for: inTrash(volume: blank), with: look), .waitingForVolume)
                    let checked = try check(ticket, on: [(0, look), (90, look), (1000, look)], limit: 90, startup: Self.startup(blank))
                    XCTAssertEqual(checked.state, .volumeOffline)
                    XCTAssertNil(checked.accessDeniedSince)
                    XCTAssertNil(checked.closedAt)
                    XCTAssertEqual(RestoreCheck.offer(for: checked, with: look), .waitingForVolume)
                }
            }
            // A blank look must not touch a ticket with a proper identifier either.
            XCTAssertNil(MountedVolume.holding(inTrash(), in: [volume]))
            XCTAssertEqual(try check(inTrash(), on: [(0, look(original: .free, trash: found(), volume: blank))], limit: 90).state, .volumeOffline)

            var refused = inTrash(volume: blank)
            refused.change(to: .accessDenied, at: start)
            XCTAssertFalse(RestoreRetention.isExpired(refused, days: 90, startup: Self.startup(blank), now: start + 1000 * day))
            XCTAssertEqual(RestoreCheck.offer(for: refused, with: looks[4]), .waitingForVolume)
        }
    }

    /// The app quit before the move and a check failed in between: still no move.
    func testUnmovedItemIsDiscardedAfterAFailedCheck() throws {             // G36
        for failed in [RestoreEvidence.volumeOffline, blocked] {
            let ticket = try check(pending(), on: [(0, failed)], limit: 90)
            XCTAssertEqual(RestoreCheck.update(ticket, with: look(original: .sameItem, trash: .absent), at: later), .discard)
        }
    }

    // MARK: Transitions

    func testClosedTicketsNeverChange() {                                   // G13
        for state in RestoreTicket.State.allCases where state.isClosed {
            let ticket = closed(state, at: start)
            XCTAssertEqual(ticket.closedAt, start)
            var copy = ticket
            for next in RestoreTicket.State.allCases { XCTAssertFalse(copy.change(to: next, at: later)) }
            XCTAssertFalse(copy.found(in: .init(path: "/x", movedAt: later, fingerprint: nil), at: later))
            XCTAssertEqual(copy, ticket)
            XCTAssertEqual(check(ticket, .free, found()).state, state)
        }
    }

    func testOpenTicketRules() {
        let original = pending()
        var ticket = original
        XCTAssertFalse(ticket.change(to: .inTrash, at: later), "Çöp Sepeti'ndeki yeri bilinmiyor")
        XCTAssertFalse(ticket.change(to: .pending, at: later))
        XCTAssertEqual(ticket, original)
        XCTAssertNil(ticket.closedAt)
        let evidence = look(original: .free, trash: found())
        XCTAssertEqual(RestoreCheck.offer(for: ticket, with: evidence), .unavailable(.notChecked))
    }

    // MARK: Retention

    func testOnlyClosedTicketsExpire() {                                    // G14
        let now = start + 400 * day
        let open = [pending(), inTrash()]
        let old = closed(.restored, at: now - 31 * day)
        let recent = closed(.notInTrash, at: now - 29 * day)
        let kept = RestoreRetention.kept(open + [old, recent], days: 30, now: now)
        XCTAssertEqual(kept.map(\.id), (open + [recent]).map(\.id))
    }

    func testOpenTicketsProtectTheirSummary() {                             // G15
        let run = UUID()
        XCTAssertEqual(RestoreRetention.protectedRuns([inTrash(run: run), closed(.restored, at: start)]), [run])
    }

    func testRetentionSettingFallsBackToThirtyDays() throws {
        let suite = "ArinTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(RestoreRetention.days(defaults), 30)
        defaults.set(-1, forKey: RestoreRetention.key)
        XCTAssertEqual(RestoreRetention.days(defaults), 30)
        defaults.set(7, forKey: RestoreRetention.key)
        XCTAssertEqual(RestoreRetention.days(defaults), 7)
    }

    // MARK: Storage and privacy

    func testTicketSurvivesEncoding() throws {
        var ticket = inTrash()
        ticket.folderBookmark = Data([1, 2, 3])
        XCTAssertEqual(try JSONDecoder().decode(RestoreTicket.self, from: JSONEncoder().encode(ticket)), ticket)
        XCTAssertEqual(RestoreTicket.State.allCases.map(\.rawValue),
                       ["pending", "inTrash", "accessDenied", "volumeOffline", "restored", "restoredAsCopy", "notInTrash", "expiredUnverified"])
    }

    /// A copy's new name and place have no field to be saved in. Adding any field must
    /// be a deliberate decision, so this lists all of them.
    func testTicketHasNoFieldForTheNewNameOfACopy() throws {                // G30
        var ticket = inTrash()
        ticket.folderBookmark = Data([1])
        ticket.change(to: .accessDenied, at: start)
        XCTAssertTrue(ticket.startRestore(at: start))
        func fields() throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ticket)) as? [String: Any])
        }
        let always: Set = ["id", "runID", "itemID", "kind", "identity", "original", "folderIdentity",
                           "createdAt", "state", "trashed", "checkedAt"]
        XCTAssertEqual(try Set(fields().keys), always.union(["folderBookmark", "accessDeniedSince", "restoreStartedAt"]))
        ticket.change(to: .restoredAsCopy, at: later)
        XCTAssertEqual(ticket.closedAt, later)
        let object = try fields()
        XCTAssertEqual(Set(object.keys), always.union(["closedAt"]))
        let trashed = try XCTUnwrap(object["trashed"] as? [String: Any])
        XCTAssertEqual(Set(trashed.keys), ["path", "movedAt", "fingerprint"])
    }

    func testPrintingATicketRevealsNoPath() {                               // G16
        let ticket = inTrash()
        var dumped = ""
        dump(ticket, to: &dumped)
        for text in ["\(ticket)", String(reflecting: ticket), "\([ticket])", dumped] {
            XCTAssertFalse(text.contains("Gizli") || text.contains("ornek"), text)
        }
    }

    // MARK: The assumption behind the identity

    /// A move keeps the file number but changes the status-change time, which is why
    /// the fingerprint in a ticket must be taken after the move.
    func testMoveKeepsIdentityButChangesStatusTime() throws {               // G17
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "ArinRestoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: folder.appending(path: "Sepet"), withIntermediateDirectories: true)
        let source = folder.appending(path: "a"), target = folder.appending(path: "Sepet/a")
        try Data(count: 10).write(to: source)
        let before = try ScanEntry.read(source).get()
        Thread.sleep(forTimeInterval: 0.02)
        try files.moveItem(at: source, to: target)
        let after = try ScanEntry.read(target).get()
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.modifiedStamp, before.modifiedStamp)
        XCTAssertNotEqual(after.changedStamp, before.changedStamp)
    }
}
