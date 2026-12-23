import XCTest
@testable import Arin

/// A synthetic tree with a folder next to it as the Trash: the user's real Trash and
/// folders are never touched.
class RestoreTestCase: XCTestCase {
    var root: URL!
    var trashFolder: URL!

    struct FolderTrash: TrashService {
        let folder: URL
        func moveToTrash(_ url: URL) throws -> URL {
            let target = folder.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    struct NoApps: RunningApplications {
        func isRunning(_ bundleIdentifier: String) -> Bool { false }
    }

    actor Log<Value: Sendable> {
        private(set) var values: [Value] = []
        func add(_ value: Value) { values.append(value) }
    }

    /// The real answers, until a test changes them.
    final class Disk: VolumeIdentifying, @unchecked Sendable {
        private let lock = NSLock()
        private var answer: ((URL) -> String?)?
        func become(_ answer: @escaping (URL) -> String?) { lock.withLock { self.answer = answer } }
        func volumeID(of url: URL) -> String? {
            guard let answer = lock.withLock({ answer }) else { return SystemVolumeIdentity().volumeID(of: url) }
            return answer(url)
        }
    }

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "ArinSafety-\(UUID().uuidString)")
        root = base.appending(path: "tree", directoryHint: .isDirectory)
        trashFolder = base.appending(path: "trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        try write("Work/Downloads/Tool.dmg", 2_500)
        try write("Work/Library/Caches/com.example.video/deep/v.cache", 3_000)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    // MARK: Helpers

    func url(_ path: String) -> URL { root.appending(path: path, directoryHint: .notDirectory) }

    func write(_ path: String, _ size: Int, byte: UInt8 = 0) throws {
        try FileManager.default.createDirectory(at: url(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: byte, count: size).write(to: url(path))
    }

    func names(_ folder: String) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: url(folder).path))
    }

    func moveToTrash(volumes: any VolumeIdentifying = SystemVolumeIdentity()) async throws -> CleanupResult {
        let request = ScanRequest(roots: [root], largeFileThreshold: 1_000_000, discoverProjects: true)
        let report = await FileScanEngine().start(request).report
        let plan = try await CleanupPlanner(request: request, apps: NoApps())
            .plan(report, selection: Set(ScanReport.countable(report.items).map(\.id)))
        return await CleanupSession(plan: plan, request: request, mode: .moveToTrash, apps: NoApps(),
                                    trash: FolderTrash(folder: trashFolder), volumes: volumes).result
    }

    /// "Tool.dmg" is a file, "com.example.video" a folder.
    func trashed(_ name: String = "Tool.dmg") async throws -> TrashRecord {
        let moved = try await moveToTrash().trashed
        return try XCTUnwrap(moved.first { $0.original.lastPathComponent == name })
    }

    func isInTrash(_ record: TrashRecord) -> Bool {
        guard case let .success(entry) = ScanEntry.read(record.trashed) else { return false }
        return entry.inode == UInt64(record.item.id.rawValue.split(separator: ":").last ?? "")
    }

    func restore(_ record: TrashRecord, _ choice: RestoreDecision.Choice = .keepBoth) async -> RestoreOutcome.Status? {
        await TrashRestorer().restore([record]) { _ in RestoreDecision(choice: choice) }.outcomes.first?.status
    }

    /// Another folder takes the place of Downloads; the old one stays elsewhere.
    func recreateDownloads() throws {
        try FileManager.default.moveItem(at: url("Work/Downloads"), to: url("Work/Eski"))
        try FileManager.default.createDirectory(at: url("Work/Downloads"), withIntermediateDirectories: false)
    }
}
