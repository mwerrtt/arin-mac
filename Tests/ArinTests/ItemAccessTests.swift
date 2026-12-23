import XCTest
@testable import Arin

/// Uses a temporary folder; nothing is shown in Finder or Quick Look.
final class ItemAccessTests: XCTestCase {
    private final class Scopes: ScopedAccess, @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [URL: Int] = [:]
        private var stops = 0
        let refused: Set<URL>
        init(refused: Set<URL> = []) { self.refused = refused }
        func start(_ url: URL) -> Bool {
            guard !refused.contains(url) else { return false }
            lock.withLock { counts[url, default: 0] += 1 }
            return true
        }
        func stop(_ url: URL) { lock.withLock { counts[url, default: 0] -= 1; stops += 1 } }
        /// Access still open. Negative when something was stopped that was never started.
        var open: Int { lock.withLock { counts.values.reduce(0, +) } }
        var stopped: Int { lock.withLock { stops } }
        var isBalanced: Bool { lock.withLock { counts.values.allSatisfy { $0 == 0 } } }
    }

    private final class Disk: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var id: String? = "disk"
        func become(_ new: String?) { lock.withLock { id = new } }
        func volumeID(of url: URL) -> String? { lock.withLock { id } }
    }

    private var folder: URL!
    private var file: URL { folder.appending(path: "Belge.pdf") }
    private var roots: [URL] { [folder, folder.appending(path: "Proje", directoryHint: .isDirectory)] }
    private let scopes = Scopes()
    private let disk = Disk()

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ArinAccess-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: file)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func target(volume: ScanVolume = .identified("disk")) throws -> ItemTarget {
        guard case let .success(entry) = ScanEntry.read(file) else { throw CocoaError(.fileReadUnknown) }
        return ItemTarget(ScanItem(id: entry.id, location: file, volume: volume, parentID: nil, category: .largeFile,
                                   logicalSize: 1, allocatedSize: 1, modified: nil, risk: .review, reason: .largeFile))
    }

    private func open(_ target: ItemTarget, for purpose: ItemAccess.Purpose = .preview) async throws -> ItemAccess {
        try await ItemAccess.open(target, for: purpose, scopes: roots, access: scopes, volumes: disk)
    }

    private func assertRefused(_ expected: ItemAccess.Refusal, _ target: ItemTarget, line: UInt = #line) async {
        for purpose in [ItemAccess.Purpose.reveal, .preview] {
            do {
                _ = try await open(target, for: purpose)
                XCTFail("Reddedilmeliydi", line: line)
            } catch { XCTAssertEqual(error as? ItemAccess.Refusal, expected, line: line) }
        }
        XCTAssertTrue(scopes.isBalanced, "Nothing stays open after a refusal", line: line)
    }

    /// The same disk gets another device number when it is connected again.
    func testDiskThatWasConnectedAgain() async throws {
        guard case let .success(entry) = ScanEntry.read(file) else { return XCTFail("Okunamadı") }
        func before(_ id: String) -> ItemTarget {
            ItemTarget(ScanItem(id: .init(id), location: file, volume: .identified("disk"), parentID: nil, category: .largeFile,
                                logicalSize: 1, allocatedSize: 1, modified: nil, risk: .review, reason: .largeFile))
        }
        let known = before("999999:\(entry.inode)")
        for purpose in [ItemAccess.Purpose.reveal, .preview] { try await open(known, for: purpose).close() }
        await assertRefused(.changed, before("999999:\(entry.inode + 1)"))
        await assertRefused(.changed, before("999999"))
        // Another disk with the same number stays refused.
        disk.become("other")
        await assertRefused(.volumeIdentityChanged, known)
        disk.become(nil)
        await assertRefused(.volumeIdentityUnavailable, known)
    }

    func testAccessLastsUntilClosed() async throws {
        let access = try await open(try target())
        XCTAssertEqual(access.url, file)
        XCTAssertEqual(scopes.open, 2)
        let problem = await access.problem()
        XCTAssertNil(problem)
        access.close()
        access.close()
        XCTAssertTrue(scopes.isBalanced)
        XCTAssertEqual(scopes.stopped, 2, "Closing twice stops once")
        let closed = await access.problem()
        XCTAssertEqual(closed, .permissionDenied)
    }

    func testForgottenAccessIsReleased() async throws {
        do {
            let access = try await open(try target())
            XCTAssertEqual(scopes.open, 2)
            _ = access
        }
        XCTAssertTrue(scopes.isBalanced)
    }

    func testTwoPreviewsDoNotEndEachOther() async throws {
        let first = try await open(try target()), second = try await open(try target())
        first.close()
        XCTAssertEqual(scopes.open, 2)
        let problem = await second.problem()
        XCTAssertNil(problem)
        second.close()
        XCTAssertTrue(scopes.isBalanced)
    }

    func testOnlyStartedAccessIsStopped() async throws {
        let partly = Scopes(refused: [roots[1]])
        let access = try await ItemAccess.open(try target(), for: .reveal, scopes: roots, access: partly, volumes: disk)
        XCTAssertEqual(partly.open, 1)
        access.close()
        XCTAssertEqual(partly.stopped, 1)
        XCTAssertTrue(partly.isBalanced)
    }

    func testMovedItemIsFoundWhereItIsNow() async throws {
        let before = try target()
        let trashed = folder.appending(path: "Belge 2.pdf")
        try FileManager.default.moveItem(at: file, to: trashed)
        await assertRefused(.missing, before)
        let item = ScanItem(id: before.id, location: file, volume: .identified("disk"), parentID: nil, category: .largeFile,
                            logicalSize: 1, allocatedSize: 1, modified: nil, risk: .review, reason: .largeFile)
        let access = try await open(ItemTarget(item, at: trashed))
        XCTAssertEqual(access.url, trashed)
    }

    func testReplacedItemIsRefused() async throws {
        let expected = try target()
        let access = try await open(expected)
        try FileManager.default.moveItem(at: file, to: folder.appending(path: "eski"))
        try Data([2]).write(to: file)
        let problem = await access.problem()
        XCTAssertEqual(problem, .changed, "Also while access is open")
        access.close()
        await assertRefused(.changed, expected)
    }

    func testLinkToTheItemIsRefused() async throws {
        let expected = try target()
        try FileManager.default.moveItem(at: file, to: folder.appending(path: "eski"))
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: folder.appending(path: "eski"))
        await assertRefused(.changed, expected)
    }

    func testDiskIsChecked() async throws {
        let expected = try target()
        disk.become("other")
        await assertRefused(.volumeIdentityChanged, expected)
        disk.become(nil)
        await assertRefused(.volumeIdentityUnavailable, expected)
        try FileManager.default.removeItem(at: file)
        await assertRefused(.volumeIdentityUnavailable, expected)       // not "missing"
        disk.become("disk")
        await assertRefused(.missing, expected)
    }

    func testItemWithoutAKnownDiskIsRefused() async throws {
        for volume in [ScanVolume.unavailable, .notRecorded, .identified(" ")] {
            await assertRefused(.volumeIdentityUnavailable, try target(volume: volume))
        }
    }

    func testUnreachableItemIsNotReportedAsMissing() async throws {
        let expected = try target()
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        await assertRefused(.permissionDenied, expected)
    }

    func testRefusalsHoldNoPath() async throws {
        let expected = try target()
        try FileManager.default.removeItem(at: file)
        do { _ = try await open(expected) } catch { XCTAssertFalse("\(error)".contains("Belge")) }
    }
}
