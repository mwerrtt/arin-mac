import SwiftUI
import QuickLook
import UserNotifications

struct RestoreLauncher: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Geri al · Örnek", systemImage: "arrow.uturn.backward") {
            openWindow(id: "restore-demo")
            NSApp.activate()
        }
    }
}

struct RestoreCenter: View {
    @ObservedObject var model: RestoreDemo
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var preview: URL?
    @State private var detail: RestoreExample?
    @State private var folderChoice = 0
    @State private var denied = false
    @State private var previewError = false
    @AppStorage("showBee") private var showBee = true
    @AppStorage("beeTalk") private var talk = BeeTalk.important
    @AppStorage("restorePersonality") private var personality = RestorePersonality.guide

    private var accent: Color {
        switch model.stage {
        case .select: .accentColor
        case .progress: .purple
        case .conflict: .orange
        case .result: model.successes == 0 ? .orange : .mint
        }
    }
    private var title: String {
        switch model.stage {
        case .select: "Neleri geri alalım?"
        case .progress: model.stopping ? "İşlem durduruluyor" : "Dosyalar geri yükleniyor"
        case .conflict: "Bu ad zaten kullanılıyor"
        case .result: "\(model.successes) dosya geri yüklendi"
        }
    }
    private var help: String {
        switch model.stage {
        case .select: "Yalnızca görünür ve seçili öğeler örnek işleme dahil edilir."
        case .progress: "Durdurursan devam eden öğe tamamlanır. Sıradakiler bekler."
        case .conflict: "Mevcut dosya korunacak. İstersen yeni bir ad seçebilirsin."
        case .result: model.successes == model.items.count ? "Tüm örnek öğeler tamamlandı." :
            "\(model.items.count - model.successes) öğe Çöp Sepeti’nde kaldı. Ayrıntılar için bir satır seç."
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 16) {
                if showBee {
                    RestoreBee(stage: model.stage, personality: personality, success: model.successes == model.items.count,
                               offline: model.results.values.contains(.offline))
                        .frame(width: 114, height: 108)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("ÖRNEK  •  GERÇEK DOSYALAR DEĞİŞMEZ").tracking(1.2).font(.caption.bold()).foregroundStyle(accent)
                    Text(title).font(.system(size: 28, weight: .bold))
                    Text(help).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if showBee {
                    Menu {
                        Picker("Bız’ın kişiliği", selection: $personality) {
                            ForEach(RestorePersonality.allCases, id: \.self) { Text($0.rawValue) }
                        }
                    } label: { Image(systemName: "sparkles") }.fixedSize().help("Bız’ın kişiliği")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.stage {
                    case .select: filters
                    case .progress:
                        Text(model.message).font(.headline)
                        ProgressView(value: Double(model.results.count), total: Double(max(1, model.items.count))).tint(accent)
                    case .conflict:
                        if let item = model.current { comparison(item) }
                    case .result: Text("İşlem ayrıntıları").font(.headline)
                    }
                    if model.stage != .conflict { rows }
                    if model.stage == .select {
                        info("Başlamadan önce", "Ad çakışması olursa sana soracağım. Hiçbir dosyanın üzerine yazılmayacak.", "checkmark.shield", .blue)
                    } else if model.stage == .result, let failed = model.items.first(where: { model.results[$0.id] == .missing }) {
                        Button { detail = failed } label: {
                            info(failed.name + " için klasör gerekli", "Örnek klasörü yeniden seçip yalnızca bu dosyayı denemek için tıkla.", "folder.badge.questionmark", .orange)
                        }.buttonStyle(.plain)
                    }
                }.padding(3)
            }
            if showBee && talk.speaks(important: model.stage == .conflict || model.stage == .result) {
                Label(personality.line(model.stage, success: model.successes == model.items.count), systemImage: "hexagon.fill")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.controlSize(.large)
        }
        .padding(.horizontal, 32).padding(.vertical, 20).frame(minWidth: 790, minHeight: 560)
        .background(LinearGradient(colors: [accent.opacity(0.11), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
        .onAppear { model.visible = true }
        .onDisappear { model.visible = false }
        .onChange(of: phase) { model.visible = phase == .active }
        .quickLookPreview($preview)
        .sheet(item: $detail, onDismiss: { folderChoice = 0 }) { item in resolution(item) }
        .alert("Önizleme açılamadı", isPresented: $previewError) { Button("Tamam") {} }
        .alert("Bildirim izni yok", isPresented: $denied) {
            Button("Tamam") {}
        } message: { Text("Karar bekleyen işlemi menü çubuğundan izleyebilirsin.") }
    }

    private func info(_ title: String, _ text: String, _ icon: String, _ color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(color)
                Text(text).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(16).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }

    private var filters: some View {
        VStack(spacing: 12) {
            HStack {
                Picker("Oturum", selection: $model.filter.session) {
                    Text("Tüm oturumlar").tag("Tümü")
                    ForEach(["Bugün · 14.32", "Dün · 10.15"], id: \.self) { Text($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .onChange(of: model.filter.session) { model.filter.day = "Tümü" }
                TextField("Dosya veya klasör ara", text: $model.filter.query).textFieldStyle(.roundedBorder)
            }
            HStack {
                filter("Tarih", $model.filter.day, ["Bugün", "Dün"]).disabled(model.filter.session != "Tümü")
                filter("Tür", $model.filter.category, ["Belge", "Görsel", "Arşiv"])
                filter("Disk", $model.filter.disk, ["Macintosh HD", "Arşiv SSD"])
                Spacer()
                let ids = Set(model.filter.visible.map(\.id))
                let all = ids.isSubset(of: model.selected)
                Button(all ? "Seçimi kaldır" : "Tümünü seç") {
                    if all { model.selected.subtract(ids) } else { model.selected.formUnion(ids) }
                }.disabled(ids.isEmpty)
            }
        }
    }

    private func filter(_ label: String, _ value: Binding<String>, _ options: [String]) -> some View {
        Picker(label, selection: value) {
            ForEach(["Tümü"] + options, id: \.self) { Text($0) }
        }.fixedSize()
    }

    private var rows: some View {
        let list = model.stage == .select ? model.filter.visible : model.items
        return VStack(spacing: 0) {
            if list.isEmpty { ContentUnavailableView("Eşleşme yok", systemImage: "magnifyingglass") }
            ForEach(list) { item in
                if item.id != list.first?.id { Divider() }
                HStack(spacing: 14) {
                    if model.stage == .select {
                        Toggle(item.name, isOn: Binding(get: { model.selected.contains(item.id) }, set: {
                            if $0 { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                        })).labelsHidden().toggleStyle(.checkbox)
                    }
                    Image(systemName: item.symbol).font(.title2).foregroundStyle(accent)
                        .frame(width: 38, height: 38).background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 4) {
                        if case let .restored(name) = model.results[item.id], name != item.name {
                            Text(name).font(.headline).lineLimit(1)
                            Text("Önceki adı \(item.name) · \(item.folder)").foregroundStyle(.secondary)
                        } else {
                            Text(item.name).font(.headline)
                            Text("\(item.disk) › \(item.folder)").foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if model.stage == .select {
                        Text(item.session).foregroundStyle(.secondary)
                        Text(item.size).frame(width: 80, alignment: .trailing)
                    } else if let result = model.results[item.id] {
                        Label(result.completed && result != .restored(item.name) ? "Yeni adla" : result.title, systemImage: result.completed ? "checkmark.circle.fill" : "exclamationmark.triangle")
                            .foregroundStyle(result.completed ? Color.green : .orange)
                        if model.stage == .result {
                            Button("İncele", systemImage: "chevron.right") { detail = item }.labelStyle(.iconOnly)
                        }
                    } else {
                        Text(item.id == model.current?.id ? "Hedef kontrol ediliyor" : "Sırada").foregroundStyle(.secondary)
                    }
                }.frame(height: 60).contentShape(Rectangle()).onTapGesture {
                    if model.stage == .result { detail = item }
                }
            }
        }.padding(.horizontal, 18).padding(.vertical, 5).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func comparison(_ item: RestoreExample) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                ForEach([false, true], id: \.self) { incoming in
                    VStack(alignment: .leading, spacing: 10) {
                        Label(incoming ? "Çöp Sepeti" : item.folder, systemImage: incoming ? "trash" : "folder")
                            .foregroundStyle(.secondary)
                        Text(item.name).font(.title3.bold())
                        Text(incoming ? "\(item.size) · 18 Aralık, 14.20" : "6 MB · 22 Aralık, 09.45")
                        Button("Quick Look · Örnek görsel", systemImage: "eye") {
                            preview = Bundle.assets.url(forResource: incoming ? "HistoryBee" : "Biz", withExtension: "png")
                            previewError = preview == nil
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            Picker("Karar", selection: $model.draft.choice) {
                ForEach(RestoreDraft.Choice.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            switch model.draft.choice {
            case .both: Label("Önerilen ad · \(item.suggested)", systemImage: "doc.on.doc")
            case .skip: Text("Bu dosya Çöp Sepeti’nde kalır.")
            case .rename:
                TextField("Uzantı dahil yeni ad", text: $model.draft.name).textFieldStyle(.roundedBorder)
                if !model.validDecision { Text("Farklı ve geçerli bir dosya adı gir.").foregroundStyle(.orange) }
            }
            if model.draft.choice != .rename {
                Toggle("Bu işlemde kalan tüm ad çakışmalarına uygula", isOn: $model.draft.applyAll)
            }
        }
    }

    private func resolution(_ item: RestoreExample) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(item.name).font(.title2.bold())
            Text("\(item.disk) › \(item.folder)").foregroundStyle(.secondary)
            if let outcome = model.results[item.id] {
                switch outcome {
                case .restored(let name): Text("Örnek hedef · \(name)")
                case .offline: Text("Arşiv SSD’yi aynı disk kimliğiyle yeniden bağlaman gerekir.")
                case .missing:
                    Text("Özgün klasör bulunamadı. Bir örnek hedef seç.")
                    Picker("Klasör", selection: $folderChoice) {
                        Text("Seç…").tag(0)
                        Text("Macintosh HD › Belgeler/Proje").tag(1)
                        Text("Arşiv SSD › Belgeler/Proje").tag(2)
                    }
                    if folderChoice == 1 {
                        Text("Aynı diskte yeniden oluşturulmuş klasör. Yeni hedefi onaylaman gerekiyor.")
                    } else if folderChoice == 2 {
                        Text("Disk kimliği farklı. Bu klasör kullanılamaz.").foregroundStyle(.orange)
                    }
                case .cancelled, .skipped: Text("Yalnızca bu öğe yeniden denenecek.")
                }
                if !outcome.completed {
                    Text("Finder’da Çöp Sepeti’ni aç, öğeyi seç ve Dosya → Geri Koy seçeneğini kontrol et.")
                    Button(outcome == .missing ? "Yeni hedefi onayla ve dene" :
                           outcome == .offline ? "Örnek diski bağla ve dene" : "Yeniden dene") {
                        detail = nil
                        model.retry(item.id, repair: true)
                    }.buttonStyle(.borderedProminent).disabled(outcome == .missing && folderChoice != 1)
                }
            }
            Button("Kapat") { detail = nil }.keyboardShortcut(.cancelAction)
        }.padding(24).frame(width: 440)
    }

    private var footer: some View {
        HStack {
            switch model.stage {
            case .select:
                Toggle("Karar bildirimi", isOn: Binding(get: { model.notify }, set: { enabled in
                    guard enabled else { model.notify = false; return }
                    guard Bundle.main.bundleIdentifier != nil else { denied = true; return }
                    Task {
                        let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
                        if !ok { denied = true }
                        model.notify = ok
                    }
                }))
                Spacer()
                Button("\(model.chosen.count) öğeyi geri al", systemImage: "arrow.uturn.backward") { model.begin() }
                    .buttonStyle(.borderedProminent).disabled(model.chosen.isEmpty)
            case .progress, .conflict:
                Button("Durdur") { model.stop() }.disabled(model.stopping)
                Spacer()
                if model.stage == .progress {
                    Button("Arka planda sürdür") { model.visible = false; dismiss() }.buttonStyle(.borderedProminent)
                } else {
                    Button(model.draft.choice == .rename ? "Yeni adla kaydet" : model.draft.choice.rawValue) {
                        preview = nil
                        model.decide()
                    }.buttonStyle(.borderedProminent).disabled(!model.validDecision)
                }
            case .result:
                Button("Yeni örnek") { model.reset() }
                Spacer()
                Button("Bitti") { model.reset(); dismiss() }.buttonStyle(.borderedProminent)
            }
        }
    }
}
