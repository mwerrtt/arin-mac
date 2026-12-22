import Foundation

/// The checks themselves. Each one builds its own files, runs the real service on
/// them and throws when the answer is not the expected one.
struct SelfTestChecks: Sendable {
    /// Makes a scanner that asks `volumes` for disks. The second argument is called
    /// after each folder is listed.
    typealias Scanner = @Sendable (_ volumes: any VolumeIdentifying, _ didList: (@Sendable (URL) -> Void)?) -> any ScanEngine

    /// Stands in for a disk that cannot be identified or was swapped.
    private struct Disks: VolumeIdentifying {
        let answer: @Sendable (URL) -> String?
        func volumeID(of url: URL) -> String? { answer(url) }
    }

    let files: SelfTestWorkspace
    let scanner: Scanner

    private static let threshold: Int64 = 5_000

    func run(_ check: SelfTestID) async throws {
        switch check {
        case .scanFindsCandidates: try await scanFindsCandidates()
        case .scanProtectsItems: try await scanProtectsItems()
        case .scanIgnoresLinks: try await scanIgnoresLinks()
        case .scanStopsOnCancel: try await scanStopsOnCancel()
        case .dryRunChangesNothing: try await dryRunChangesNothing()
        case .planSkipsChangedItems: try await planSkipsChangedItems()
        case .planHonoursNewProtection: try await planHonoursNewProtection()
        case .planRefusesPartialScan: try await planRefusesPartialScan()
        case .runSkipsLateChanges: try await runSkipsLateChanges()
        case .cleanupSkipsUnverifiedDisk: try await cleanupSkipsUnverifiedDisk()
        case .historySurvivesRelaunch: try await historySurvivesRelaunch()
        case .historyMarksInterruptedRun: try await historyMarksInterruptedRun()
        case .historySetsDamagedFileAside: try await historySetsDamagedFileAside()
        case .historyHoldsNoNames: try await historyHoldsNoNames()
        case .mapFillsCapacity: try mapFillsCapacity()
        case .mapHidesProtectedContents: try mapHidesProtectedContents()
        }
    }

    // MARK: Helpers

    private func expect(_ condition: Bool, _ expectation: StaticString) throws {
        guard condition else { throw SelfTestFailure.unexpected(expectation) }
    }

    private func request(excluded: [String] = []) throws -> ScanRequest {
        ScanRequest(roots: [try files.url("tree")], excluded: try excluded.map(files.url),
                    largeFileThreshold: Self.threshold, discoverProjects: true)
    }

    private func scan(_ request: ScanRequest,
                      volumes: any VolumeIdentifying = SystemVolumeIdentity()) async throws -> ScanReport {
        let report = await scanner(volumes, nil).start(request).report
        try expect(report.completion == .completed, "the scan completes")
        return report
    }

    private func plan(_ report: ScanReport, _ request: ScanRequest,
                      volumes: any VolumeIdentifying = SystemVolumeIdentity()) async throws -> CleanupPlan {
        let selection = Set(ScanReport.countable(report.items).map(\.id))
        return try await CleanupPlanner(request: request, volumes: volumes).plan(report, selection: selection)
    }

    private func names(_ items: [ScanItem]) -> Set<String> { Set(items.map(\.location.lastPathComponent)) }

    private func reasons(_ skipped: [CleanupSkip]) -> [String: CleanupSkipReason] {
        Dictionary(skipped.map { ($0.location?.lastPathComponent ?? "", $0.reason) }, uniquingKeysWith: { a, _ in a })
    }

    /// Installers have no owner app, so an app that happens to be open changes nothing.
    private func writeInstallers(_ names: String...) throws {
        for (index, name) in names.enumerated() { try files.write("tree/Downloads/\(name)", 1_000 + index) }
    }

    // MARK: Scan

