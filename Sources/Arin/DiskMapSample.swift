import Foundation

/// Synthetic data for building the interface and for tests. Reads nothing from
/// the disk and ignores the request. The volume is that of the approved design:
/// 512 GB, 384 GB used, 128 GB free.
struct SampleDiskMapEngine: DiskMapEngine {
    enum Scenario: String, CaseIterable, Hashable, Sendable {
        /// Everything measured, nothing left over.
        case normal
        /// A folder could not be listed: its size is unknown.
        case accessDenied
        /// A folder on the protection list: measured, not opened.
        case protectedFolder
        /// Stops by itself halfway. Any scenario can also be cancelled by hand.
        case cancelled
        /// The home folder was not picked yet, as on first launch.
        case unmeasured
        /// The measured sizes add up to more than the used space.
        case sharedExcess
    }

    var scenario = Scenario.normal
    /// Pause after each step, to make the progress visible.
    var stepDelay: Duration = .milliseconds(120)

    static let volume = DiskVolume(volumeID: "ORNEK", name: "Macintosh HD", capacity: 512 * gb, available: 128 * gb,
                                   purgeable: 9 * gb, system: 24 * gb)

    func start(_ request: DiskMapRequest) -> DiskMapSession {
        let scenario = scenario
        let stepDelay = stepDelay
        return DiskMapSession { report in
            let clock = ContinuousClock()
            let started = clock.now
            let steps = Self.steps(scenario)
            let stop = scenario == .cancelled ? steps.count / 2 : steps.count
            var builder = DiskMapBuilder(volume: Self.volume)
            var ids: [String: DiskNode.ID] = [:]
            var last: DiskNode.ID?

            for (index, step) in steps.enumerated() {
                if index == stop || Task.isCancelled {
                    if let last { builder.markPartial(last) }
                    return builder.finish(.cancelled)
                }
                let id = step.add(to: &builder, ids: ids)
                ids[step.path] = id
                last = step.isContainer ? id : ids[step.parent]
                report(DiskMapProgress(processedItems: builder.processedItems, summary: builder.summary,
                                       currentRoot: step.root, elapsed: clock.now - started))
                // Ends early when cancelled; the next round then returns.
                if stepDelay > .zero { try? await Task.sleep(for: stepDelay) }
            }
            // The user may have cancelled during the last pause.
            return builder.finish(Task.isCancelled ? .cancelled : .completed)
        }
    }

    // MARK: Data

    private static let gb: Int64 = 1_000_000_000

    private struct Step {
        /// Full path; for `smallFiles` the name is only a key.
        let path: String
        var kind = DiskNode.Kind.folder
        var category: DiskCategory?
        var size: Int64 = 0
        var items = 1
        var access = DiskNode.Access.complete
        var isProtected = false
        var cloudOnly = false
        var linkedElsewhere = false

        var name: String { (path as NSString).lastPathComponent }
        var parent: String { (path as NSString).deletingLastPathComponent }
        var isContainer: Bool { kind == .folder || kind == .package }
        var root: String {
            [SampleDiskMapEngine.home, "/Applications", "/Library"].first { path == $0 || path.hasPrefix($0 + "/") }
                .map { ($0 as NSString).lastPathComponent } ?? name
        }

        func add(to builder: inout DiskMapBuilder, ids: [String: DiskNode.ID]) -> DiskNode.ID {
            let bytes = size * SampleDiskMapEngine.gb
            return builder.add(name, at: kind == .smallFiles ? nil : URL(filePath: path), in: ids[parent], kind: kind,
                               category: category, size: DiskSize(logical: bytes, allocated: cloudOnly || linkedElsewhere ? 0 : bytes),
                               items: items, access: access, isProtected: isProtected,
                               cloudOnly: cloudOnly, linkedElsewhere: linkedElsewhere)
        }
    }

    private static let home = "/Users/ornek"

    /// Depth first, like a real analysis. Sizes are in GB.
    private static func steps(_ scenario: Scenario) -> [Step] {
        let protected = scenario == .protectedFolder
        let denied = scenario == .accessDenied

        var steps = [
            Step(path: "/Applications", category: .applications),
            Step(path: "/Applications/Xcode.app", kind: .package, size: 42, items: 160_000),
            Step(path: "/Applications/Stüdyo.app", kind: .package, size: 36, items: 42_000),
            Step(path: "/Applications/Oyun.app", kind: .package, size: 28, items: 9_000),
            Step(path: "/Applications/Fotoğraf Düzenleyici.app", kind: .package, size: 14, items: 21_000),
            Step(path: "/Applications/Ofis.app", kind: .package, size: 8, items: 12_000),
            Step(path: "/Library", category: .other),
            Step(path: "/Library/Application Support", size: 9, items: 30_000),
            Step(path: "/Library/Developer", category: .developer, size: 8, items: 45_000),
            Step(path: "/Library/Fonts", size: 2, items: 600)
        ]
        guard scenario != .unmeasured else { return steps }

        steps += [
            Step(path: home, category: .other),
            Step(path: home + "/Documents", category: .documents),
            Step(path: home + "/Documents/Aile Arşivi", isProtected: protected),
            Step(path: home + "/Documents/Aile Arşivi/2024", size: 11, items: 5_200),
            Step(path: home + "/Documents/Aile Arşivi/2025", size: 7, items: 3_100),
            Step(path: home + "/Documents/Projeler"),
            Step(path: home + "/Documents/Projeler/web"),
            Step(path: home + "/Documents/Projeler/web/node_modules", category: .developer, size: 6, items: 88_000),
            Step(path: home + "/Documents/Projeler/web/küçük", kind: .smallFiles, size: 2, items: 1_400),
            Step(path: home + "/Documents/Raporlar", size: 12, items: 900),
            Step(path: home + "/Documents/küçük", kind: .smallFiles, size: 4, items: 2_300),
            Step(path: home + "/Downloads", category: .documents),
            Step(path: home + "/Downloads/Kurulum.dmg", kind: .file, size: 8),
            Step(path: home + "/Downloads/Kurulum kopyası.dmg", kind: .file, size: 8, linkedElsewhere: true),
            Step(path: home + "/Library", category: .other),
            Step(path: home + "/Library/Application Support", size: 17, items: 64_000),
            Step(path: home + "/Library/Caches", size: 12, items: 71_000),
            Step(path: home + "/Library/Containers", size: denied ? 0 : 8, items: denied ? 1 : 52_000,
                 access: denied ? .denied : .complete),
            Step(path: home + "/Library/Developer", category: .developer),
            Step(path: home + "/Library/Developer/Xcode"),
            Step(path: home + "/Library/Developer/Xcode/DerivedData", size: 34, items: 210_000),
            Step(path: home + "/Library/Developer/CoreSimulator", size: 30, items: 130_000),
            Step(path: home + "/Library/Developer/Toolchains", size: 10, items: 26_000),
            Step(path: home + "/Movies", category: .documents),
            Step(path: home + "/Movies/Tatil.mov", kind: .file, size: 14),
            Step(path: home + "/Movies/Düğün.mov", kind: .file, size: 8),
            Step(path: home + "/Movies/Konser.mov", kind: .file, size: 5, cloudOnly: true),
            Step(path: home + "/Pictures", category: .documents),
            Step(path: home + "/Pictures/Fotoğraflar.photoslibrary", kind: .package, size: 30, items: 38_000)
        ]
        if scenario == .sharedExcess {
            steps.append(Step(path: home + "/Pictures/Fotoğraflar kopyası.photoslibrary", kind: .package,
                              size: 30, items: 38_000))
        }
        return steps
    }
}
