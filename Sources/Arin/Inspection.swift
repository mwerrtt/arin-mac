import SwiftUI

@MainActor
final class Inspection: ObservableObject {
    @Published private(set) var session: ScanSession?
    @Published private(set) var progress = ScanProgress(processedItems: 0, elapsed: .zero)
    @Published private(set) var paused = false
    @Published private(set) var stopping = false
    @Published private(set) var sample = false
    @Published private(set) var report: ScanReport?
    @Published private(set) var selected = Set<ScanItem.ID>()
    private(set) var request = ScanRequest(roots: [])
    private var selectable = Set<ScanItem.ID>()
    @Published private(set) var protectedPaths: [URL] = []
    @Published private(set) var samplePaths: [URL] = []
    @Published private(set) var accessEvents: [AccessEntry] = []

    func logAccess(_ event: AccessEvent) {
        accessEvents = Array(([AccessEntry(event: event)] + accessEvents).prefix(50))
    }
    func clearAccessLog() { accessEvents = [] }
    func forgetScan() {
        guard session == nil, !sample else { return }
        reset()
        logAccess(.forget)
    }

    private var reader: Task<Void, Never>?

    func start(_ input: ScanRequest, sample: Bool) {
        var request = input
        request.excluded += sample ? samplePaths : protectedPaths
        guard session == nil, sample || !request.roots.isEmpty || !request.projects.isEmpty else { return }
        reset()
        self.request = request
        self.sample = sample
        if !sample { logAccess(.scan) }
        let engine: any ScanEngine = sample ? SampleScanEngine() : FileScanEngine()
        let current = engine.start(request)
        session = current
        reader = Task { [weak self] in
            for await event in current.events {
                guard let self, self.session?.id == current.id, !Task.isCancelled else { return }
                switch event {
                case .progress(let value): self.progress = value
                case .paused: self.paused = true
                case .resumed: self.paused = false
                case .issue: break // Presented together in the final report.
                case .finished(let result):
                    self.session = nil
                    self.report = result
                    if !self.sample { self.logAccess(.finished) }
                    if result.completion == .completed {
                        let items = ScanReport.countable(result.items).filter { !self.isProtected($0) }
                        self.selectable = Set(items.map(\.id))
                        self.selected = Set(items.filter(\.isRecommended).map(\.id))
                    }
                }
            }
        }
    }

    func togglePause() {
        guard let session, !stopping else { return }
        let resume = paused
        Task { if resume { await session.resume() } else { await session.pause() } }
    }

    func stop() {
        guard let session else { return }
        stopping = true
        Task { await session.cancel() }
    }

    func reset() {
        reader?.cancel()
        reader = nil
        if let session { Task { await session.cancel() } }
        session = nil
        request = ScanRequest(roots: [])
        selected = []
        selectable = []
        report = nil
        paused = false
        stopping = false
        sample = false
        progress = ScanProgress(processedItems: 0, elapsed: .zero)
    }

    func isProtected(_ item: ScanItem) -> Bool {
        let path = ScanRules.path(item.location)
        return request.excluded.contains {
            ScanRules.contains(ScanRules.path($0), path) || ScanRules.contains(path, ScanRules.path($0))
        }
    }

    func protect(_ item: ScanItem) {
        guard canSelect(item), !isProtected(item) else { return }
        if sample { samplePaths.append(item.location) } else { protectedPaths.append(item.location) }
        request.excluded.append(item.location)
        for candidate in report?.items ?? [] where isProtected(candidate) {
            selectable.remove(candidate.id)
            selected.remove(candidate.id)
        }
    }

    func removeProtection(_ url: URL, example: Bool) {
        if example { samplePaths.removeAll { $0 == url } }
        else { protectedPaths.removeAll { $0 == url } }
        // Keep the current report conservative until the next scan.
    }

    func canSelect(_ item: ScanItem) -> Bool { selectable.contains(item.id) }
    func toggle(_ item: ScanItem) {
        guard canSelect(item) else { return }
        if !selected.insert(item.id).inserted { selected.remove(item.id) }
    }
    var choices: [ScanItem] { report?.items.filter { selected.contains($0.id) } ?? [] }
    var bytes: Int64 { choices.reduce(0) { $0 + $1.logicalSize } }
}

extension ScanCategory {
    var label: String {
        switch self {
        case .cache: "Önbellekler"
        case .installer: "Kurulum dosyaları"
        case .developer: "Geliştirici dosyaları"
        case .largeFile: "Büyük dosyalar"
        case .other: "Diğer öğeler"
        }
    }

    var icon: String {
        switch self {
        case .cache: "square.3.layers.3d"
        case .installer: "externaldrive"
        case .developer: "hammer"
        case .largeFile: "doc"
        case .other: "lock.shield"
        }
    }
}

extension ScanReason {
    var explanation: String {
        switch self {
        case .regenerableCache: "Önbellek klasörü. Bazı içeriklerin yeniden indirilmesi gerekebilir."
        case .installerImage: "Kurulum dosyası. Tek kopyan olup olmadığını kontrol et."
        case .buildOutput: "Derleme çıktısı. Sonraki derleme daha uzun sürebilir."
        case .dependencyFolder: "Proje bağımlılıklarını yeniden kurman gerekebilir."
        case .largeFile: "Boyut eşiğini aşan dosya. İçeriğini kontrol et."
        case .versionControl: "Sürüm geçmişini içerebilir."
        case .virtualMachine: "Sanal makine ve içindeki dosyalar korunur."
        case .mailArchive: "Yerel iletilerin tek kopyası burada olabilir."
        case .sourceCode: "Kaynak kodları korunur."
        case .containerData: "Kalıcı uygulama verileri içerebilir."
        case .userProtected: "Koruma listende."
        case .unknown: "Türü doğrulanamadı."
        }
    }
}

extension ScanIssue.Kind {
    var label: String {
        switch self {
        case .permissionDenied: "Erişim izni yok"
        case .itemVanished: "Öğe artık yok"
        case .readFailed: "Okunamadı"
        case .unsupportedLocation: "Kapsam dışında"
        case .symbolicLinkSkipped: "Sembolik bağlantı atlandı"
        }
    }
}
