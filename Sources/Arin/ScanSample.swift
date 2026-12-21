import Foundation

/// Fixed, synthetic results so the interface can be built before the real scanner
/// exists. Reads no files and returns the same data for every request, apart from
/// category filters.
///
/// Expected results: 26 GB in total and 10.4 GB recommended. The protected virtual
/// machine and the permission error are not part of either total.
struct SampleScanEngine: ScanEngine {
    /// Pause between steps, so progress, pause and cancel can be seen on screen.
    var stepDelay: Duration = .milliseconds(350)

    func start(_ request: ScanRequest) -> ScanSession {
        let steps = ScanSample.steps.filter { step in
            if case let .item(item) = step { return request.includes(item.category) }
            return true
        }
        let delay = stepDelay
        return ScanSession(request: request, totalItems: steps.count, progressInterval: .zero) { run in
            for step in steps {
                try await run.checkpoint()
                if delay > .zero { try await Task.sleep(for: delay) }
                try await run.checkpoint()
                switch step {
                case let .item(item):
                    await run.begin(item.category)
                    await run.record(item)
                case let .issue(issue):
                    await run.record(issue)
                }
            }
        }
    }
}

enum ScanSample {
    enum Step: Sendable {
        case item(ScanItem)
        case issue(ScanIssue)
    }

    /// A made-up home folder. No real personal path appears in sample data.
    static let home = URL(fileURLWithPath: "/Users/ornek", isDirectory: true)

    static let items: [ScanItem] = [
        item("video-cache", "Library/Caches/OrnekVideo", .cache, 8_600_000_000, .low, .regenerableCache, days: 3),
        item("browser-cache", "Library/Caches/OrnekTarayici", .cache, 1_800_000_000, .low, .regenerableCache, days: 1),
        item("derived-data", "Library/Developer/Xcode/DerivedData/OrnekProje", .developer, 12_400_000_000,
             .review, .buildOutput, days: 12),
        item("design-installer", "Downloads/Tasarim-Araci.dmg", .installer, 3_200_000_000,
             .review, .installerImage, days: 94),
        item("virtual-machine", "Virtual Machines/Ornek.utm", .other, 48_000_000_000,
             .protected, .virtualMachine, days: 2)
    ]

    static let issues = [
        ScanIssue(kind: .permissionDenied, location: home.appending(path: "Library/Mail"))
    ]

    static let steps: [Step] = items.map(Step.item) + issues.map(Step.issue)

    private static let reference = Date(timeIntervalSince1970: 1_798_000_000)

    private static func item(_ id: String, _ path: String, _ category: ScanCategory, _ size: Int64,
                             _ risk: ScanRisk, _ reason: ScanReason, days: Double) -> ScanItem {
        ScanItem(id: .init("sample:\(id)"), location: home.appending(path: path), parentID: nil,
                 category: category, logicalSize: size, allocatedSize: size,
                 modified: reference.addingTimeInterval(-days * 86_400), risk: risk, reason: reason)
    }
}
