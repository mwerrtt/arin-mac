#if DEBUG || ARIN_TEST_CENTER
import SwiftUI

@MainActor struct TestCenter: View {
    @State private var metrics = PerformancePanelModel()
    @Environment(\.scenePhase) private var phase
    private var exportText: String { metrics.details ? metrics.report : display.text }
    private var canExport: Bool {
        metrics.details ? !metrics.history.samples.isEmpty : !running && display.report != nil
    }
    private var performance: some View {
        PerformancePanel(model: metrics, busy: running, bee: showBee)
    }
    @AppStorage("showBee") private var showBee = true
    var engine: any SelfTestEngine = LocalSelfTestEngine()
    let close: () -> Void
    @State private var display = TestCenterPresentation()
    @State private var session: SelfTestSession?
    @State private var stop = false
    @State private var notice = ""
    private var running: Bool { session != nil }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                if let profile = metrics.profile {
                    if profile != .hidden {
                        BeeSprite(pose: metrics.scanning ? .scan : .joy, playing: true, previewMotion: profile.motion)
                            .frame(width: 78, height: 65)
                    } else { Color.clear.frame(width: 78, height: 65) }
                } else if showBee {
                    BeeSprite(pose: running ? .scan : .joy, playing: running).frame(width: 78, height: 65)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Test Merkezi").font(.largeTitle.bold())
                    Text("Yalnızca Arın ve geçici test dosyaları.").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Test Merkezi", selection: $metrics.details) {
                    Text("Kontroller").tag(false)
                    Text("Performans").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
                Button("Arın’a dön", action: close).disabled(running || metrics.comparing)
            }
            if metrics.details {
                ScrollView { performance.padding(.horizontal, 2) }
            } else {
                performance
                controls
            }
            if display.report?.cleanedUp == false {
                Label("Geçici test klasörü kaldırılamadı.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Divider()
            HStack {
                Button("Raporu kopyala") {
                    NSPasteboard.general.clearContents()
                    notice = NSPasteboard.general.setString(exportText, forType: .string) ? "Kopyalandı" : "Kopyalanamadı"
                }.disabled(!canExport)
                Button("Kaydet…", action: save).disabled(!canExport)
                    .help("Uygulama klasörüne kaydet ve Finder’da göster")
                Text(notice).foregroundStyle(.secondary)
                Spacer()
                if running {
                    Button("Durdur") { stop = true; session?.cancel() }.disabled(stop)
                } else if metrics.comparing {
                    Button("Karşılaştırmayı durdur") { metrics.comparing = false }
                } else if !metrics.details {
                    Button(display.report == nil ? "Tüm testleri başlat" : "Tekrar çalıştır") {
                        display = TestCenterPresentation()
                        notice = ""
                        stop = false
                        session = engine.start()
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.controlSize(.large)
        }
        .padding(28).frame(minWidth: 790, minHeight: 675)
        .task(id: session?.id) {
            guard let current = session else { return }
            for await event in current.events {
                guard !Task.isCancelled, current.id == session?.id else { return }
                display.receive(event)
                if case .finished = event { session = nil; return }
            }
        }
        .task(id: metrics.measuring && phase == .active) {
            if metrics.measuring && phase == .active { await metrics.monitor() }
        }
        .task(id: metrics.comparing) {
            if metrics.comparing { await metrics.compare(using: engine) }
        }
        .onChange(of: phase) { _, next in
            if next != .active { metrics.comparing = false }
        }
        .onChange(of: metrics.details) { notice = "" }
        .onDisappear { session?.cancel() }
    }

    @ViewBuilder private var controls: some View {
        HStack {
            Text(running ? (stop ? "Durduruluyor…" : "Kontroller sürüyor…") : display.summary).bold()
            Spacer()
            Text("\(display.completedCount) / \(display.checks.count)").monospacedDigit()
            ProgressView(value: Double(display.completedCount), total: Double(display.checks.count)).frame(width: 125)
        }
        ScrollView {
            VStack(spacing: 0) {
                ForEach(display.checks, id: \.self) { check in
                    if check != display.checks.first { Divider().padding(.leading, 40) }
                    row(check)
                }
            }.padding(.horizontal, 14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        HStack {
            Image(systemName: "clock.badge.questionmark").foregroundStyle(.orange)
            Text("Son aşamada elle denenecek").bold()
            Text("Klasör izinleri, gerçek disk taraması ve Çöp Sepeti").foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func row(_ check: SelfTestID) -> some View {
        let result = display.results.first { $0.id == check }
        let active = display.active == check
        let color: Color
        let symbol: String
        switch result?.outcome {
        case .passed: color = .green; symbol = "checkmark.circle.fill"
        case .failed(let error): color = error.reason == .unexpectedResult ? .red : .orange; symbol = "exclamationmark.circle.fill"
        case .cancelled: color = .secondary; symbol = "minus.circle"
        case nil: color = .secondary; symbol = "circle"
        }
        return HStack(spacing: 12) {
            if active {
                ProgressView().controlSize(.small).frame(width: 24)
            } else {
                Image(systemName: symbol).foregroundStyle(color).font(.title3).frame(width: 24)
            }
            Text(check.section).foregroundStyle(.secondary).frame(width: 95, alignment: .leading)
            Text(check.title).fontWeight(.medium)
            Spacer()
            if let result {
                Text(result.label).foregroundStyle(color)
                Text(result.milliseconds).monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text(active ? "Çalışıyor" : "Bekliyor").foregroundStyle(.secondary)
            }
        }.padding(.vertical, 10).accessibilityElement(children: .combine)
    }

    private func save() {
        do {
            let fm = FileManager.default
            let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let dir = base.appendingPathComponent("Arin/TestReports", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("Arin-\(UUID().uuidString).txt")
            try Data(exportText.utf8).write(to: url, options: .withoutOverwriting)
            notice = "Kaydedildi"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { notice = "Kaydedilemedi" }
    }
}
#endif
