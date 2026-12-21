import AppKit

/// Developer check for sandbox access, started only with `--scan-probe`:
///
///     "dist/Arın.app/Contents/MacOS/Arin" --scan-probe
///
/// Asks for folders in the system picker, scans them read-only and prints a
/// summary to standard output. The summary holds counts and sizes only, never
/// paths or file names.
enum ScanProbe {
    static var isRequested: Bool { CommandLine.arguments.contains("--scan-probe") }

    @MainActor static func run() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Tarama denemesi için klasör seç. Dosyalar yalnızca okunur, değiştirilmez."
        panel.prompt = "Tara"
        guard panel.runModal() == .OK, !panel.urls.isEmpty else {
            emit("scan-probe: no folder selected")
            NSApp.terminate(nil)
            return
        }
        let request = ScanRequest(roots: panel.urls, discoverProjects: true)
        Task {
            let report = await FileScanEngine().start(request).report
            emit(summary(report, roots: panel.urls.count))
            NSApp.terminate(nil)
        }
    }

    static func summary(_ report: ScanReport, roots: Int) -> String {
        var lines = ["scan-probe: \(report.completion.rawValue), roots \(roots), " +
                     "items \(report.items.count), elapsed \(report.elapsed.formatted(.units(allowed: [.seconds, .milliseconds])))"]
        for category in ScanCategory.allCases {
            guard let total = report.totals[category] else { continue }
            lines.append("  \(category.rawValue): \(total.count) items, \(Volume.format(total.logicalSize))")
        }
        let protected = report.items.filter { $0.risk == .protected }.count
        lines.append("  total \(Volume.format(report.total.logicalSize)), recommended " +
                     "\(Volume.format(report.recommended.logicalSize)), protected \(protected)")
        let issues = Dictionary(grouping: report.issues, by: \.kind)
            .map { "\($0.key.rawValue) \($0.value.count)" }.sorted()
        lines.append("  issues: " + (issues.isEmpty ? "none" : issues.joined(separator: ", ")))
        return lines.joined(separator: "\n")
    }

    private static func emit(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}
