import XCTest
@testable import Arin

/// Synthetic data only; nothing is read from the disk.
final class DiskMapTests: XCTestCase {
    private let gb: Int64 = 1_000_000_000

    private func volume(system: Int64 = 0) -> DiskVolume {
        DiskVolume(volumeID: "V", name: "HD", capacity: 1_000, available: 400, system: system)
    }

    private func url(_ path: String) -> URL { URL(filePath: "/Users/ornek/" + path) }
    private func size(_ value: Int64) -> DiskSize { DiskSize(logical: value * 2, allocated: value) }

    private func sample(_ scenario: SampleDiskMapEngine.Scenario) async -> DiskMap {
        await SampleDiskMapEngine(scenario: scenario, stepDelay: .zero).start(DiskMapRequest()).map
    }

    private func allNodes(_ map: DiskMap) -> [DiskNode] {
        var stack = map.roots, result: [DiskNode] = []
        while let node = stack.popLast() {
            result.append(node)
            stack += map.children(of: node.id)
        }
        return result
    }

    private func node(_ name: String, in map: DiskMap) throws -> DiskNode {
        try XCTUnwrap(allNodes(map).first { $0.name == name }, name)
    }

    // MARK: Accounting

    func testSummaryFillsCapacity() {
        let normal = DiskSummary(volume: volume(system: 100), categories: [.documents: size(300)])
        XCTAssertEqual(normal.used, 600)
        XCTAssertEqual(normal.unmeasured, 200)
        XCTAssertEqual(normal.sharedExcess, 0)
        XCTAssertEqual(normal.categories.count, DiskCategory.allCases.count)

        let excess = DiskSummary(volume: volume(system: 100), categories: [.documents: size(550)])
        XCTAssertEqual(excess.unmeasured, 0)
        XCTAssertEqual(excess.sharedExcess, 50)
    }

    func testFolderSizesCountsAndOrder() throws {
        var builder = DiskMapBuilder(volume: volume())
        let home = builder.add("ornek", at: url(""))
        let small = builder.add("a", at: url("a"), in: home)
        builder.add("x", at: url("a/x"), in: small, kind: .file, size: size(10))
        builder.add("rest", at: nil, in: small, kind: .smallFiles, size: size(5), items: 7)
        builder.add("b", at: url("b"), in: home, size: size(40), items: 21)
        let map = builder.finish(.completed)

        let root = try XCTUnwrap(map.roots.first)
        XCTAssertEqual(root.size, size(55))
        XCTAssertEqual(root.itemCount, 1 + 1 + 7 + 1 + 20)              // a, x, seven files, b, its contents
        XCTAssertEqual(root.itemCount + 1, builder.processedItems)
        XCTAssertEqual(map.children(of: root.id).map(\.name), ["b", "a"])
        XCTAssertEqual(map.children(of: root.id, limit: 1).map(\.name), ["b"])
        let file = try node("x", in: map)
        XCTAssertEqual(map.path(to: file.id).map(\.name), ["ornek", "a", "x"])
        XCTAssertEqual(map.children(of: file.id), [])
        XCTAssertNil(map.node(.init(rawValue: 99)))
        XCTAssertEqual(map.children(of: .init(rawValue: 99)), [])
    }

    func testCategoryEntriesSeparateTotalFromShare() throws {
        var builder = DiskMapBuilder(volume: volume())
        let tools = builder.add("tools", at: url("tools"), category: .developer, size: size(1))
        let docs = builder.add("docs", at: url("tools/docs"), in: tools, category: .documents, size: size(10))
        builder.add("node_modules", at: url("tools/docs/node_modules"), in: docs, category: .developer, size: size(100))
        let map = builder.finish(.completed)

        let developer = map.top(in: .developer)
        XCTAssertEqual(developer.map(\.node.name), ["node_modules", "tools"])       // by share, not by total
        XCTAssertEqual(developer.map(\.categorySize), [size(100), size(1)])
        XCTAssertEqual(developer.map(\.node.size), [size(100), size(111)])
        let documents = try XCTUnwrap(map.top(in: .documents).first)
        XCTAssertEqual(documents.node.size, size(110))
        XCTAssertEqual(documents.categorySize, size(10))
        XCTAssertEqual(map.top(in: .developer, limit: 1).count, 1)
        XCTAssertEqual(map.top(in: .applications).count, 0)
    }

    // MARK: Access and protection