    private func scanFindsCandidates() async throws {
        struct Found: Hashable {
            let name: String, category: ScanCategory, risk: ScanRisk, size: Int64
        }
        try files.write("tree/Library/Caches/Homebrew/a", 1_500)
        try files.write("tree/Library/Caches/org.example.unknown/b", 3_000)
        try files.write("tree/Downloads/Tool.dmg", 2_500)
        try files.write("tree/Projects/web/package.json", 20)
        try files.write("tree/Projects/web/node_modules/x.js", 1_200)
        try files.write("tree/Documents/notes.txt", 10)
        try files.write("tree/big.bin", 8_000)
        let report = try await scan(request())
        let found = report.items.map {
            Found(name: $0.location.lastPathComponent, category: $0.category, risk: $0.risk, size: $0.logicalSize)
        }
        try expect(found.count == 5 && Set(found) == [
            Found(name: "Homebrew", category: .cache, risk: .low, size: 1_500),
            Found(name: "org.example.unknown", category: .cache, risk: .review, size: 3_000),
            Found(name: "Tool.dmg", category: .installer, risk: .review, size: 2_500),
            Found(name: "node_modules", category: .developer, risk: .review, size: 1_200),
            Found(name: "big.bin", category: .largeFile, risk: .review, size: 8_000)
        ], "exactly the known candidates are listed, with their sizes")
        try expect(report.total.logicalSize == 16_200, "the total is the sum of the candidates")
        try expect(report.recommended.logicalSize == 1_500, "only the known cache is recommended")
    }

    /// Everything here is large enough to be listed if a protection rule failed.
    private func scanProtectsItems() async throws {
        try files.write("tree/VMs/Box.utm/disk", 6_000)
        try files.write("tree/Projects/repo/.git/objects", 7_000)
        try files.write("tree/Library/Mail/messages", 9_000)
        try files.write("tree/Library/Containers/org.example/data", 9_000)
        try files.write("tree/Private/family.dmg", 9_000)
        let report = try await scan(request(excluded: ["tree/Private"]))
        try expect(names(report.items) == ["Box.utm", ".git", "Mail"], "only the protected folders are listed")
        try expect(report.items.allSatisfy { $0.risk == .protected }, "protected folders are marked as protected")
        try expect(ScanReport.countable(report.items).isEmpty && report.total == .zero, "nothing protected is selectable")
    }

    private func scanIgnoresLinks() async throws {
        try files.write("outside/big.bin", 8_000)
        try files.write("tree/notes.txt", 10)
        try files.link("tree/file-link.dmg", to: "outside/big.bin")
        try files.link("tree/folder-link", to: "outside")
        let report = try await scan(request())
        try expect(report.items.isEmpty, "links are not followed")
    }

    private func scanStopsOnCancel() async throws {
        try files.write("tree/Downloads/Tool.dmg", 2_500)
        // Holds the scan at its first folder until it is cancelled, then stays open.
        let gate = DispatchSemaphore(value: 0)
        let session = scanner(SystemVolumeIdentity()) { _ in
            _ = gate.wait(timeout: .now() + 5)
            gate.signal()
        }.start(try request())
        await session.cancel()
        gate.signal()
        let report = await session.report
        try expect(report.completion == .cancelled, "a cancelled scan is never reported as complete")
    }

    // MARK: Cleanup

    private func dryRunChangesNothing() async throws {
        try writeInstallers("A.dmg", "B.dmg")
        try files.write("tree/Library/Caches/Homebrew/a", 1_500)
        let before = try files.snapshot()
        let request = try request()
        let plan = try await plan(scan(request), request)
        try expect(plan.entries.count == 3 && plan.skipped.isEmpty, "unchanged items are planned")
        let result = await CleanupRunner(request: request).run(plan, mode: .dryRun)
        try expect(result.outcomes.count == 3 && result.outcomes.allSatisfy { $0.status == .wouldMoveToTrash },
                   "every planned item passes the dry run")
        try expect(result.estimate == plan.estimate, "the dry run and the plan agree on the size")
        try expect(try files.snapshot() == before, "scan, plan and dry run change no file")
    }

    private func planSkipsChangedItems() async throws {
        try writeInstallers("Same.dmg", "Changed.dmg", "Replaced.dmg", "Gone.dmg")
        let request = try request()
        let report = try await scan(request)
        try files.write("tree/Downloads/Changed.dmg", 1_700)
        try files.replace("tree/Downloads/Replaced.dmg")
        try files.delete("tree/Downloads/Gone.dmg")
        let plan = try await plan(report, request)
        try expect(names(plan.entries.map(\.item)) == ["Same.dmg"], "only the unchanged item is planned")
        try expect(reasons(plan.skipped) == ["Changed.dmg": .modified, "Replaced.dmg": .identityChanged,
                                             "Gone.dmg": .missing], "every changed item is skipped for the right reason")
    }

