import SwiftUI

extension CleanupSkipReason {
    var message: String {
        switch self {
        case .notInReport: "Tarama raporunda yok"
        case .notSelectable: "Seçime uygun değil"
        case .coveredBySelection: "Üst klasör zaten seçili"
        case .missing: "Artık bu konumda değil"
        case .identityChanged: "Yerinde başka bir öğe var"
        case .typeChanged: "Dosya türü değişti"
        case .modified: "Taramadan sonra değişti"
        case .volumeIdentityUnavailable: "Disk kimliği doğrulanamadı"
        case .volumeIdentityChanged: "Taramadan sonra disk değişti"
        case .nowExcluded: "Koruma listesinde"
        case .nowProtected: "Koruma kuralı uygulanıyor"
        case .unsupportedLocation: "Konum desteklenmiyor"
        case .noLongerCandidate: "Temizlik kuralına artık uymuyor"
        case .containsProtectedContent: "Korunan içerik bulundu"
        case .permissionDenied: "Erişim izni yok"
        case .locked: "Öğe veya klasörü kilitli"
        case .readFailed: "Bilgiler okunamadı"
        case .ownerAppRunning: "İlgili uygulama açık"
        case .restoreRecordUnavailable: "Geri alma kaydı yazılamadı, taşınmadı"
        case .cancelled: "İşlem durduruldu"
        }
    }
}

// Only populated by the sample flow. Never resolves paths on disk.
struct CleanupDemo {
    var items: [ScanItem]
    var ticks = 0
    var fraction: Double { min(1, Double(ticks) / 160) }
    var completed: [ScanItem] {
        var bytes: Int64 = 0
        let limit = Double(items.reduce(Int64(0)) { $0 + $1.logicalSize }) * fraction
        return Array(items.prefix { item in
            bytes += item.logicalSize
            return Double(bytes) <= limit
        })
    }
    enum Conflict { case keepBoth, skip }
    func restoreTargets(conflict: Conflict) -> [URL] {
        // Simulate a name collision on the first item only.
        completed.enumerated().compactMap { index, item in
            let url = item.location
            guard index == 0 else { return url }
            guard conflict == .keepBoth else { return nil }
            let ext = url.pathExtension
            let stem = url.deletingPathExtension().lastPathComponent
            let name = stem + " (2)" + (ext.isEmpty ? "" : "." + ext)
            return url.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
        }
    }
}

@MainActor
final class CleanupPresentation: ObservableObject {
    enum Stage: Equatable { case planning, review, running, stopping, summary, restore, restored, failed }
    @Published var stage = Stage.planning
    @Published private(set) var plan: CleanupPlan?
    @Published private(set) var result: CleanupResult?
    @Published var approved = Set<ScanItem.ID>()
    @Published var demo = CleanupDemo(items: [])
    @Published var conflict: CleanupDemo.Conflict?
    @Published var stopped = false

    var simulatedMoves: [ScanItem] { demo.completed.filter { $0.category != .developer } }
    var simulatedSkips: [ScanItem] { demo.completed.filter { $0.category == .developer } }
    var shielding: Bool {
        demo.items.indices.contains(demo.completed.count) && demo.items[demo.completed.count].category == .developer
    }
    var entries: [ScanItem] { plan?.entries.map(\.item) ?? demo.items }
    var estimatedBytes: Int64 {
        plan?.estimate.allocatedSize ?? demo.items.reduce(0) { $0 + $1.allocatedSize }
    }
    var skipped: [CleanupSkip] { (plan?.skipped ?? []) + (result?.skipped ?? []) }
    func needsApproval(_ item: ScanItem, expert: Bool) -> Bool {
        expert && item.risk == .review && !approved.contains(item.id)
    }
    func ready(expert: Bool) -> Bool {
        stage == .review && !entries.isEmpty && !entries.contains { needsApproval($0, expert: expert) }
    }

    func prepare(report: ScanReport, request: ScanRequest, selection: Set<ScanItem.ID>, sample: Bool) async {
        guard report.completion == .completed else { stage = .failed; return }
        do {
            if sample {
                // Synthetic items have no disk identity or fingerprint.
                let items = ScanReport.countable(report.items).filter { selection.contains($0.id) }
                demo = CleanupDemo(items: items)
            } else {
                plan = try await CleanupPlanner(request: request).plan(report, selection: selection)
            }
            if !Task.isCancelled { stage = .review }
        } catch { stage = .failed }
    }

    func rehearse(request: ScanRequest) async {
        guard let plan, stage == .running else { return }
        let output = await CleanupRunner(request: request).run(plan, mode: .dryRun)
        guard !Task.isCancelled else { return }
        result = output
        stage = .summary
    }

    func animateDemo() async {
        while stage == .running && demo.ticks < 160 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            guard stage == .running, !Task.isCancelled else { return }
            demo.ticks += 1
        }
        if stage == .running { stage = .summary }
    }
}
