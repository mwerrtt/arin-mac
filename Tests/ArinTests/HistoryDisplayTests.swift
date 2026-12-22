import XCTest
@testable import Arin

final class HistoryDisplayTests: XCTestCase {
    func testSignsAndMissingMeasurement() {
        XCTAssertEqual(HistoryDisplay.delta(nil), "—")
        XCTAssertEqual(HistoryDisplay.delta(0), "0 GB")
        XCTAssertEqual(HistoryDisplay.delta(-1_000_000_000), "−1 GB")
        XCTAssertEqual(HistoryDisplay.delta(4_200_000_000), "+4,2 GB")
    }

    func testStoppedExampleCountsOnlyMovedItems() {
        let data = HistoryDisplay.example(at: Date())
        let stopped = data.runs[1]
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertEqual(stopped.selected.count, 2)
        XCTAssertEqual(stopped.moved.count, 1)
        XCTAssertEqual(stopped.moved.logicalSize, 3_200_000_000)
        XCTAssertEqual(data.day.difference, 4_200_000_000)
        XCTAssertEqual(stopped.freeSpaceChange, 0)
    }

    func testCelebrationNeedsTwoMeasurementsAndAnIncrease() {
        var day = HistoryDisplay.example(at: Date()).day
        XCTAssertTrue(day.isCelebration)
        day.last = day.first
        XCTAssertFalse(day.isCelebration)
        day.last = nil
        XCTAssertNil(day.difference)
        XCTAssertFalse(day.isCelebration)
    }
}

extension HistoryDisplayTests {
    func testPeriodLengthsAndMissingDays() {
        let now = Date()
        let days = HistoryPoint.demoDays(HistoryDisplay.example(at: now).day)
        let week = HistoryPoint.series(.week, days: days, now: now)
        XCTAssertEqual(week.count, 7)
        XCTAssertEqual(week.last?.value, 4_200_000_000)
        let month = HistoryPoint.series(.month, days: days, now: now)
        XCTAssertEqual(month.count, 30)
        XCTAssertEqual(month.filter { $0.value == nil }.count, 2)
        XCTAssertTrue(month.contains { $0.value == 0 })
        XCTAssertTrue(month.contains { ($0.value ?? 0) < 0 })
    }

    func testSingleMeasurementHasNoDelta() {
        let now = Date()
        var day = HistoryDisplay.example(at: now).day
        day.last = nil
        day = HistoryPoint.demoDays(day).last!
        XCTAssertEqual(HistoryPoint.series(.day, days: [day], now: now).count, 1)
        XCTAssertTrue(HistoryPoint.series(.week, days: [day], now: now).allSatisfy { $0.value == nil })
    }

    func testNewestGroupAndSessionFirst() {
        let example = HistoryDisplay.example(at: Date())
        let groups = HistoryDisplay.groups(example.runs.reversed())
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first?.runs.map(\.id), Array(example.runs.prefix(2)).map(\.id))
    }

    @MainActor func testHoneyLevel() async {
        XCTAssertEqual(HistoryJar.fill(nil), 0)
        XCTAssertEqual(HistoryJar.fill(-1), 0)
        XCTAssertEqual(HistoryJar.fill(1_000_000_000), 0.5)
        XCTAssertGreaterThan(HistoryJar.fill(4_200_000_000), 0.5)
        XCTAssertLessThanOrEqual(HistoryJar.fill(.max), 1)
    }
}
