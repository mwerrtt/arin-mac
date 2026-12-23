import SwiftUI

struct PrivacyCenter: View {
    @ObservedObject var scan: Inspection
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showBee") private var showBee = true
    @State private var demo = false
    @State private var tab = 0
    @State private var live = PrivacyOverview()
    @State private var overview: RestoreOverview?
    @StateObject private var deletion = PrivacyDeletion()
    @State private var example = PrivacyExample()
    @State private var folder = 0
    @State private var notice = ""
    @State private var period = PrivacyPeriod.week
    @State private var anchor = Date()
    @State private var consent = false
    @State private var confirmation: Action?

    private enum Action: Int, Identifiable {
        case forget, grant, erase
        var id: Int { rawValue }
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                if showBee { BeeSprite(pose: .wait, playing: false).frame(width: 68, height: 56).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Gizlilik Merkezi").font(.title2.bold())
                    Text(demo ? "Örnek veriler • Değişiklikler yalnızca bu pencerede geçerli" : "Bu Mac • Erişimler ve yerel kayıtlar")
                        .foregroundStyle(demo ? Color.orange : .secondary)
                }
                Spacer()
                Picker("Kaynak", selection: $demo) {
                    Text("Bu Mac").tag(false)
                    Text("Örnek").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Button("Bitti") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Bölüm", selection: $tab) {
                Text("Erişim").tag(0)
                Text("Diskler").tag(1)
                Text("Güvenlik").tag(2)
                Text("Geçmiş").tag(3)
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case 0: access
                    case 1: disks
                    case 2: security
                    default: history
                    }
                }.padding(2)
            }
            HStack {
                Text(notice.isEmpty ? "Rapor dosya adı, konum veya disk kimliği içermez." : notice)
                    .foregroundStyle(.secondary)
                Spacer()
                if !demo {
                    Button("Anonim raporu kopyala") {
                        let report = live.diagnostic(events: scan.accessEvents.count, overview: overview)
                        NSPasteboard.general.clearContents()
                        notice = NSPasteboard.general.setString(report, forType: .string)
                            ? "Rapor panoya kopyalandı." : "Kopyalanamadı."
                    }.disabled(live.status == nil)
                } else {
                    Button("Örneği sıfırla") {
                        anchor = .now
                        example = PrivacyExample(now: anchor)
                        folder = 0
                        consent = false
                        notice = "Örnek veriler yenilendi."
                    }
                }
            }
        }
        .padding(22).frame(width: 800, height: 580)
        .background(LinearGradient(colors: [.accentColor.opacity(0.11), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        .onChange(of: demo) { notice = ""; consent = false }
        .onChange(of: tab) { notice = ""; consent = false }
        .disabled(deletion.busy)
        .interactiveDismissDisabled(deletion.busy)
        .task(id: demo) {
            guard !demo else { return }
            for await update in RestoreMonitor().updates() {
                guard !Task.isCancelled else { return }
                overview = update.overview
                if update.changes.contains(where: { change in
                    switch change {
                    case .connected, .disconnected: true
                    default: false
                    }
                }) { notice = "Disk bağlantısı değişti. Liste güncellendi." }
            }
        }
        .task(id: demo) {
            guard !demo else { return }
            let events = await HistoryStore.shared.changes()
            live = await HistoryStore.shared.privacySnapshot()
            for await _ in events {
                let next = await HistoryStore.shared.privacySnapshot()
                guard !Task.isCancelled else { return }
                live = next
            }
        }
        .alert(item: $confirmation) { action in
            switch action {
            case .forget:
                Alert(title: Text("Son taramayı unut?"),
                      message: Text("Seçimler ve sonuçlar kapanır. macOS izinleri değişmez."),
                      primaryButton: .destructive(Text("Unut")) { scan.forgetScan() }, secondaryButton: .cancel(Text("Vazgeç")))
            case .grant:
                Alert(title: Text("Örnek klasör erişimini onayla?"),
                      message: Text(folder == 1 ? "Aynı konumdaki yeni klasör hedef olacak. Otomatik geri alma yapılmaz." : "Örnekte yalnızca bu klasör seçilir."),
                      primaryButton: .default(Text("Onayla")) { example.granted = true }, secondaryButton: .cancel(Text("Vazgeç")))
            case .erase:
                Alert(title: Text("Örnek geçmişi sil?"),
                      message: Text("\(period.rawValue) • \(selection.count) özet ve \(affected) geri alma kaydı kaldırılacak."),
                      primaryButton: .destructive(Text("Örnek geçmişi sil")) {
                          example.erase(period, at: anchor, acknowledged: consent)
                          consent = false
                          notice = "Örnek geçmiş güncellendi."
                      }, secondaryButton: .cancel(Text("Vazgeç")))
            }
        }
    }

    private func card<Content: View>(_ title: String, _ icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(Color.accentColor)
            content()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.08)))
    }

    private var roots: [URL] { scan.sample ? [] : scan.request.roots + scan.request.projects }

    @ViewBuilder private var access: some View {
        if demo {
            card("Klasöre yeniden erişim", "folder.badge.questionmark") {
                Picker("Seçilen klasör", selection: $folder) {
                    Text("Aynı klasör").tag(0)
                    Text("Yeniden oluşturuldu").tag(1)
                    Text("Farklı disk").tag(2)
                }.pickerStyle(.segmented).onChange(of: folder) { example.granted = false }
                HStack {
                    Label("Önceki • İndirilenler\nMacintosh HD · 104", systemImage: "folder")
                    Spacer()
                    Image(systemName: "arrow.right")
                    Spacer()
                    Label("Seçilen • İndirilenler\n" + ["Macintosh HD · 104", "Macintosh HD · 208", "Arşiv SSD · 104"][folder], systemImage: "folder.fill")
                }
                Divider()
                HStack {
                    Text(example.granted ? "Örnek erişim verildi." : ["Klasör kimliği eşleşiyor.", "Konum aynı, klasör kimliği değişti.", "Disk eşleşmiyor. Erişim engellendi."][folder])
                    Spacer()
                    if example.granted {
                        Button("Erişimi kaldır") { example.granted = false }
                    } else {
                        Button("Yeniden izin ver…") { confirmation = .grant }.disabled(folder == 2).buttonStyle(.borderedProminent)
                    }
                }
            }
            card("Finder ile geri koy", "arrow.uturn.backward") {
                Text("Arın erişemezse Finder’da Çöp Sepeti’ni aç. Öğeyi seçip Dosya menüsünden Geri Koy’u seç. Öğe silindiyse bu seçenek görünmez.")
            }
        } else {
            card("Son tarama seçimi", "folder") {
                if roots.isEmpty { Text("Bu oturumda seçili bir tarama klasörü yok.") }
                ForEach(Array(roots.enumerated()), id: \.offset) { _, url in
                    HStack {
                        Text(url.lastPathComponent)
                        Spacer()
                        Button("Finder’da göster") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                            scan.logAccess(.finder)
                        }
                    }
                }
                Divider()
                Text("Seçimi unutmak macOS izinlerini değiştirmez. Arın’ın kayıtlı erişimlerini aşağıdan yönetebilirsin.").foregroundStyle(.secondary)
                HStack {
                    Button("Seçimi unut…") { confirmation = .forget }.disabled(roots.isEmpty || scan.session != nil)
                    Button("macOS izinlerini aç") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders"),
                           !NSWorkspace.shared.open(url) { notice = "Sistem Ayarları → Gizlilik ve Güvenlik → Dosyalar ve Klasörler" }
                    }
                }
            }
            card("Arın’ın kayıtlı klasör erişimleri", "folder.badge.minus") {
                StoredAccessView(accesses: live.accesses, complete: readable)
            }
            card("Bu oturumdaki erişimler", "clock") {
                if scan.accessEvents.isEmpty { Text("Henüz erişim kaydı yok.") }
                ForEach(scan.accessEvents) { event in
                    LabeledContent(event.event.rawValue) { Text(event.date, style: .time) }
                }
                Text("Son 50 olay bellekte tutulur. Dosya adları kaydedilmez.").foregroundStyle(.secondary)
                if !scan.accessEvents.isEmpty { Button("Olay listesini temizle") { scan.clearAccessLog() } }
            }
        }
    }

    private var tickets: Int { example.records.reduce(0) { $0 + $1.tickets } }
    private var readable: Bool { overview?.isComplete == true }

    @ViewBuilder private var disks: some View {
        card("Bağlı diskler", "externaldrive") {
            if demo {
                LabeledContent("Macintosh HD", value: "Bekleyen kayıt yok")
                Toggle("Arşiv SSD bağlı", isOn: $example.attached).toggleStyle(.switch)
                    .onChange(of: example.attached) {
                        notice = example.attached ? "Arşiv SSD bağlandı. Otomatik geri alma yapılmadı." : "Arşiv SSD ayrıldı."
                    }
                LabeledContent("Arşiv SSD • \(tickets) açık kayıt", value: !example.attached ? "Disk bekleniyor" : example.locked ? "Kilitli" : "Bağlı")
                if example.attached && tickets > 0 {
                    Button(example.locked ? "Güvenliği incele" : "Klasör erişimini incele") { tab = example.locked ? 2 : 0 }
                }
            } else {
                if let overview {
                    ForEach(overview.disks) { disk in
                        HStack {
                            Label(disk.name ?? "Bağlı olmayan disk", systemImage: "externaldrive")
                            Spacer()
                            switch disk.connection {
                            case .unidentified: Text("Disk kimliği doğrulanamadı").foregroundStyle(.orange)
                            case .disconnected: Text("Disk bekleniyor").foregroundStyle(.secondary)
                            case .connected: Text("Bağlı").foregroundStyle(.green)
                            }
                            Text(disk.waiting.map { "\($0) açık kayıt" } ?? "Kayıt sayısı bilinmiyor")
                        }
                    }
                    if !overview.isComplete { Button("Depo durumunu incele") { tab = 2 } }
                } else { ProgressView() }
            }
        }
        card("Disk yeniden bağlandığında", "bell") {
            Text("Merkez açıkken bağlantı değişiklikleri burada gösterilir. Aynı adla bağlanan başka bir disk kabul edilmez. Geri alma kendiliğinden başlamaz.")
        }
    }

    @ViewBuilder private var security: some View {
        card("Şifreli geri alma deposu", "lock.shield") {
            if demo {
                LabeledContent("Anahtar", value: example.locked ? "Kilitli" : "Kullanılabilir")
                Button(example.locked ? "Örnek kilidi aç" : "Kilitle") { example.locked.toggle() }
            } else if let status = live.status {
                Text(status.state.privacyTitle).font(.title3.bold())
                Text(status.state.privacyDetail)
                if status.summaries != nil { Text("Geçmiş özetleri eksik olabilir.").foregroundStyle(.orange) }
                LabeledContent("Hasarlı / açılamayan kayıt", value: "\(status.damagedTickets) / \(status.unopenedTickets)")
                if let excluded = status.isExcludedFromBackup {
                    LabeledContent("Yedekleme dışında", value: excluded ? "Evet" : "Hayır")
                }
            } else { ProgressView() }
        }
        card("Bu Mac’te tutulan veriler", "internaldrive") {
            LabeledContent("Özetler", value: "\(demo ? example.records.count : live.summaries)")
            LabeledContent("Açık / kapalı geri alma kayıtları", value: demo ? "\(tickets) / 0" : readable ? "\(live.openTickets) / \(live.closedTickets)" : "Bilinmiyor")
            if demo {
                Picker("Özetleri sakla", selection: $example.historyDays) {
                    ForEach([30, 90, 180], id: \.self) { Text("\($0) gün") }
                }
                Picker("Kapalı kayıtları sakla", selection: $example.closedDays) {
                    ForEach([7, 30, 90], id: \.self) { Text("\($0) gün") }
                }
            } else {
                LabeledContent("Özetler / kapalı kayıtlar", value: "\(HistoryRetention.days()) gün / \(RestoreRetention.days()) gün")
            }
            Text("Doğrulanamayan açık kayıtlar için 90 günlük süre kapalı.").foregroundStyle(.secondary)
            Button("Klasör erişimini yönet") { tab = 0 }
        }
    }

    private var selection: [PrivacyExample.Summary] { example.selected(period, now: anchor) }
    private var affected: Int { selection.reduce(0) { $0 + $1.tickets } }

    @ViewBuilder private var history: some View {
        card("Geçmişi sil", "clock.arrow.circlepath") {
            Picker("Dönem", selection: $period) {
                ForEach(PrivacyPeriod.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).onChange(of: period) { consent = false }
            if demo {
                LabeledContent("Silinecek özet", value: "\(selection.count)")
                LabeledContent("Etkilenen geri alma kaydı", value: "\(affected)")
                if affected > 0 {
                    Toggle("Bu öğeleri artık Arın’dan geri alamayacağımı anlıyorum.", isOn: $consent)
                }
                Button("Örnek geçmişi sil…", role: .destructive) { confirmation = .erase }
                    .disabled(selection.isEmpty || (affected > 0 && !consent))
            } else {
                LiveDeletionView(period: period, deletion: deletion)
            }
        }
        card("Neler korunur?", "checkmark.shield") {
            Text("Geçmişi silmek Çöp Sepeti’ni boşaltmaz. Kişisel dosyalar, koruma listesi ve macOS izinleri değişmez. Silinen kayıtların içindeki klasör erişimleri de kaldırılır.")
        }
    }
}