    private func planHonoursNewProtection() async throws {
        try writeInstallers("Free.dmg", "Private.dmg")
        let report = try await scan(request())
        let plan = try await plan(report, request(excluded: ["tree/Downloads/Private.dmg"]))
        try expect(names(plan.entries.map(\.item)) == ["Free.dmg"], "the other item is still planned")
        try expect(reasons(plan.skipped) == ["Private.dmg": .nowExcluded], "an item protected after the scan is skipped")
    }

    private func planRefusesPartialScan() async throws {
        try writeInstallers("A.dmg")
        let request = try request()
        let report = try await scan(request)
        for completion in [ScanReport.Completion.cancelled, .failed] {
            let partial = ScanReport(sessionID: report.sessionID, items: report.items, issues: [],
                                     completion: completion, elapsed: .zero)
            do {
                _ = try await plan(partial, request)
            } catch CleanupError.incompleteScan(completion) {
                continue
            }
            throw SelfTestFailure.unexpected("a partial scan cannot be planned")
        }
    }

    private func runSkipsLateChanges() async throws {
        try writeInstallers("Same.dmg", "Late.dmg")
        let request = try request()
        let plan = try await plan(scan(request), request)
        try expect(plan.entries.count == 2, "unchanged items are planned")
        try files.rewriteQuietly("tree/Downloads/Late.dmg")
        let result = await CleanupRunner(request: request).run(plan, mode: .dryRun)
        try expect(reasons(result.skipped) == ["Late.dmg": .modified],
                   "a change after planning is noticed, even with the old size and date")
        try expect(result.outcomes.filter { $0.status == .wouldMoveToTrash }.count == 1, "the other item continues")
    }

    /// Only the answers about the disk are made up; the files stay as they are.
    private func cleanupSkipsUnverifiedDisk() async throws {
        try writeInstallers("Known.dmg", "Unread.dmg", "Blank.dmg", "Other.dmg")
        let request = try request()
        let unknown = try await scan(request, volumes: Disks { _ in nil })
        try expect(unknown.items.count == 4, "items on an unidentified disk are still listed")
        try expect(ScanReport.countable(unknown.items).isEmpty && unknown.total == .zero,
                   "items on an unidentified disk are not selectable")

        let report = try await scan(request)
        let changed = Disks { url in
            switch url.lastPathComponent {
            case "Unread.dmg": nil
            case "Blank.dmg": " "
            case "Other.dmg": "another-disk"
            default: SystemVolumeIdentity().volumeID(of: url)
            }
        }
        let expected: [String: CleanupSkipReason] = ["Unread.dmg": .volumeIdentityUnavailable,
                                                     "Blank.dmg": .volumeIdentityUnavailable,
                                                     "Other.dmg": .volumeIdentityChanged]
        let partial = try await plan(report, request, volumes: changed)
        try expect(reasons(partial.skipped) == expected && names(partial.entries.map(\.item)) == ["Known.dmg"],
                   "planning skips only the items whose disk is uncertain")

        let full = try await plan(report, request)
        try expect(full.entries.count == 4, "items on a known disk are planned")
        let result = await CleanupRunner(request: request, volumes: changed).run(full, mode: .dryRun)
        try expect(reasons(result.skipped) == expected, "the last check skips an item whose disk became uncertain")
        try expect(names(result.outcomes.filter { $0.status == .wouldMoveToTrash }.map(\.item)) == ["Known.dmg"],
                   "the other item continues")
    }

    // MARK: History. A store of its own: the user's history is never opened.

    private func openStore() throws -> HistoryStore {
        HistoryStore(folder: try files.url("history"), retentionDays: { 90 })
    }

    private func sampleItem(_ name: String) throws -> ScanItem {
        ScanItem(id: .init("self-test:\(name)"), location: try files.url("tree/\(name)"), parentID: nil,
                 category: .installer, logicalSize: 1_000, allocatedSize: 4_096, modified: nil,
                 risk: .review, reason: .installerImage)
    }

