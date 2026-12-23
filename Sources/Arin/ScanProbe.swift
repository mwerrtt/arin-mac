import AppKit

/// Developer checks for sandbox access, started only from the command line:
///
///     "dist/Arın.app/Contents/MacOS/Arin" --scan-probe
///     "dist/Arın.app/Contents/MacOS/Arin" --trash-probe
///
/// `--scan-probe` asks for folders in the system picker, scans them read-only and
/// prints a summary. `--trash-probe` also moves every selectable item to the Trash
/// and restores it, but only in a folder holding a `.arin-trash-probe` marker
/// file, so it cannot touch real data by accident. Summaries hold counts and
/// sizes only, never paths or file names.
enum ScanProbe {
    static let trashMarker = ".arin-trash-probe"
    static var isRequested: Bool { trash || CommandLine.arguments.contains("--scan-probe") }
    static var trash: Bool { CommandLine.arguments.contains("--trash-probe") }

    @MainActor static func run() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if trash {
            panel.message = "Taşıma ve geri alma denemesi: yalnızca \(trashMarker) işaret dosyası olan bir test " +
                "klasörü seç. Taramadan sonra taşınacak öğeler gösterilir ve onayın istenir. Onay verirsen bu öğeler " +
                "Çöp Sepeti’ne taşınır ve hemen geri yüklenir. Hiçbir dosya silinmez."
            panel.prompt = "Test klasörünü seç"
        } else {
            panel.message = "Tarama denemesi için klasör seç. Dosyalar yalnızca okunur, değiştirilmez."
            panel.prompt = "Tara"
        }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else {
            emit("scan-probe: no folder selected")
            NSApp.terminate(nil)
            return
        }
        let request = ScanRequest(roots: panel.urls, discoverProjects: true)
        let trash = self.trash
        if trash, !panel.urls.allSatisfy({
            FileManager.default.fileExists(atPath: $0.appending(path: trashMarker).path(percentEncoded: false))
        }) {
            emit("trash-probe: refused, every chosen folder needs a \(trashMarker) marker file")
            NSApp.terminate(nil)
            return
        }
        Task {
            let report = await FileScanEngine().start(request).report
            emit(summary(report, roots: panel.urls.count))
            if trash { await trashAndRestore(report, request: request) }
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

    private static func trashAndRestore(_ report: ScanReport, request: ScanRequest) async {
        do {
            let selection = Set(ScanReport.countable(report.items).map(\.id))
            let plan = try await CleanupPlanner(request: request).plan(report, selection: selection)
            guard !plan.isEmpty else {
                emit("trash-probe: nothing to move")
                return
            }
            guard await confirm(plan) else {
                emit("trash-probe: not confirmed, nothing moved")
                return
            }
            let session = CleanupSession(plan: plan, request: request, mode: .moveToTrash)
            var events = 0
            for await _ in session.events { events += 1 }
            let result = await session.result
            let skipped = Dictionary(grouping: plan.skipped + result.skipped, by: \.reason)
                .map { "\($0.key.rawValue) \($0.value.count)" }.sorted()
            emit("trash-probe: planned \(plan.entries.count), moved \(result.trashed.count) " +
                 "(\(Volume.format(result.moved.logicalSize))), failed \(result.failed.count), events \(events), " +
                 "skipped: \(skipped.isEmpty ? "none" : skipped.joined(separator: ", "))")
            // The sandbox may refuse the Trash as a whole and still allow the items moved here.
            let readable = result.trashed.filter { if case .success = ScanEntry.read($0.trashed) { true } else { false } }
            emit("trash-probe: moved items readable in the Trash \(readable.count) of \(result.trashed.count)")
            let restore = await TrashRestorer().restore(result.trashed) { _ in RestoreDecision(choice: .keepBoth) }
            let statuses = Dictionary(grouping: restore.outcomes) { outcome -> String in
                switch outcome.status {
                case .restored: "restored"
                case .restoredAsCopy: "restoredAsCopy"
                case let .skipped(reason): "skipped-\(reason.rawValue)"
                case let .failed(failure): "failed-\(failure.rawValue)"
                }
            }.map { "\($0.key) \($0.value.count)" }.sorted()
            emit("trash-probe: restore " + (statuses.isEmpty ? "nothing" : statuses.joined(separator: ", ")))
            let left = result.trashed.count - restore.restored.count
            if left > 0 { emit("trash-probe: \(left) items not restored, use Put Back in Finder") }
        } catch {
            emit("trash-probe: plan failed \(error)")
        }
    }

    /// Lists exactly the test items that will move and asks before anything happens.
    @MainActor private static func confirm(_ plan: CleanupPlan) -> Bool {
        let names = plan.entries.prefix(12).map { "• \($0.item.location.lastPathComponent)" }
        let more = plan.entries.count > 12 ? ["• … ve \(plan.entries.count - 12) öğe daha"] : []
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(plan.entries.count) test öğesi Çöp Sepeti’ne taşınıp geri yüklensin mi?"
        alert.informativeText = (names + more).joined(separator: "\n") +
            "\n\nToplam \(Volume.format(plan.estimate.logicalSize)). Öğeler Çöp Sepeti’ne taşınır ve hemen özgün " +
            "konumlarına geri yüklenir. Hiçbir dosya silinmez; konum doluysa öğe yeni bir adla geri yüklenir. " +
            "macOS geri yüklemeye izin vermezse öğeler Çöp Sepeti’nde kalır; Finder’daki Geri Koy ile geri alabilirsin."
        alert.addButton(withTitle: "Taşı ve geri yükle")
        alert.addButton(withTitle: "Vazgeç")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func emit(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }
}
