#if DEBUG || ARIN_TEST_CENTER
import Foundation

extension SelfTestID {
    var title: String {
        switch self {
        case .scanFindsCandidates: "Adayların boyutu ve risk düzeyi"
        case .scanProtectsItems: "Korunan öğelerin seçim dışında kalması"
        case .scanIgnoresLinks: "Sembolik bağlantıların atlanması"
        case .scanStopsOnCancel: "İptal edilen taramanın durması"
        case .dryRunChangesNothing: "Prova sırasında dosyaların korunması"
        case .planSkipsChangedItems: "Değişen ve silinen dosyaların atlanması"
        case .planHonoursNewProtection: "Sonradan eklenen koruma kuralları"
        case .planRefusesPartialScan: "Yarım taramadan plan oluşturulmaması"
        case .runSkipsLateChanges: "Plandan sonraki değişikliklerin algılanması"
        case .cleanupSkipsUnverifiedDisk: "Diski doğrulanamayan öğenin atlanması"
        case .historySurvivesRelaunch: "Geçmişin yeniden açılışta okunması"
        case .historyMarksInterruptedRun: "Yarıda kalan işlemin işaretlenmesi"
        case .historySetsDamagedFileAside: "Bozuk kaydın ayrı tutulması"
        case .historyHoldsNoNames: "Geçmişte ad ve yol bulunmaması"
        case .mapFillsCapacity: "Kategorilerin toplam kapasiteyle uyumu"
        case .mapHidesProtectedContents: "Korunan klasör içeriğinin gizlenmesi"
        }
    }
    var section: String {
        switch area {
        case .scan: "Tarama"
        case .cleanup: "Temizlik"
        case .history: "Geçmiş"
        case .diskMap: "Disk haritası"
        }
    }
}

extension SelfTestResult {
    var label: String {
        switch outcome {
        case .passed: "Geçti"
        case .cancelled: "İptal edildi"
        case .failed(let failure):
            switch failure.reason {
            case .unexpectedResult: "Beklenmeyen sonuç"
            case .workspaceUnavailable: "Geçici klasör açılamadı"
            case .systemError: "Sistem denetimi engelledi"
            }
        }
    }

    var milliseconds: String {
        let parts = duration.components
        let ms = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
        return outcome == .cancelled ? "—" : ms == 0 ? "<1 ms" : "\(ms) ms"
    }
}

struct TestCenterPresentation {
    var checks = SelfTestID.allCases
    var active: SelfTestID?
    var results: [SelfTestResult] = []
    var report: SelfTestReport?

    mutating func receive(_ event: SelfTestEvent) {
        switch event {
        case .started(let ids): self = Self.init(checks: ids)
        case .checkStarted(let id): active = id
        case .checkFinished(let result): results.append(result); active = nil
        case .finished(let final): report = final; results = final.results; active = nil
        }
    }

    var completedCount: Int { results.filter { $0.outcome != .cancelled }.count }

    var summary: String {
        guard let report else { return "Teste hazır" }
        if report.allPassed { return "Tüm kontroller geçti" }
        let failed = report.failed.filter {
            if case .failed(let error) = $0.outcome { return error.reason == .unexpectedResult }
            return false
        }.count
        let passed = results.filter { $0.outcome == .passed }.count
        let skipped = results.count - completedCount
        var counts = ["\(passed) geçti"]
        if failed > 0 { counts.append("\(failed) beklenmeyen sonuç") }
        if report.failed.count > failed { counts.append("\(report.failed.count - failed) yapılamadı") }
        if skipped > 0 { counts.append("\(skipped) iptal edildi") }
        return counts.joined(separator: " · ")
    }

    var text: String {
        guard let report else { return "" }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = ["Arın · Test Merkezi · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", summary]
        for result in report.results {
            var line = "\(result.id.rawValue) · \(result.label) · \(result.milliseconds)"
            if case .failed(let failure) = result.outcome { line += " · " + failure.reason.rawValue }
            lines.append(line)
        }
        if !report.cleanedUp { lines.append("Geçici test klasörü kaldırılamadı.") }
        lines.append("Gerçek klasör izinleri ve Çöp Sepeti sınanmadı.")
        return lines.joined(separator: "\n")
    }
}
#endif
