import XCTest
@testable import Arin

final class BeeGuideTests: XCTestCase {
    private func example(_ scenario: SampleDiskMapEngine.Scenario) async -> DiskMap {
        let session = SampleDiskMapEngine(scenario: scenario, stepDelay: .zero).start(DiskMapRequest())
        return await session.map
    }

    func testSearchRoutesAcrossAllScenarios() async {
        for scenario in SampleDiskMapEngine.Scenario.allCases {
            let map = await example(scenario)
            let hits = MapHit.all(in: map)
            XCTAssertEqual(Set(hits.map(\.id)).count, hits.count)
            for hit in hits {
                let layout = HoneyLayout(summary: map.summary, map: map, path: hit.path)
                XCTAssertEqual(layout.groups[hit.index].node?.id, hit.id)
            }
        }
    }

    func testProtectedFoldersHideChildren() async {
        let hits = MapHit.all(in: await example(.protectedFolder))
        XCTAssertEqual(MapFilter(protectedOnly: true).results(hits).map { $0.node.name }, ["Aile Arşivi"])
        XCTAssertFalse(hits.contains { ["2024","2025"].contains($0.node.name) })
    }

    func testCombinedFiltersAndSorting() async {
        let hits = MapHit.all(in: await example(.normal))
        let filter = MapFilter(text: "derived", category: .developer, minimum: 20)
        XCTAssertEqual(filter.results(hits).map { $0.node.name }, ["DerivedData"])
        XCTAssertTrue(MapFilter(text: "Derived", category: .documents).results(hits).isEmpty)
        let values = MapFilter(minimum: 10, order: .small).results(hits).map { $0.node.size.allocated }
        XCTAssertFalse(values.isEmpty)
        XCTAssertEqual(values, values.sorted())
        XCTAssertTrue(values.allSatisfy { $0 >= 10_000_000_000 })
    }

    func testNoSizeInferenceWhenDenied() async {
        let hits = MapHit.all(in: await example(.accessDenied))
        XCTAssertTrue(hits.contains { $0.node.access == .denied })
        XCTAssertFalse(MapFilter(minimum: 1).results(hits).contains { $0.node.access == .denied })
    }

    func testTalkFrequency() {
        XCTAssertFalse(BeeTalk.quiet.speaks(important: true))
        XCTAssertFalse(BeeTalk.important.speaks(important: false))
        XCTAssertTrue(BeeTalk.important.speaks(important: true))
        XCTAssertTrue(BeeTalk.frequent.speaks(important: false))
    }

    @MainActor func testJarUsesOnlyMeasuredGains() async {
        XCTAssertEqual(HistoryJar.level(nil), 0)
        XCTAssertEqual(HistoryJar.level(-500), 0)
        XCTAssertEqual(HistoryJar.level(0), 0)
        XCTAssertEqual(HistoryJar.level(1), 1)
        XCTAssertEqual(HistoryJar.level(1_000_000_000), 6)
        XCTAssertEqual(HistoryJar.level(.max), 12)
        for i in 0...12 {
            XCTAssertNotNil(Bundle.assets.url(forResource: "level\(i)", withExtension: "png", subdirectory: "Honey"))
        }
    }

    @MainActor func testSelectedDayDoesNotFallBackToToday() async {
        let now = Date()
        let days = HistoryPoint.demoDays(HistoryDisplay.example(at: now).day)
        XCTAssertEqual(HistoryTrend.measurement(in: days, for: now)?.difference, 4_200_000_000)
        let missing = Calendar.current.date(byAdding: .day, value: -11, to: now)!
        XCTAssertNil(HistoryTrend.measurement(in: days, for: missing))
    }
}
