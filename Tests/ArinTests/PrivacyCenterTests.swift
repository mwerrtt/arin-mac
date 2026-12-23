import XCTest
@testable import Arin

final class PrivacyCenterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testPeriodEdges() {
        for (period, days) in [(PrivacyPeriod.day, 1), (.week, 7), (.month, 30)] {
            let start = now.addingTimeInterval(-86400 * Double(days))
            XCTAssertTrue(period.contains(start, now: now))
            XCTAssertFalse(period.contains(start.addingTimeInterval(-1), now: now))
            XCTAssertFalse(period.contains(now.addingTimeInterval(1), now: now))
        }
    }

    func testConsentAndScope() {
        var data = PrivacyExample(now: now)
        XCTAssertEqual(data.selected(.month, now: now).count, 5)
        data.erase(.week, at: now, acknowledged: false)
        XCTAssertEqual(data.records.count, 6)
        data.erase(.week, at: now, acknowledged: true)
        XCTAssertEqual(data.records.map(\.id), [4, 5])
        data.erase(.all, at: now, acknowledged: true)
        XCTAssertTrue(data.records.isEmpty)
    }

    func testDuplicateAndReconnectedDisk() {
        let a = MountedVolume(id: "uuid1", name: "SSD", root: "/Volumes/A")
        let b = MountedVolume(id: "uuid1", name: "SSD", root: "/Volumes/B")
        var model = PrivacyOverview(volumes: [a, b], waiting: ["uuid1": 3])
        XCTAssertNil(model.pending(on: a))
        XCTAssertEqual(model.disconnected, 3)
        model.volumes = [b]
        XCTAssertEqual(model.pending(on: b), 3)
        XCTAssertEqual(model.disconnected, 0)
    }

    func testReportOmitsDiskDetails() {
        let disk = MountedVolume(id: "secret-id", name: "private-name", root: "/Volumes/personal")
        let model = PrivacyOverview(volumes: [disk], waiting: ["secret-id": 2])
        let report = model.diagnostic(events: 7)
        for fragment in ["secret-id", "private-name", "personal", "/Volumes"] {
            XCTAssertFalse(report.contains(fragment))
        }
        XCTAssertTrue(report.contains("Oturum olayları · 7"))
    }

    func testSessionLogLimit() async {
        await MainActor.run {
            let scan = Inspection()
            for _ in 0..<52 { scan.logAccess(.finder) }
            scan.logAccess(.preview)
            XCTAssertEqual(scan.accessEvents.count, 50)
            XCTAssertEqual(scan.accessEvents.first?.event, .preview)
            scan.clearAccessLog()
            XCTAssertTrue(scan.accessEvents.isEmpty)
        }
    }
}
