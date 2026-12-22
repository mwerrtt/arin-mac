import XCTest
@testable import Arin

final class HoneycombTests: XCTestCase {
    private func sample(_ scenario: SampleDiskMapEngine.Scenario) async -> DiskMap {
        let session = SampleDiskMapEngine(scenario: scenario, stepDelay: .zero).start(DiskMapRequest())
        return await session.map
    }

    func testAllScenariosAndProgressPreserveCapacity() async {
        for scenario in SampleDiskMapEngine.Scenario.allCases {
            let session = SampleDiskMapEngine(scenario: scenario, stepDelay: .zero).start(DiskMapRequest())
            for await event in session.events {
                let layout: HoneyLayout
                switch event {
                case .progress(let p): layout = HoneyLayout(summary: p.summary, map: nil)
                case .finished(let map): layout = HoneyLayout(summary: map.summary, map: map)
                }
                XCTAssertEqual(layout.total, 512)
                XCTAssertEqual(layout.cells.count, 128)
                XCTAssertEqual(layout.shares.reduce(0,+), 1, accuracy: 0.0001)
                for i in layout.groups.indices {
                    let count = layout.cells.filter { $0.category == i }.count
                    XCTAssertLessThan(abs(Double(count) - layout.shares[i] * 128), 1)
                    if count > 0 { XCTAssertEqual(layout.center(i).category, i) }
                }
            }
        }
    }

    func testEveryVisibleBranchCanBeNavigated() async {
        for scenario in SampleDiskMapEngine.Scenario.allCases {
            let map = await sample(scenario)
            func check(_ path: [Int]) {
                let layout = HoneyLayout(summary: map.summary, map: map, path: path)
                XCTAssertFalse(layout.groups.isEmpty)
                XCTAssertEqual(layout.names.count, path.count + 1)
                for (i, group) in layout.groups.enumerated() where group.canOpen {
                    XCTAssertFalse(group.node?.isProtected == true)
                    check(path + [i])
                }
            }
            check([])
        }
    }

    func testCategoryAndFolderHaveDistinctTotals() async throws {
        let map = await sample(.normal)
        let documents = HoneyLayout(summary: map.summary, map: map, path: [1])
        XCTAssertEqual(documents.total, 96)
        let i = try XCTUnwrap(documents.groups.firstIndex { $0.id == "Documents" })
        XCTAssertEqual(documents.groups[i].gb, 36)
        let folder = HoneyLayout(summary: map.summary, map: map, path: [1,i])
        XCTAssertEqual(folder.total, 42)
        XCTAssertEqual(folder.names, ["Macintosh HD","Belgeler","Documents"])
    }

    func testProtectedArchiveHasNoChildren() async throws {
        let map = await sample(.protectedFolder)
        let docs = HoneyLayout(summary: map.summary, map: map, path: [1])
        let index = try XCTUnwrap(docs.groups.firstIndex { $0.id == "Documents" })
        let folder = HoneyLayout(summary: map.summary, map: map, path: [1,index])
        let archive = try XCTUnwrap(folder.groups.first { $0.role == .protected })
        XCTAssertEqual(archive.gb, 18)
        XCTAssertFalse(archive.canOpen)
        XCTAssertTrue(archive.children(in: map).isEmpty)
    }

    func testDeniedIsUnknownAndParentIsPartial() async throws {
        let map = await sample(.accessDenied)
        let root = HoneyLayout(summary: map.summary, map: map)
        XCTAssertEqual(root.groups[6].gb, 8)
        let home = try XCTUnwrap(map.roots.first { $0.name == "ornek" })
        let library = try XCTUnwrap(map.children(of: home.id).first { $0.name == "Library" })
        let denied = try XCTUnwrap(map.children(of: library.id).first { $0.access == .denied })
        XCTAssertEqual(HoneyGroup.entry(denied, index: 0).amount, "Erişilemedi")
        XCTAssertTrue(HoneyGroup.entry(library, index: 0).amount.hasPrefix("En az"))
    }

    func testSharedSpaceOnlyScalesVisualShares() async {
        let map = await sample(.sharedExcess)
        let layout = HoneyLayout(summary: map.summary, map: map)
        XCTAssertEqual(layout.groups[1].gb, 126)
        XCTAssertEqual(layout.groups[4].gb, 128)
        XCTAssertEqual(layout.shares[4], 0.25)
        XCTAssertEqual(layout.groups[6].gb, 0)
        XCTAssertLessThan(layout.shares[1], 126.0 / 512)
    }

    func testSpaceGainExample() async {
        let map = await sample(.normal)
        let before = HoneyLayout(summary: map.summary, map: map)
        let after = HoneyLayout(summary: map.summary, map: map, after: true)
        let changed = zip(before.cells, after.cells).filter { $0.category != $1.category }
        XCTAssertEqual(changed.count, 2)
        XCTAssertTrue(changed.allSatisfy { $0.category == 3 && $1.category == 4 })
        XCTAssertEqual(after.groups[4].gb - before.groups[4].gb, 8)
    }
    func testNoOverlappingCells() {
        for cell in HoneyCell.grid {
            for other in HoneyCell.grid where other.id > cell.id {
                XCTAssertGreaterThan(hypot(cell.x-other.x,cell.y-other.y),0.999)
            }
        }
    }
    func testHighlightOnlyTouchesImmediateNeighbors() {
        let grid = HoneyCell.grid
        let counts = grid.map { cell in grid.filter { cell.neighbors($0) }.count }
        XCTAssertEqual(counts.max(), 6)
        XCTAssertTrue(grid.allSatisfy { !$0.neighbors($0) })
        for cell in grid {
            for neighbor in grid where cell.neighbors(neighbor) {
                XCTAssertTrue(neighbor.neighbors(cell))
                XCTAssertEqual(hypot(cell.x-neighbor.x, cell.y-neighbor.y), 1, accuracy: 0.001)
            }
        }
    }
}

extension HoneycombTests {
    func testFirstLaunchShowsMissingCoverage() async {
        let map = await sample(.unmeasured)
        let layout = HoneyLayout(summary: map.summary, map: map)
        XCTAssertEqual(layout.groups[1].amount, "Ölçülmedi")
        XCTAssertEqual(layout.groups[6].gb, 213)
        XCTAssertTrue(layout.approximate)
    }

    func testCancelledSessionKeepsMeasuredValues() async {
        let map = await sample(.cancelled)
        let layout = HoneyLayout(summary: map.summary, map: map)
        XCTAssertEqual(map.completion, .cancelled)
        XCTAssertTrue(layout.groups[0].canOpen)
        XCTAssertTrue(layout.groups[1].pending)
        XCTAssertGreaterThan(layout.groups[6].gb, 0)
    }
}