    func testDeniedFolderMakesFoldersAbovePartial() throws {
        var builder = DiskMapBuilder(volume: volume())
        let home = builder.add("ornek", at: url(""))
        let library = builder.add("Library", at: url("Library"), in: home)
        builder.add("Mail", at: url("Library/Mail"), in: library, access: .denied)
        builder.add("Music", at: url("Music"), in: home, size: size(1))
        let map = builder.finish(.completed)
        XCTAssertEqual(try node("Mail", in: map).access, .denied)
        XCTAssertEqual(try node("Library", in: map).access, .partial)
        XCTAssertEqual(try node("ornek", in: map).access, .partial)
        XCTAssertEqual(try node("Music", in: map).access, .complete)
        XCTAssertEqual(map.issues, [ScanIssue(kind: .permissionDenied, location: url("Library/Mail"))])
    }

    func testProtectedFolderIsMeasuredButNeverOpened() throws {
        var builder = DiskMapBuilder(volume: volume())
        let secret = builder.add("Arşiv", at: url("Arşiv"), category: .documents, isProtected: true)
        let inner = builder.add("Gizli", at: url("Arşiv/Gizli"), in: secret, size: size(30), items: 5)
        builder.add("node_modules", at: url("Arşiv/Gizli/node_modules"), in: inner, category: .developer, size: size(20))
        builder.add("Kapalı", at: url("Arşiv/Gizli/Kapalı"), in: inner, access: .denied)
        builder.report(ScanIssue(kind: .permissionDenied, location: url("Arşiv/Gizli/Kapalı 2")), in: inner)
        let map = builder.finish(.completed)

        XCTAssertEqual(allNodes(map).map(\.name), ["Arşiv"])
        let node = try XCTUnwrap(map.roots.first)
        XCTAssertTrue(node.isProtected)
        XCTAssertEqual(node.childCount, 0)
        XCTAssertEqual(node.size, size(50))
        XCTAssertEqual(node.itemCount, 7)
        XCTAssertEqual(node.access, .partial)
        XCTAssertEqual(map.summary.categories[.documents], size(50))
        XCTAssertEqual(map.summary.categories[.developer], .zero)
        XCTAssertEqual(map.issues, [ScanIssue(kind: .permissionDenied, location: url("Arşiv"))])
    }

    func testProtectedFolderWithoutLocationNeverRevealsWhatIsInside() throws {
        var builder = DiskMapBuilder(volume: volume())
        let home = builder.add("ornek", at: url(""))
        let nested = builder.add("Arşiv", at: nil, in: home, isProtected: true)
        let alone = builder.add("Kasa", at: nil, isProtected: true)
        for (parent, folder) in [(nested, "Arşiv"), (alone, "Kasa")] {
            builder.add("Gizli", at: url(folder + "/Gizli"), in: parent, access: .denied)
            builder.report(ScanIssue(kind: .readFailed, location: url(folder + "/Gizli 2")), in: parent)
        }
        let map = builder.finish(.completed)
        XCTAssertFalse(map.issues.contains { $0.location.path(percentEncoded: false).contains("Gizli") })
        // The nearest folder above that has a location stands in; without one there is no issue.
        XCTAssertEqual(map.issues, [ScanIssue(kind: .permissionDenied, location: url("")),
                                    ScanIssue(kind: .readFailed, location: url(""))])
        XCTAssertEqual(try node("Arşiv", in: map).access, .partial)
        XCTAssertEqual(try node("Kasa", in: map).access, .partial)
    }

    // MARK: Sample engine

    func testEverySampleScenarioIsConsistent() async throws {
        for scenario in SampleDiskMapEngine.Scenario.allCases {
            let map = await sample(scenario)
            let summary = map.summary
            let measured = DiskCategory.allCases.reduce(0) { $0 + summary.categories[$1]!.allocated }
            XCTAssertEqual(summary.available + summary.system + measured + summary.unmeasured - summary.sharedExcess,
                           summary.capacity, scenario.rawValue)
            XCTAssertEqual(map.roots.reduce(0) { $0 + $1.size.allocated }, measured, scenario.rawValue)
            for category in DiskCategory.allCases {
                XCTAssertEqual(map.top(in: category).reduce(.zero) { $0 + $1.categorySize },
                               summary.categories[category], scenario.rawValue)
            }
            for node in allNodes(map) {
                let children = map.children(of: node.id)
                XCTAssertEqual(children.count, node.childCount)
                XCTAssertTrue(children.allSatisfy { $0.parentID == node.id })
                XCTAssertLessThanOrEqual(children.reduce(0) { $0 + $1.size.allocated }, node.size.allocated)
                if node.isProtected { XCTAssertEqual(children, []) }
            }
        }
    }

