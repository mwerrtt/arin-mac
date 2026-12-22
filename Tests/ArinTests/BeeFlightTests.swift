import XCTest
@testable import Arin

final class BeeFlightTests: XCTestCase {
    func testHiddenAndReducedMotionStopPlayback() {
        for pose in BeePose.allCases {
            for mode in Motion.allCases {
                XCTAssertEqual(pose.fps(motion: mode, playing: true, visible: false), 0)
                XCTAssertEqual(pose.fps(motion: mode, playing: false, visible: true), 0)
            }
            XCTAssertEqual(pose.fps(motion: .off, playing: true, visible: true), 0)
        }
    }

    func testFrameRateCaps() {
        for pose in BeePose.allCases {
            XCTAssertEqual(pose.fps(motion: .calm, playing: true, visible: true), 8)
            XCTAssertLessThanOrEqual(pose.fps(motion: .lively, playing: true, visible: true), 16)
        }
    }

    func testAllFramesFitDecodedBudget() throws {
        for pose in BeePose.allCases {
            var bytes = 0
            for i in 0..<BeePose.count {
                let image = try XCTUnwrap(pose.frame(i))
                XCTAssertEqual(image.width, pose == .scan ? 384 : 192)
                XCTAssertEqual(image.width, image.height)
                bytes += image.bytesPerRow * image.height
            }
            XCTAssertLessThanOrEqual(bytes, 9 * 1024 * 1024)
        }
    }
}
