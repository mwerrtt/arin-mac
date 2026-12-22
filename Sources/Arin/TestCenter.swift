#if DEBUG || ARIN_TEST_CENTER
import SwiftUI

struct TestCenter: View {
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
                if showBee { BeeSprite(pose: running ? .scan : .joy, playing: running).frame(width: 86, height: 76) }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Test Merkezi").font(.largeTitle.bold())
                    Text("Örnek veriler ve geçici dosyalar kullanılır. Kişisel klasörler taranmaz.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Arın’a dön", action: close).disabled(running)
            }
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
            if display.report?.cleanedUp == false {
                Label("Geçici test klasörü kaldırılamadı.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            Divider()
            HStack {
                Button("Raporu kopyala") {
                    NSPasteboard.general.clearContents()
                    notice = NSPasteboard.general.setString(display.text, forType: .string) ? "Kopyalandı" : "Kopyalanamadı"
                }.disabled(running || display.report == nil)
                Button("Kaydet…", action: save).disabled(running || display.report == nil)
                    .help("Uygulama klasörüne kaydet ve Finder’da göster")
                Text(notice).foregroundStyle(.secondary)
                Spacer()
                if running {
                    Button("Durdur") { stop = true; session?.cancel() }.disabled(stop)
                } else {
                    Button(display.report == nil ? "Tüm testleri başlat" : "Tekrar çalıştır") {
                        display = TestCenterPresentation()
                        notice = ""
                        stop = false
                        session = engine.start()
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }.controlSize(.large)
        }
        .padding(28).frame(minWidth: 790, minHeight: 615)
        .task(id: session?.id) {
            guard let current = session else { return }
            for await event in current.events {
                guard !Task.isCancelled, current.id == session?.id else { return }
                display.receive(event)
                if case .finished = event { session = nil; return }
            }
        }
        .onDisappear { session?.cancel() }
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
            try Data(display.text.utf8).write(to: url, options: .withoutOverwriting)
            notice = "Kaydedildi"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { notice = "Kaydedilemedi" }
    }
}
#endif