    func testNormalSampleMatchesDesign() async throws {
        let map = await sample(.normal)
        XCTAssertEqual(map.completion, .completed)
        XCTAssertEqual(map.summary.capacity, 512 * gb)
        XCTAssertEqual(map.summary.used, 384 * gb)
        XCTAssertEqual(map.summary.available, 128 * gb)
        XCTAssertEqual(map.summary.system, 24 * gb)
        XCTAssertEqual(map.summary.unmeasured, 0)
        XCTAssertEqual(DiskCategory.allCases.map { map.summary.categories[$0]!.allocated / gb }, [128, 96, 88, 48])
        XCTAssertEqual(map.issues, [])
        XCTAssertTrue(allNodes(map).allSatisfy { $0.access == .complete && !$0.isProtected })
        let documents = try XCTUnwrap(map.top(in: .documents).first)
        XCTAssertEqual(documents.node.name, "Documents")
        XCTAssertEqual(documents.node.size.allocated, 42 * gb)
        XCTAssertEqual(documents.categorySize.allocated, 36 * gb)
        XCTAssertEqual(try node("Konser.mov", in: map).size, DiskSize(logical: 5 * gb, allocated: 0))
        XCTAssertTrue(try node("Kurulum kopyası.dmg", in: map).linkedElsewhere)
    }

    func testSpecialSamples() async throws {
        let denied = await sample(.accessDenied)
        XCTAssertEqual(try node("Containers", in: denied).access, .denied)
        XCTAssertEqual(denied.summary.unmeasured, 8 * gb)
        XCTAssertEqual(denied.issues.count, 1)

        let protected = await sample(.protectedFolder)
        let archive = try node("Aile Arşivi", in: protected)
        XCTAssertTrue(archive.isProtected)
        XCTAssertEqual(archive.size.allocated, 18 * gb)
        XCTAssertFalse(allNodes(protected).contains { $0.name == "2024" })
        XCTAssertEqual(protected.summary.unmeasured, 0)

        let unmeasured = await sample(.unmeasured)
        XCTAssertEqual(unmeasured.completion, .completed)
        XCTAssertEqual(unmeasured.roots.map(\.name), ["Applications", "Library"])
        XCTAssertEqual(unmeasured.summary.unmeasured, 213 * gb)

        let shared = await sample(.sharedExcess)
        XCTAssertEqual(shared.summary.sharedExcess, 30 * gb)
        XCTAssertEqual(shared.summary.unmeasured, 0)

        let cancelled = await sample(.cancelled)
        XCTAssertEqual(cancelled.completion, .cancelled)
        XCTAssertGreaterThan(cancelled.summary.unmeasured, 0)
        XCTAssertTrue(allNodes(cancelled).contains { $0.access == .partial })
    }

    // MARK: Session

    func testProgressOnlyGrowsAndFinishedIsLast() async throws {
        let session = SampleDiskMapEngine(stepDelay: .zero).start(DiskMapRequest())
        var items = 0, progress = 0
        var measured: Int64 = 0
        var finished: DiskMap?
        for await event in session.events {
            XCTAssertNil(finished)
            switch event {
            case let .progress(step):
                progress += 1
                let sum = step.summary.categories.values.reduce(0) { $0 + $1.allocated }
                XCTAssertGreaterThan(step.processedItems, items)
                XCTAssertGreaterThanOrEqual(sum, measured)
                items = step.processedItems
                measured = sum
            case let .finished(map): finished = map
            }
        }
        XCTAssertGreaterThan(progress, 0)
        let map = await session.map
        XCTAssertEqual(finished?.id, map.id)
        XCTAssertEqual(finished?.summary.used, 384 * gb)
    }

    func testCancelReturnsPartialMap() async throws {
        let session = SampleDiskMapEngine(stepDelay: .seconds(60)).start(DiskMapRequest())
        var finished: DiskMap?
        for await event in session.events {
            switch event {
            case .progress: await session.cancel()
            case let .finished(map): finished = map
            }
        }
        let map = try XCTUnwrap(finished)
        XCTAssertEqual(map.completion, .cancelled)
        XCTAssertEqual(map.roots.first?.access, .partial)
        XCTAssertEqual(map.summary.unmeasured, 360 * gb)
    }

    func testCancelDuringLastDelayIsNotReportedAsCompleted() async throws {
        // Held in a variable: a released session stops.
        let counting = SampleDiskMapEngine(scenario: .unmeasured, stepDelay: .zero).start(DiskMapRequest())
        var steps = 0
        for await event in counting.events {
            if case .progress = event { steps += 1 }
        }
        let complete = await counting.map
        XCTAssertEqual(complete.completion, .completed)

        let session = SampleDiskMapEngine(scenario: .unmeasured, stepDelay: .milliseconds(250)).start(DiskMapRequest())
        var seen = 0
        var finished: DiskMap?
        for await event in session.events {
            switch event {
            case .progress:
                seen += 1
                if seen == steps { await session.cancel() }
            case let .finished(map): finished = map
            }
        }
        XCTAssertEqual(seen, steps)
        XCTAssertEqual(finished?.completion, .cancelled)
    }
}
