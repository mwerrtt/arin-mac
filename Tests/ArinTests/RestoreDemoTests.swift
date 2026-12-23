import XCTest
@testable import Arin

final class RestoreDemoTests: XCTestCase {
    func testFiltersExcludeHiddenSelections() async {
        await MainActor.run {
            let m = RestoreDemo(automatic: false)
            m.filter.query = "Kapak"
            m.begin()
            XCTAssertEqual(m.items.map(\.id), [2])
            var filter = RestoreFilter(session: "Tümü", day: "Dün", category: "Görsel", disk: "Arşiv SSD")
            XCTAssertEqual(filter.visible.map(\.id), [4])
            filter.disk = "Macintosh HD"
            XCTAssertTrue(filter.visible.isEmpty)
        }
    }

    func testDecisionAndRetryOnlyMissing() async {
        await MainActor.run {
            let m = RestoreDemo(automatic: false)
            m.begin()
            m.tick(); m.tick(); m.tick()
            XCTAssertEqual(m.stage, .conflict)
            XCTAssertEqual(m.results.count, 2)
            m.decide()
            m.tick()
            XCTAssertEqual(m.results[2], .restored("Kapak 2.png"))
            XCTAssertEqual(m.results[3], .missing)
            XCTAssertEqual(m.successes, 3)
            m.retry(0)
            XCTAssertEqual(m.stage, .result)
            m.retry(3, repair: true)
            XCTAssertEqual(m.current?.id, 3)
            m.tick()
            XCTAssertEqual(m.successes, 4)
        }
    }

    func testCustomNameIsNeverRepeated() async {
        await MainActor.run {
            let m = RestoreDemo(automatic: false)
            m.filter.session = "Tümü"
            m.selected = [2, 4]
            m.begin(); m.tick()
            m.draft.choice = .rename
            m.draft.applyAll = true
            for name in ["", " ../", "a:b", "a\u{202E}.png", "Kapak.png", "abc\n.png", "a/b", String(repeating: "a", count: 256)] {
                m.draft.name = name
                m.decide()
                XCTAssertEqual(m.stage, .conflict)
            }
            m.draft.name = "Özel.png"
            m.decide(); m.tick()
            XCTAssertEqual(m.results[2], .restored("Özel.png"))
            XCTAssertEqual(m.stage, .conflict)
            XCTAssertEqual(m.current?.id, 4)
            m.stop()
            XCTAssertEqual(m.results[4], .cancelled)
        }
    }

    func testApplyToAllExpiresBeforeRetry() async {
        await MainActor.run {
            let m = RestoreDemo(automatic: false)
            m.filter.session = "Tümü"
            m.selected = [2, 4, 5]
            m.begin(); m.tick()
            m.draft.choice = .skip
            m.draft.applyAll = true
            m.decide(); m.tick(); m.tick()
            XCTAssertEqual(m.results[2], .skipped)
            XCTAssertEqual(m.results[4], .skipped)
            XCTAssertEqual(m.results[5], .offline)
            m.retry(5, repair: true); m.tick()
            XCTAssertEqual(m.results[5], .restored("Plan.pdf"))
            m.retry(4); m.tick()
            XCTAssertEqual(m.stage, .conflict)
        }
    }

    func testStopFinishesCurrentAndCancelsRemaining() async {
        await MainActor.run {
            let m = RestoreDemo(automatic: false)
            m.begin(); m.stop(); m.tick()
            XCTAssertEqual(m.stage, .result)
            XCTAssertEqual(m.results[0], .restored("Sunum.pdf"))
            XCTAssertEqual(m.results.values.filter { $0 == .cancelled }.count, 3)
            m.reset()
            XCTAssertTrue(m.results.isEmpty)
            XCTAssertEqual(m.stage, .select)
        }
    }
}
