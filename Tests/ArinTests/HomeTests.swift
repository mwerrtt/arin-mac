import XCTest
@testable import Arin

final class HomeTests: XCTestCase {
    func testVolumeRangeAndProportions() throws {
        let disk = try XCTUnwrap(Volume(name: "HD", capacity: 512, free: 128))
        XCTAssertEqual(disk.used, 384)
        XCTAssertEqual(disk.fractionUsed, 0.75)
        XCTAssertNil(Volume(name: "HD", capacity: 0, free: 0))
        XCTAssertNil(Volume(name: "HD", capacity: 100, free: 101))
        XCTAssertNil(Volume(name: "HD", capacity: 100, free: -1))
    }

    func testFormatting() {
        XCTAssertEqual(Volume.format(512_000_000_000), "512 GB")
        XCTAssertEqual(Volume.format(1_100_000_000), "1,1 GB")
        XCTAssertEqual(Volume.format(900_000_000), "900 MB")
        XCTAssertEqual(Volume.format(0), "0 GB")
    }

    func testStoredKeysAreLanguageIndependent() {
        XCTAssertEqual(Appearance.allCases.map(\.rawValue), ["system", "light", "dark"])
        XCTAssertEqual(Motion.allCases.map(\.rawValue), ["off", "calm", "lively", "interactive"])
        XCTAssertEqual(Mode.allCases.map(\.rawValue), ["standard", "expert"])
        XCTAssertEqual(Motion.lively.title, "Canlı")
    }

    func testLegacyPreferencesMigrate() throws {
        let suite = "ArinTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Koyu", forKey: "appearance")
        defaults.set("Etkileşimli", forKey: "motion")
        defaults.set("Uzman", forKey: "mode")

        StoredPreferences.migrate(defaults)
        XCTAssertEqual(defaults.string(forKey: "appearance"), Appearance.dark.rawValue)
        XCTAssertEqual(defaults.string(forKey: "motion"), Motion.interactive.rawValue)
        XCTAssertEqual(defaults.string(forKey: "mode"), Mode.expert.rawValue)

        StoredPreferences.migrate(defaults)
        XCTAssertEqual(defaults.string(forKey: "motion"), Motion.interactive.rawValue)
    }

    func testPackagedAssets() throws {
        for file in ["Biz"] + Design.allCases.map({ $0.rawValue + "-dark" }) {
            let image = try XCTUnwrap(Artwork.load(file), file)
            XCTAssertGreaterThan(image.size.width, 0)
        }
    }
}
