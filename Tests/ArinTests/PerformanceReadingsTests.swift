#if DEBUG || ARIN_TEST_CENTER
import XCTest
@testable import Arin

final class PerformanceReadingsTests: XCTestCase {
    func testRatesUseElapsedTimeAndOneCore() throws {
        let a = ProcessReading(time: 1, cpuSeconds: 1, memory: 4, read: 100, written: 100, energy: 1)
        let b = ProcessReading(time: 3, cpuSeconds: 4, memory: 95_000_000, read: 2100, written: 4100, energy: 6_000_001)
        let delta = try XCTUnwrap(b.change(from: a))
        XCTAssertEqual(delta.cpu, 150)
        XCTAssertEqual(delta.memory, 95)
        XCTAssertEqual(delta.read, 1)
        XCTAssertEqual(delta.write, 2)
        XCTAssertEqual(delta.power, 3)
        XCTAssertNil(a.change(from: a))
        XCTAssertNil(a.change(from: b))
    }

    func testMissingCountersAreNotZero() throws {
        let a = ProcessReading(time: 1, cpuSeconds: 0, memory: 1, read: 1, written: 1, energy: nil)
        let b = ProcessReading(time: 2, cpuSeconds: 0, memory: 1, read: 1, written: 1, energy: 10)
        XCTAssertNil(try XCTUnwrap(b.change(from: a)).power)
        XCTAssertEqual(ResourceMetric.power.format(nil), "—")
    }

    func testRollingWindowUsesTime() {
        var history = ResourceHistory()
        for t in 0...910 { history.append(point(t)) }
        XCTAssertEqual(history.window(1).count, 60)
        XCTAssertEqual(history.window(5).count, 300)
        XCTAssertEqual(history.window(15).count, 900)
        history.append(point(2000))
        XCTAssertEqual(history.samples.count, 1)
    }

    func testSustainedThresholdAndInterruptedMeasurement() {
        var history = ResourceHistory()
        for i in 1...4 { history.append(point(i)) }
        XCTAssertNil(history.advice(active: false, bee: true))
        history.append(point(5))
        XCTAssertNotNil(history.advice(active: false, bee: true))
        XCTAssertNil(history.advice(active: true, bee: true))
        history.append(point(25))
        XCTAssertNil(history.advice(active: false, bee: true))
    }

    private func point(_ time: Int) -> ResourcePoint {
        .init(time: Double(time), cpu: 4, memory: 80, read: 0, write: 0, power: nil)
    }

    @MainActor func testCancelledComparisonRestoresPreferences() async {
        let model = PerformancePanelModel()
        model.comparing = true
        let task = Task { await model.compare(using: SampleSelfTestEngine()) }
        await Task.yield()
        task.cancel()
        await task.value
        XCTAssertFalse(model.comparing)
        XCTAssertNil(model.profile)
        XCTAssertTrue(model.comparisons.isEmpty)
        XCTAssertFalse(model.report.contains("/Users/"))
    }
}
#endif
