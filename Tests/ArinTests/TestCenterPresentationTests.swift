#if DEBUG || ARIN_TEST_CENTER
import XCTest
@testable import Arin

final class TestCenterPresentationTests: XCTestCase {
    func testSampleSessionDrivesScreen() async {
        let engine = SampleSelfTestEngine(stepDelay: .zero, failing: [.planSkipsChangedItems])
        let session = engine.start()
        var display = TestCenterPresentation()
        for await event in session.events { display.receive(event) }
        XCTAssertEqual(display.completedCount, SelfTestID.allCases.count)
        XCTAssertNil(display.active)
        XCTAssertTrue(display.summary.contains("1 beklenmeyen sonuç"))
        XCTAssertTrue(display.text.contains("planSkipsChangedItems"))
        XCTAssertFalse(display.text.contains("sample failure"))
    }

    func testUnavailableAndCancelledAreSeparateFromFailures() {
        let error = NSError(domain: "/private/example", code: 7)
        let results = [
            SelfTestResult(id: .scanFindsCandidates, outcome: .failed(.init(error, reason: .workspaceUnavailable)), duration: .zero),
            SelfTestResult(id: .scanProtectsItems, outcome: .cancelled, duration: .zero)
        ]
        var display = TestCenterPresentation()
        display.receive(.finished(.init(startedAt: Date(), duration: .zero, results: results, cleanedUp: false)))
        XCTAssertEqual(display.completedCount, 1)
        XCTAssertEqual(display.summary, "0 geçti · 1 yapılamadı · 1 iptal edildi")
        XCTAssertTrue(display.text.contains("kaldırılamadı"))
        XCTAssertFalse(display.text.contains("/private"))
        display.receive(.started([.mapFillsCapacity]))
        XCTAssertTrue(display.text.isEmpty)
        XCTAssertTrue(display.results.isEmpty)
    }
}
#endif
