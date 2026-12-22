import XCTest
@testable import Arin

/// Decisions on synthetic tickets. The numbers (G1 …) are the scenarios in
/// docs/architecture/restore-records.md. No Trash, Keychain or bookmark is used.
final class RestoreTicketTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 86_400
    private var later: Date { start + 60 }

    private func pending(run: UUID = UUID()) -> RestoreTicket {
        RestoreTicket(runID: run, itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: "V", inode: 42),
                      original: "/Users/ornek/Downloads/Gizli.dmg", at: start)
    }

    private func inTrash(run: UUID = UUID(), fingerprint: String? = "f1") -> RestoreTicket {
        var ticket = pending(run: run)
        ticket.found(in: .init(path: "/Users/ornek/.Trash/Gizli.dmg", movedAt: start, fingerprint: fingerprint), at: start)
        return ticket
    }

    private func closed(_ state: RestoreTicket.State, at date: Date) -> RestoreTicket {
        var ticket = inTrash()
        if state == .expiredUnverified { ticket.change(to: .unknown, at: date) }
        ticket.change(to: state, at: date)
        return ticket
    }

    private func found(_ fingerprint: String? = "f1") -> RestoreEvidence.Trash {
        .found(path: "/Users/ornek/.Trash/Gizli.dmg", fingerprint: fingerprint)
    }

    private func check(_ ticket: RestoreTicket, _ original: RestoreEvidence.Original, _ trash: RestoreEvidence.Trash)
        -> (state: RestoreTicket.State?, offer: RestoreOffer?) {
        let evidence = RestoreEvidence(original: original, trash: trash)
        guard case let .keep(updated) = RestoreCheck.update(ticket, with: evidence, at: later) else { return (nil, nil) }
        return (updated.state, RestoreCheck.offer(for: updated, with: evidence))
    }

    // MARK: Launch after a crash

    func testCrashBeforeTheMoveDiscardsTheTicket() {                       // G1
        XCTAssertNil(check(pending(), .sameItem, .absent).state)
        XCTAssertNil(check(pending(), .sameItem, .unreadable).state)
    }

    func testCrashAfterTheMoveCompletesTheTicket() throws {                 // G2
        let evidence = RestoreEvidence(original: .free, trash: .found(path: "/Users/ornek/.Trash/Gizli 2.dmg", fingerprint: "f9"))
        guard case let .keep(ticket) = RestoreCheck.update(pending(), with: evidence, at: later) else { return XCTFail() }
        XCTAssertEqual(ticket.state, .inTrash)
        XCTAssertEqual(ticket.trashed?.path, "/Users/ornek/.Trash/Gizli 2.dmg")
        XCTAssertEqual(ticket.trashed?.fingerprint, "f9")
        XCTAssertEqual(ticket.trashed?.movedAt, start)
        XCTAssertEqual(RestoreCheck.offer(for: ticket, with: evidence), .restore(changed: false, conflict: false))
    }

    func testCrashWithoutTrashAccessStaysOpen() {                           // G3
        let result = check(pending(), .free, .unreadable)
        XCTAssertEqual(result.state, .unknown)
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
        let evidence = RestoreEvidence(original: .free, trash: found("f2"))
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
        XCTAssertEqual(check(inTrash(), .sameItem, .unreadable).state, .restored)
    }

    func testNoAccessNeverMeansGone() {                                     // G11
        XCTAssertEqual(check(inTrash(), .free, .unreadable).state, .unknown)
        XCTAssertEqual(check(inTrash(), .free, .unreadable).offer, .finder)
        XCTAssertEqual(check(inTrash(), .unreadable, .absent).state, .unknown)
        XCTAssertEqual(check(inTrash(), .unreadable, found()).offer, .finder)
    }

    func testUnknownRecoversWhenAccessReturns() {                           // G12
        var ticket = inTrash()
        ticket.change(to: .unknown, at: start)
        XCTAssertEqual(check(ticket, .free, found()).offer, .restore(changed: false, conflict: false))
    }

    // MARK: Lasting loss of access

    private let blocked = RestoreEvidence(original: .free, trash: .unreadable)

    private struct UnexpectedDiscard: Error {}

    /// Checks one ticket on the given days after `start`.
    private func check(_ ticket: RestoreTicket, on days: [(Double, RestoreEvidence)], limit: Int?) throws -> RestoreTicket {
        try days.reduce(ticket) { ticket, step in
            guard case let .keep(updated) = RestoreCheck.update(ticket, with: step.1, at: start + step.0 * day,
                                                                unverifiedDays: limit) else {
                throw UnexpectedDiscard()
            }
            return updated
        }
    }

    func testLostAccessExpiresCountedFromTheFirstFailure() throws {         // G26
        for ticket in [inTrash(), pending()] {
            let open = try check(ticket, on: [(0, blocked), (50, blocked), (89.9, blocked)], limit: 90)
            XCTAssertEqual(open.state, .unknown)
            XCTAssertEqual(open.unverifiedSince, start, "Başarısız denetim süreyi sıfırlamamalı")
            XCTAssertNil(open.closedAt)
            let expired = try check(open, on: [(90, blocked)], limit: 90)
            XCTAssertEqual(expired.state, .expiredUnverified)
            XCTAssertEqual(expired.closedAt, start + 90 * day)
            XCTAssertEqual(RestoreCheck.offer(for: expired, with: blocked), .unavailable(.expiredUnverified))
        }
    }

    func testRegainedAccessRestartsThePeriod() throws {                     // G27
        let seen = RestoreEvidence(original: .free, trash: found())
        let back = try check(inTrash(), on: [(0, blocked), (80, seen)], limit: 90)
        XCTAssertEqual(back.state, .inTrash)
        XCTAssertNil(back.unverifiedSince)
        let again = try check(back, on: [(85, blocked), (174, blocked)], limit: 90)
        XCTAssertEqual(again.state, .unknown)
        XCTAssertEqual(again.unverifiedSince, start + 85 * day)
        XCTAssertEqual(try check(again, on: [(175, blocked)], limit: 90).state, .expiredUnverified)
    }

    /// The app was not opened for a long time: what the disk shows now decides.
    func testLateCheckPrefersWhatItFinds() throws {                         // G28
        let lost = try check(inTrash(), on: [(0, blocked)], limit: 90)
        let results: [(RestoreEvidence, RestoreTicket.State)] = [
            (.init(original: .free, trash: found()), .inTrash),
            (.init(original: .sameItem, trash: .unreadable), .restored),
            (.init(original: .free, trash: .absent), .notInTrash)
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
            guard case let .keep(updated) = RestoreCheck.update(ticket, with: blocked, at: start + days * day) else { return XCTFail() }
            ticket = updated
        }
        XCTAssertEqual(ticket.state, .unknown)
    }

    func testOnlyUnknownTicketsCanExpire() {
        var ticket = inTrash()
        XCTAssertFalse(ticket.change(to: .expiredUnverified, at: later))
        XCTAssertEqual(ticket.state, .inTrash)
        XCTAssertFalse(RestoreRetention.isExpired(ticket, days: 1, now: start + 1000 * day))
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
        let evidence = RestoreEvidence(original: .free, trash: found())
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
                       ["pending", "inTrash", "unknown", "restored", "restoredAsCopy", "notInTrash", "expiredUnverified"])
    }

    /// A copy's new name and place have no field to be saved in. Adding any field must
    /// be a deliberate decision, so this lists all of them.
    func testTicketHasNoFieldForTheNewNameOfACopy() throws {                // G30
        var ticket = inTrash()
        ticket.folderBookmark = Data([1])
        ticket.change(to: .unknown, at: start)
        ticket.change(to: .restoredAsCopy, at: later)
        XCTAssertEqual(ticket.closedAt, later)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(ticket)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["id", "runID", "itemID", "kind", "identity", "original", "folderBookmark",
                                          "createdAt", "state", "trashed", "checkedAt", "closedAt"])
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
