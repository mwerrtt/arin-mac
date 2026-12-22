import XCTest
@testable import Arin

/// Runs the checks on a temporary home folder with synthetic files.
final class MapProbeTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appending(path: "ArinMapProbeTests-\(UUID().uuidString)/gizlikullanici", directoryHint: .isDirectory)
        try write("Documents/gizlibelge.txt", 3_000)
        try write("Documents/gizliproje/gizlidosya", 5_000)
        try write("Library/Mail/gizliposta", 100)
        try write("gizliklasor/a", 10)
        try FileManager.default.linkItem(at: url("gizliklasor/a"), to: url("gizliklasor/gizlibaglanti"))
        try FileManager.default.createSymbolicLink(at: url("Desktop"), withDestinationURL: url("Documents"))
    }

    override func tearDownWithError() throws {
        for path in ["Documents/gizliproje", "gizliklasor"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url(path).path(percentEncoded: false))
        }
        try FileManager.default.removeItem(at: home.deletingLastPathComponent())
    }

    private func url(_ path: String) -> URL { home.appending(path: path, directoryHint: .notDirectory) }

    private func write(_ path: String, _ bytes: Int) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url(path))
    }

    private func lock(_ path: String) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url(path).path(percentEncoded: false))
    }

    private func run(_ choice: MapProbe.Choice, timeLimit: Duration = .seconds(60),
                     blockDownloads: @escaping () -> Int32 = MapProbe.Prober.blockCloudDownloads)
        -> (succeeded: Bool, lines: [String]) {
        var lines: [String] = []
        let prober = MapProbe.Prober(home: home.path(percentEncoded: false).trimmingSuffix("/"), timeLimit: timeLimit,
                                     blockDownloads: blockDownloads) { lines.append($0) }
        let succeeded = prober.run(choice)
        return (succeeded, lines)
    }

    private func output(_ selected: [URL], timeLimit: Duration = .seconds(60)) -> [String] {
        run(.folders(selected.map { $0.path(percentEncoded: false) }), timeLimit: timeLimit).lines
    }

    func testReportsAccessAndSizes() throws {
        try lock("Documents/gizliproje")
        let lines = output([home])
        XCTAssertTrue(lines.contains("* ~/Documents: ok, 2 entries"))
        XCTAssertTrue(lines.contains("* ~/Library/Mail: ok, 1 entries"))
        XCTAssertTrue(lines.contains("* ~/Pictures: ENOENT"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("  /Applications: ") }, "seçilmeyen yer işaretlenmez")
        XCTAssertTrue(lines.contains { $0.hasPrefix("selection 1, home folder: completed") })
        XCTAssertTrue(lines.contains("    ~/Documents EACCES: 1"))
        XCTAssertTrue(lines.contains { $0.contains("repeated links 1") })
        XCTAssertEqual(lines.last, "map-probe: done")
    }

    func testLinksAreNotFollowed() {
        XCTAssertFalse(output([home]).contains { $0.hasPrefix("* ~/Desktop: ok") })
    }

    func testOutputHoldsNoPersonalNames() throws {
        try lock("gizliklasor")
        let text = output([home, url("gizliklasor"), url("Documents/gizliproje"), url("gizliyok")]).joined(separator: "\n")
        XCTAssertFalse(text.lowercased().contains("gizli"))
        XCTAssertFalse(text.contains(NSUserName()))
        XCTAssertFalse(text.contains("ArinMapProbeTests"))
        XCTAssertTrue(text.contains("selection 2, inside home"))
        XCTAssertTrue(text.contains("selection 4, inside home: ENOENT"))
    }

    func testNothingChanges() throws {
        func state() throws -> [String] {
            let names = try FileManager.default.subpathsOfDirectory(atPath: home.path(percentEncoded: false)).sorted()
            return try names.map { name in
                let entry = try ScanEntry.read(url(name)).get()
                return "\(name) \(entry.id) \(entry.logicalSize) \(entry.modifiedStamp) \(entry.changedStamp)"
            }
        }
        let before = try state()
        _ = output([home])
        XCTAssertEqual(try state(), before)
    }

    func testTimeLimit() {
        XCTAssertTrue(output([home], timeLimit: .zero).contains { $0.contains("time limit reached") })
    }

    func testCancelledPickerChecksNothing() {
        var asked = false
        let result = run(.cancelled) { asked = true; return 0 }
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.lines, ["map-probe: cancelled, nothing was checked"])
        XCTAssertFalse(asked)
    }

    func testNoSelectionChecksOnlyStandardPlaces() {
        let result = run(.noSelection)
        XCTAssertTrue(result.succeeded)
        XCTAssertTrue(result.lines.contains("  ~/Documents: ok, 2 entries"))
        XCTAssertFalse(result.lines.contains { $0.hasPrefix("*") || $0.hasPrefix("selection") })
    }

    func testNothingIsReadWhenDownloadsCannotBeBlocked() {
        for choice in [MapProbe.Choice.noSelection, .folders([home.path(percentEncoded: false)])] {
            let result = run(choice) { EINVAL }
            XCTAssertFalse(result.succeeded)
            XCTAssertEqual(result.lines, ["map-probe: stopped, iCloud downloads could not be blocked (EINVAL), nothing was checked"])
        }
    }

    func testDownloadBlockIsActive() {
        XCTAssertEqual(MapProbe.Prober.blockCloudDownloads(), 0)
        XCTAssertEqual(getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS),
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
