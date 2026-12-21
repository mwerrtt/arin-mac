import XCTest
@testable import Arin

/// Runs the real scanner over a synthetic tree in a temporary folder. No personal
/// folder and no real Trash is touched.
final class ScanFileEngineTests: XCTestCase {
    private var root: URL!
    private let threshold: Int64 = 5_000

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "ArinScanTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try makeTree()
    }

    override func tearDownWithError() throws {
        for locked in ["Locked"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                   ofItemAtPath: root.appending(path: locked).path)
        }
        try? FileManager.default.removeItem(at: root)
    }

    // root/
    //   Library/Caches/Homebrew/                cache, low (known)  1500
    //   Library/Caches/com.example.video/       cache, review       3000 + 2000
    //   Library/Caches/com.apple.test/          cache, review       1000
    //   Library/Developer/Xcode/DerivedData/Proj-abc/Build/        developer 4000
    //   Library/Developer/Xcode/DerivedData/Proj-abc/Index.noindex/  not listed
    //   Library/Containers/com.example.app/     unsupported location
    //   Library/Mail/                           protected mail
    //   Downloads/Tool.dmg + hard link Tool-copy.dmg  installer 2500, once
    //   Downloads/notes.txt                     not listed
    //   Projects/web/ package.json, node_modules/ 1200, src/, .git/ 700, link -> root
    //   Projects/swift/ Package.swift, .build/ 900
    //   Projects/stray/node_modules/            no package.json: not listed
    //   VMs/Box.utm/                            protected VM 6000
    //   Thing.app/Contents/big                  application: skipped
    //   big.bin                                 large file 8000
    private func makeTree() throws {
        try write("Library/Caches/Homebrew/downloads/pkg.tar.gz", 1_500)
        try write("Library/Caches/com.example.video/a.cache", 3_000)
        try write("Library/Caches/com.example.video/sub/b.cache", 2_000)
        try write("Library/Caches/com.apple.test/c.cache", 1_000)
        try write("Library/Developer/Xcode/DerivedData/Proj-abc/Build/Products/app", 4_000)
        try write("Library/Developer/Xcode/DerivedData/Proj-abc/Index.noindex/i", 500)
        try write("Library/Containers/com.example.app/Data/secret", 100)
        try write("Library/Mail/V10/box.mbox", 300)
        try write("Downloads/Tool.dmg", 2_500)
        try FileManager.default.linkItem(at: url("Downloads/Tool.dmg"), to: url("Downloads/Tool-copy.dmg"))
        try write("Downloads/notes.txt", 10)
        try write("Projects/web/package.json", 20)
        try write("Projects/web/node_modules/left/index.js", 1_200)
        try write("Projects/web/src/app.js", 50)
        try write("Projects/web/.git/objects/pack", 700)
        try FileManager.default.createSymbolicLink(at: url("Projects/web/link"), withDestinationURL: root)
        try write("Projects/swift/Package.swift", 30)
        try write("Projects/swift/.build/debug/bin", 900)
        try write("Projects/stray/node_modules/x.js", 40)
        try write("VMs/Box.utm/disk.img", 6_000)
        try write("Thing.app/Contents/big", 9_000)
        try write("big.bin", 8_000)
    }

    private func url(_ path: String) -> URL { root.appending(path: path, directoryHint: .notDirectory) }

    private func write(_ path: String, _ size: Int) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: size).write(to: file)
    }

    private func scan(_ request: ScanRequest, engine: FileScanEngine = FileScanEngine()) async -> ScanReport {
        await engine.start(request).report
    }

    private func request(_ roots: [URL]? = nil, projects: [URL] = [], discover: Bool = true,
                         excluded: [URL] = [], categories: Set<ScanCategory> = []) -> ScanRequest {
        ScanRequest(roots: roots ?? [root], excluded: excluded, categories: categories,
                    largeFileThreshold: threshold, projects: projects, discoverProjects: discover)
    }

    private func names(_ report: ScanReport) -> [String: ScanItem] {
        Dictionary(report.items.map { ($0.location.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Relative path, size and modification date of everything under `root`.
    private func snapshot() throws -> [String: String] {
        var result: [String: String] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys)!
        for case let item as URL in enumerator {
            let values = try item.resourceValues(forKeys: Set(keys))
            result[item.path.replacingOccurrences(of: root.path, with: "")] =
                "\(values.fileSize ?? -1) \(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return result
    }

    // MARK: Tests

    func testKnownTreeIsClassifiedAndCountedAndLeftUnchanged() async throws {
        let before = try snapshot()
        let report = await scan(request())
        XCTAssertEqual(try snapshot(), before, "Scanning must not change any file")

        XCTAssertEqual(report.completion, .completed)
        let items = names(report)
        // Tool.dmg and Tool-copy.dmg are one file: either name may represent it.
        let installer = report.items.filter { $0.category == .installer }
        XCTAssertEqual(installer.count, 1)
        XCTAssertTrue(installer[0].location.lastPathComponent.hasPrefix("Tool"))
        XCTAssertEqual(Set(items.keys).subtracting(["Tool.dmg", "Tool-copy.dmg"]),
                       ["Homebrew", "com.example.video", "com.apple.test", "Build", "node_modules", ".build",
                        ".git", "Box.utm", "Mail", "big.bin"])

        XCTAssertEqual(items["com.example.video"]?.logicalSize, 5_000)
        XCTAssertEqual(items["com.example.video"]?.risk, .review, "Unknown caches are not preselected")
        XCTAssertEqual(items["Homebrew"]?.risk, .low)
        XCTAssertEqual(items["com.apple.test"]?.risk, .review)
        XCTAssertEqual(items["Build"]?.reason, .buildOutput)
        XCTAssertEqual(items["node_modules"]?.reason, .dependencyFolder)
        XCTAssertEqual(items[".build"]?.logicalSize, 900)
        XCTAssertEqual(items["big.bin"]?.category, .largeFile)
        XCTAssertEqual(items[".git"]?.risk, .protected)
        XCTAssertEqual(items["Box.utm"]?.reason, .virtualMachine)
        XCTAssertEqual(items["Mail"]?.reason, .mailArchive)

        XCTAssertEqual(report.totals[.cache]?.logicalSize, 7_500)
        XCTAssertEqual(report.totals[.developer]?.logicalSize, 6_100)
        XCTAssertEqual(report.totals[.installer]?.logicalSize, 2_500)
        XCTAssertEqual(report.totals[.largeFile]?.logicalSize, 8_000)
        XCTAssertEqual(report.total.logicalSize, 24_100)
        XCTAssertEqual(report.recommended.logicalSize, 1_500, "Only the known cache is recommended")
        XCTAssertNil(report.totals[.other], "Protected items stay out of totals")

        XCTAssertTrue(report.issues.contains { $0.kind == .unsupportedLocation && $0.location.lastPathComponent == "Containers" })
        XCTAssertTrue(report.items.allSatisfy { $0.risk != .low || $0.category == .cache })
    }

    func testOverlappingRootsAreCountedOnce() async {
        let single = await scan(request())
        let overlapping = await scan(request([url("Library"), root, url("Downloads"), root]))
        XCTAssertEqual(overlapping.total, single.total)
        XCTAssertEqual(overlapping.items.count, single.items.count)
    }

    func testHardLinksAreCountedOnce() async {
        let report = await scan(request([url("Downloads")]))
        XCTAssertEqual(report.items.count, 1, "Tool.dmg and its hard link are one file")
        XCTAssertEqual(report.items.first?.category, .installer)
        XCTAssertEqual(report.total.logicalSize, 2_500)
    }

    func testSymbolicLinksAreNeverFollowed() async throws {
        // Projects/web/link points back at the root: following it would loop.
        let report = await scan(request([url("Projects")]))
        XCTAssertEqual(report.completion, .completed)
        XCTAssertFalse(report.items.contains { $0.location.path.contains("/link/") })

        let rootLink = root.appending(path: "root-link")
        try FileManager.default.createSymbolicLink(at: rootLink, withDestinationURL: url("Downloads"))
        let viaLink = await scan(request([rootLink]))
        XCTAssertTrue(viaLink.items.isEmpty)
        XCTAssertEqual(viaLink.issues.map(\.kind), [.symbolicLinkSkipped])
    }

    func testProtectionWinsOverCandidates() async throws {
        try write("VMs/Box.utm/Caches/huge.bin", 50_000)
        try write("Projects/web/.git/node_modules/package.json", 1)
        let report = await scan(request())
        let items = names(report)
        XCTAssertNil(items["huge.bin"], "Nothing inside a virtual machine is offered")
        XCTAssertEqual(items["Box.utm"]?.risk, .protected)
        XCTAssertEqual(report.items.filter { $0.reason == .dependencyFolder }.count, 1)
    }

    func testExcludedLocationsAreSkipped() async {
        let report = await scan(request(excluded: [url("VMs"), url("Downloads")]))
        let items = names(report)
        XCTAssertNil(items["Box.utm"])
        XCTAssertFalse(report.items.contains { $0.category == .installer })
        XCTAssertNotNil(items["big.bin"])
    }

    func testProjectsNeedDiscoveryOrManualAddition() async {
        let none = names(await scan(request(discover: false)))
        XCTAssertNil(none["node_modules"])
        XCTAssertNil(none[".build"])

        let manual = await scan(request(projects: [url("Projects/web")], discover: false))
        XCTAssertNotNil(names(manual)["node_modules"])
        XCTAssertNil(names(manual)[".build"])

        let both = await scan(request(projects: [url("Projects/web")], discover: true))
        XCTAssertEqual(both.items.filter { $0.reason == .dependencyFolder }.count, 1, "Listed once")
    }

    func testCategoryFilter() async {
        let report = await scan(request(categories: [.cache]))
        XCTAssertEqual(Set(report.items.filter { $0.risk != .protected }.map(\.category)), [.cache])
        XCTAssertEqual(report.total.logicalSize, 7_500)
    }

    func testPermissionDeniedIsReported() async throws {
        try write("Locked/inside.bin", 9_000)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url("Locked").path)
        let report = await scan(request())
        XCTAssertTrue(report.issues.contains { $0.kind == .permissionDenied && $0.location.lastPathComponent == "Locked" })
        XCTAssertNil(names(report)["inside.bin"])
        XCTAssertEqual(report.completion, .completed)
    }

    func testItemVanishingDuringScanIsReported() async throws {
        let target = url("Downloads/notes.txt")
        let engine = FileScanEngine(didList: { dir in
            if dir.lastPathComponent == "Downloads" { try? FileManager.default.removeItem(at: target) }
        })
        let report = await scan(request(), engine: engine)
        XCTAssertEqual(report.completion, .completed)
        XCTAssertTrue(report.issues.contains { $0.kind == .itemVanished && $0.location.lastPathComponent == "notes.txt" })
    }

    func testMissingRootIsReported() async {
        let report = await scan(request([url("nowhere")]))
        XCTAssertEqual(report.issues.map(\.kind), [.itemVanished])
    }

    func testProgressHasNoPercentage() async {
        let session = FileScanEngine(progressInterval: .zero).start(request())
        var progress: [ScanProgress] = []
        for await event in session.events {
            if case let .progress(value) = event { progress.append(value) }
        }
        XCTAssertFalse(progress.isEmpty)
        XCTAssertTrue(progress.allSatisfy { $0.fractionCompleted == nil && $0.totalItems == nil })
        XCTAssertEqual(progress.map(\.processedItems), progress.map(\.processedItems).sorted())
    }

    func testPausedRealScanCanBeCancelled() async {
        let session = FileScanEngine().start(request())
        await session.pause()
        await session.cancel()
        let report = await session.report
        XCTAssertEqual(report.completion, .cancelled)
    }

    // MARK: Regression: protection of roots and inside measured folders

    func testProtectedFolderPickedAsRootStaysProtected() async {
        let report = await scan(request([url("VMs/Box.utm")]))
        XCTAssertEqual(report.items.count, 1)
        XCTAssertEqual(report.items.first?.risk, .protected)
        XCTAssertEqual(report.items.first?.reason, .virtualMachine)
        XCTAssertEqual(report.items.first?.logicalSize, 6_000)
        XCTAssertFalse(report.items.contains { $0.category == .largeFile }, "disk.img is not a large-file candidate")
        XCTAssertEqual(report.total, .zero)
    }

    func testFolderInsideProtectedLocationIsProtected() async throws {
        try write("VMs/Box.utm/Images/disk2.img", 7_000)
        for root in [url("VMs/Box.utm/Images"), url("VMs/Box.utm/Images/disk2.img"), url("Projects/web/.git/objects")] {
            let report = await scan(request([root]))
            XCTAssertTrue(report.items.allSatisfy { $0.risk == .protected }, root.lastPathComponent)
            XCTAssertEqual(report.total, .zero, root.lastPathComponent)
        }
    }

    func testUnsupportedLocationPickedAsRootIsNotScanned() async {
        let report = await scan(request([url("Library/Containers/com.example.app")]))
        XCTAssertTrue(report.items.isEmpty)
        XCTAssertEqual(report.issues.map(\.kind), [.unsupportedLocation])
    }

    func testCandidatePickedAsRootIsClassified() async {
        let report = await scan(request([url("Library/Caches/com.example.video")]))
        XCTAssertEqual(report.items.map(\.reason), [.regenerableCache])
        XCTAssertEqual(report.total.logicalSize, 5_000)
    }

    func testMeasurementLeavesOutExcludedFolders() async {
        let report = await scan(request(excluded: [url("Library/Caches/com.example.video/sub"),
                                                    url("Library/Caches/Homebrew/downloads")]))
        let items = names(report)
        XCTAssertEqual(items["com.example.video"]?.logicalSize, 3_000)
        XCTAssertEqual(items["Homebrew"]?.logicalSize, 0)
        XCTAssertEqual(items["Homebrew"]?.risk, .review, "A folder with excluded content is not preselected")
    }

    func testMeasurementLeavesOutProtectedFolders() async throws {
        try write("Library/Caches/Homebrew/repo/.git/HEAD", 800)
        try write("Library/Caches/Homebrew/Box.utm/disk", 3_000)
        let report = await scan(request())
        let items = names(report)
        let cache = try XCTUnwrap(items["Homebrew"])
        XCTAssertEqual(cache.logicalSize, 1_500, "Protected content is not part of the candidate")
        XCTAssertEqual(cache.risk, .review)
        let inner = report.items.filter { $0.parentID == cache.id }
        XCTAssertEqual(Set(inner.map(\.reason)), [.versionControl, .virtualMachine])
        XCTAssertTrue(inner.allSatisfy { $0.risk == .protected })
        XCTAssertEqual(report.totals[.cache]?.logicalSize, 7_500)
        XCTAssertEqual(report.recommended, .zero)
    }

    func testVolumeKeepsBothFreeSpaceValues() throws {
        let volume = try XCTUnwrap(Volume(name: "HD", capacity: 1_000, available: 300, availableForImportantUsage: 450))
        XCTAssertEqual(volume.available, 300)
        XCTAssertEqual(volume.availableForImportantUsage, 450)
        XCTAssertEqual(volume.purgeable, 150)
        XCTAssertEqual(volume.free, 450)
        let odd = try XCTUnwrap(Volume(name: "HD", capacity: 1_000, available: 300, availableForImportantUsage: 100))
        XCTAssertEqual(odd.availableForImportantUsage, 300)
        XCTAssertNotNil(try Volume.home())
    }
}
