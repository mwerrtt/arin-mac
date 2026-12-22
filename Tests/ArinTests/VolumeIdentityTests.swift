import XCTest
@testable import Arin

/// Two synthetic folders stand in for two disks. Nothing is moved, and no real disk
/// is connected or changed.
final class VolumeIdentityTests: XCTestCase {
    private var root: URL!
    private var roots: [URL] { [root.appending(path: "A"), root.appending(path: "B")] }

    /// Answers by folder name. `after` replaces the answers from the given call on.
    private final class Disks: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String: String?]
        private let after: (call: Int, ids: [String: String?])?
        private var calls = 0

        init(_ ids: [String: String?], after: (Int, [String: String?])? = nil) {
            self.ids = ids
            self.after = after.map { (call: $0.0, ids: $0.1) }
        }

        func volumeID(of url: URL) -> String? {
            lock.withLock {
                calls += 1
                if let after, calls >= after.call { ids = after.ids }
                return ids.first { (url.path + "/").contains("/\($0.key)/") }?.value
            }
        }
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "ArinVolumeTests-\(UUID().uuidString)")
        for disk in ["A", "B"] {
            for (path, size) in [("Library/Caches/Homebrew/a.gz", 1_500), ("Downloads/\(disk).dmg", 2_500), ("VMs/\(disk).utm/disk", 6_000)] {
                let file = root.appending(path: "\(disk)/\(path)")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(count: size).write(to: file)
            }
        }
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private var request: ScanRequest { ScanRequest(roots: roots, largeFileThreshold: 1_000_000) }

    private func scan(_ disks: Disks) async -> ScanReport {
        await FileScanEngine(volumes: disks).start(request).report
    }

    private func all(_ report: ScanReport) -> Set<ScanItem.ID> { Set(report.items.map(\.id)) }
    private func isOnA(_ url: URL?) -> Bool { url?.path.contains("/A/") == true }

    private let known: [String: String?] = ["A": "disk-a", "B": "disk-b"]
    private static let unusable: [String?] = [nil, "", " ", "\t\n"]

    // MARK: Scan

    func testUnidentifiedDiskIsListedButNotCounted() async throws {
        for id in Self.unusable {
            let report = await scan(Disks(["A": id, "B": "disk-b"]))
            let a = report.items.filter { isOnA($0.location) }
            XCTAssertEqual(report.items.count, 6)
            XCTAssertEqual(a.count, 3)
            XCTAssertTrue(a.allSatisfy { $0.volume == .unavailable && !$0.isCleanable && !$0.isRecommended })
            XCTAssertEqual(a.map(\.logicalSize).sorted(), [1_500, 2_500, 6_000], "Boyutlar gösterilmeye devam eder")
            XCTAssertTrue(ScanReport.countable(report.items).allSatisfy { !isOnA($0.location) })
            XCTAssertEqual(report.total.logicalSize, 4_000)
            XCTAssertEqual(report.recommended.logicalSize, 1_500)
        }
    }

    func testRealScanRecordsTheStartupDisk() async throws {
        let report = await FileScanEngine().start(request).report
        let startup = try XCTUnwrap(StartupVolume.current())
        XCTAssertTrue(report.items.allSatisfy { $0.volume == .identified(startup.id) })
        XCTAssertEqual(report.total.count, 4)
    }

    func testSharedIdentifierIdentifiesNoDisk() {
        let disk = MountedVolume(id: "X", name: "Arşiv", root: "/Volumes/Arşiv")
        let copy = MountedVolume(id: "X", name: "Kopya", root: "/Volumes/Kopya")
        XCTAssertEqual(MountedVolume.only("X", in: [disk]), disk)
        XCTAssertNil(MountedVolume.only("X", in: [disk, copy]))
        XCTAssertNil(MountedVolume.only("X", in: []))
        XCTAssertNil(MountedVolume.only(" ", in: [MountedVolume(id: " ", name: "", root: "/Volumes/a")]))
    }

    // MARK: Plan

    func testPlanLeavesOutOnlyTheUnidentifiedDisk() async throws {
        for id in Self.unusable {
            let disks = Disks(["A": id, "B": "disk-b"])
            let report = await scan(disks)
            let plan = try await CleanupPlanner(request: request, volumes: disks).plan(report, selection: all(report))
            XCTAssertEqual(plan.entries.count, 2)
            XCTAssertTrue(plan.entries.allSatisfy { !isOnA($0.item.location) })
            XCTAssertEqual(plan.estimate.logicalSize, 4_000)
            let reasons = plan.skipped.filter { isOnA($0.location) }.map(\.reason)
            XCTAssertEqual(reasons.filter { $0 == .volumeIdentityUnavailable }.count, 2)
            XCTAssertEqual(reasons.filter { $0 == .notSelectable }.count, 1, "Korunan öğenin nedeni değişmez")
        }
    }

    func testDiskChangedOrLostBeforePlanning() async throws {
        let report = await scan(Disks(known))
        let cases: [(String?, CleanupSkipReason)] = [("disk-c", .volumeIdentityChanged), ("disk-b", .volumeIdentityChanged)]
            + Self.unusable.map { ($0, .volumeIdentityUnavailable) }
        for (id, reason) in cases {
            let plan = try await CleanupPlanner(request: request, volumes: Disks(["A": id, "B": "disk-b"]))
                .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
            XCTAssertEqual(plan.entries.count, 2)
            XCTAssertEqual(plan.skipped.map(\.reason), [reason, reason])
            XCTAssertTrue(plan.skipped.allSatisfy { isOnA($0.location) })
        }
    }

    /// Sample or hand-made items never pass, even with a disk that is fine now.
    func testUnrecordedDiskIsNeverCleaned() async throws {
        let report = await scan(Disks(known))
        for volume in [ScanVolume.notRecorded, .unavailable, .identified(""), .identified(" ")] {
            var item = try XCTUnwrap(ScanReport.countable(report.items).first)
            item.volume = volume
            var validator = CleanupValidator(request: request)
            for id in ["disk-a", "", " "] {
                validator.volumes = Disks(["A": id, "B": id])
                XCTAssertEqual(validator.validate(item), .volumeIdentityUnavailable)
            }
        }
    }

    // MARK: Run

    func testDiskChangedAfterPlanningSkipsOnlyItsItems() async throws {
        let report = await scan(Disks(known))
        let plan = try await CleanupPlanner(request: request, volumes: Disks(known))
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        XCTAssertEqual(plan.entries.count, 4)
        for (id, reason) in [("disk-c", CleanupSkipReason.volumeIdentityChanged), (nil, .volumeIdentityUnavailable)] {
            let result = await CleanupRunner(request: request, volumes: Disks(["A": id, "B": "disk-b"])).run(plan)
            for outcome in result.outcomes {
                XCTAssertEqual(outcome.status, isOnA(outcome.item.location) ? .skipped(reason) : .wouldMoveToTrash)
            }
            XCTAssertEqual(result.estimate.logicalSize, 4_000)
        }
    }

    /// The disk is swapped while the content is being measured.
    func testDiskIsCheckedAgainAfterMeasuring() async throws {
        let report = await scan(Disks(known))
        let item = try XCTUnwrap(ScanReport.countable(report.items).first { isOnA($0.location) })
        var validator = CleanupValidator(request: request)
        validator.volumes = Disks(known)
        XCTAssertNil(validator.validate(item))
        validator.volumes = Disks(known, after: (2, ["A": "disk-c", "B": "disk-b"]))
        XCTAssertEqual(validator.validate(item), .volumeIdentityChanged)
        validator.volumes = Disks(known, after: (2, ["A": nil, "B": "disk-b"]))
        XCTAssertEqual(validator.validate(item), .volumeIdentityUnavailable)
    }
}
