import XCTest
@testable import Sade

final class DemoTests: XCTestCase {
    func testNothingPreselected() {
        let demo = Demo()
        XCTAssertTrue(demo.review.isEmpty)
        XCTAssertEqual(demo.candidates, 260)
        XCTAssertEqual(demo.inTrash, 0)
    }

    func testProtectedAndUnknownItemsCannotBeMoved() {
        var demo = Demo()
        for item in demo.visible(in: .protected) { demo.toggle(item.id) }
        demo.toggle("/unknown")
        XCTAssertTrue(demo.selected.isEmpty)
        demo.simulateMove()
        XCTAssertTrue(demo.moved.isEmpty)
    }

    func testReviewIncludesAllCategoriesAndNoDuplicates() throws {
        var demo = Demo()
        let first = try XCTUnwrap(demo.visible(in: .developer).first)
        let second = try XCTUnwrap(demo.visible(in: .cache).first)
        demo.toggle(first.id)
        demo.toggle(second.id)
        XCTAssertEqual(demo.review.count, 2)
        demo.toggle(first.id)
        XCTAssertEqual(demo.total, second.tenthsGB)
        demo.simulateMove()
        demo.toggle(second.id)
        XCTAssertTrue(demo.review.isEmpty)
        XCTAssertEqual(demo.inTrash + demo.candidates, 260)
        XCTAssertEqual(demo.visible(in: .protected).count, 3)
    }
}