    private func historySurvivesRelaunch() async throws {
        let store = try openStore()
        let run = try await store.begin([sampleItem("a"), sampleItem("b")], volumes: ["self-test"])
        try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)
        try await store.record(.skipped(.modified), for: run.items[1].id, in: run.id)
        try await store.finish(run.id, freeSpaceChange: 0)
        let before = await store.runs()
        let after = try await openStore().runs()
        try expect(after == before, "a new store reads what was saved")
        try expect(after.first?.state == .completed && after.first?.moved.count == 1, "the outcomes are kept")
    }

    private func historyMarksInterruptedRun() async throws {
        let store = try openStore()
        let run = try await store.begin([sampleItem("a"), sampleItem("b")], volumes: [])
        try await store.record(.movedToTrash, for: run.items[0].id, in: run.id)
        let saved = try await openStore().runs().first
        try expect(saved?.state == .interrupted, "an unfinished cleanup is marked as interrupted")
        try expect(saved?.items.map(\.status) == [.movedToTrash, .unknown], "an unknown outcome is not guessed")
    }

    private func historySetsDamagedFileAside() async throws {
        try files.write("history/summary.json", 64, byte: 1)
        let store = try openStore()
        let issue = await store.issue()
        try expect(issue == .damaged, "a damaged file is reported")
        let kept = try FileManager.default.contentsOfDirectory(atPath: files.url("history").path(percentEncoded: false))
        try expect(kept.contains { $0.hasPrefix("summary.corrupt-") }, "a damaged file is kept, not deleted")
        let run = try await store.begin([], volumes: [])
        try await store.finish(run.id)
        let runs = try await openStore().runs()
        try expect(runs.map(\.id) == [run.id], "a new history works after that")
    }

    private func historyHoldsNoNames() async throws {
        let store = try openStore()
        _ = try await store.begin([sampleItem("SecretName")], volumes: [])
        let saved = try String(contentsOf: files.url("history/summary.json"), encoding: .utf8)
        try expect(!saved.contains("SecretName") && !saved.contains("tree"), "no file name or path is saved")
    }

    // MARK: Disk map. In memory only.

    private let volume = DiskVolume(volumeID: nil, name: "Test", capacity: 1_000, available: 300, purgeable: 50, system: 100)

    private func mapFillsCapacity() throws {
        var builder = DiskMapBuilder(volume: volume)
        builder.add("Applications", at: nil, category: .applications, size: DiskSize(logical: 180, allocated: 200))
        let home = builder.add("Home", at: nil, category: .documents)
        builder.add("Film", at: nil, in: home, kind: .file, size: DiskSize(logical: 90, allocated: 100))
        builder.add("Code", at: nil, in: home, category: .developer, size: DiskSize(logical: 40, allocated: 50))
        let map = builder.finish(.completed)
        let summary = map.summary
        let measured = summary.categories.values.reduce(0) { $0 + $1.allocated }
        try expect(measured == 350 && summary.unmeasured == 250 && summary.sharedExcess == 0,
                   "space that was not measured is shown as such")
        try expect(summary.available + summary.system + measured + summary.unmeasured == summary.capacity,
                   "the parts fill the capacity")
        try expect(map.roots.map(\.size.allocated) == [200, 150], "a folder holds everything inside it")
        try expect(DiskCategory.allCases.allSatisfy { category in
            map.top(in: category).reduce(DiskSize.zero) { $0 + $1.categorySize } == summary.categories[category]
        }, "the folders of a category add up to it")
    }

    private func mapHidesProtectedContents() throws {
        let place = URL(filePath: "/self-test/Protected")
        var builder = DiskMapBuilder(volume: volume)
        let folder = builder.add("Protected", at: place, category: .documents, isProtected: true)
        builder.add("Secret", at: place.appending(path: "Secret"), in: folder, size: DiskSize(logical: 60, allocated: 80))
        builder.add("Closed", at: place.appending(path: "Closed"), in: folder, access: .denied)
        let map = builder.finish(.completed)
        try expect(map.roots.count == 1 && map.roots[0].size.allocated == 80, "a protected folder is measured")
        try expect(map.children(of: folder).isEmpty, "its contents are not in the map")
        try expect(map.issues.allSatisfy { $0.location == place }, "an error inside it names only the folder")
    }
}
