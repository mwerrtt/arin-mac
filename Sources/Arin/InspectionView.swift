import SwiftUI

struct InspectionSetup: View {
    @Environment(\.dismiss) private var dismiss
    @State private var roots: [URL] = []
    @State private var projects: [URL] = []
    @State private var discover = false
    let expert: Bool
    let begin: (ScanRequest, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text("Akıllı Tarama").font(.title.bold())
                Spacer()
                Button("Vazgeç") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label("Yalnızca seçtiğin klasörler incelenir. Dosyaların değişmez.", systemImage: "lock.shield")
                .foregroundStyle(.secondary)
            HStack {
                Button("Klasör ekle…", systemImage: "folder.badge.plus") { choose(project: false) }
                if expert { Button("Proje ekle…", systemImage: "hammer") { choose(project: true) } }
            }.controlSize(.large)
            ScrollView {
                if roots.isEmpty && projects.isEmpty {
                    ContentUnavailableView("Klasör seç", systemImage: "folder",
                        description: Text("Başlamak için İndirilenler gibi bir klasör ekle."))
                }
                ForEach(roots + projects, id: \.self) { url in
                    HStack {
                        Image(systemName: projects.contains(url) ? "hammer" : "folder.fill").foregroundStyle(Color.accentColor)
                        Text(url.path(percentEncoded: false)).lineLimit(1).truncationMode(.middle).help(url.path)
                        Spacer()
                        Button { roots.removeAll { $0 == url }; projects.removeAll { $0 == url } } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.plain).accessibilityLabel("Listeden çıkar")
                    }.padding(8)
                }
            }.frame(height: 150).background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            Toggle("Seçtiğim konumlarda projeleri otomatik keşfet", isOn: $discover)
            Divider()
            HStack {
                Button("Örnek verilerle dene") { begin(ScanRequest(roots: []), true) }.buttonStyle(.link)
                Spacer()
                Button("Taramayı başlat") {
                    begin(ScanRequest(roots: roots, projects: projects, discoverProjects: discover), false)
                }.buttonStyle(.borderedProminent).controlSize(.large).disabled(roots.isEmpty && projects.isEmpty)
            }
        }.padding(26).frame(width: 560)
    }

    private func choose(project: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Ekle"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !projects.contains(url) {
            if project {
                roots.removeAll { $0 == url }
                projects.append(url)
            } else if !roots.contains(url) { roots.append(url) }
        }
    }
}

struct InspectionProgress: View {
    @ObservedObject var scan: Inspection
    @AppStorage("showBee") private var showBee = true

    var body: some View {
        let progress = scan.progress
        HStack(spacing: 38) {
            VStack(alignment: .leading, spacing: 18) {
                Text(scan.sample ? "Örnek tarama" : "Akıllı Tarama").font(.system(size: 35, weight: .bold))
                Text(scan.stopping ? "Durduruluyor…" : scan.paused ? "Duraklatıldı" :
                     (progress.activeCategory?.label ?? "Klasörler") + " inceleniyor")
                    .font(.title3).foregroundStyle(.secondary)
                if let fraction = progress.fractionCompleted {
                    Text("%\(Int(fraction * 100))").font(.system(size: 46, weight: .bold)).monospacedDigit()
                    ProgressView(value: fraction)
                } else if scan.paused {
                    Label("Beklemede", systemImage: "pause.circle")
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                HStack {
                    Text("\(progress.processedItems) öğe tarandı")
                    Spacer()
                    Label(progress.elapsed.formatted(.time(pattern: .minuteSecond)), systemImage: "clock")
                }.monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    Button(scan.paused ? "Devam et" : "Duraklat", systemImage: scan.paused ? "play.fill" : "pause.fill") {
                        scan.togglePause()
                    }
                    Button("Durdur", action: scan.stop).buttonStyle(.plain)
                }.controlSize(.large).disabled(scan.stopping)
                Label("Tarama sırasında dosyaların değişmez.", systemImage: "checkmark.shield")
                    .foregroundStyle(.secondary)
            }.frame(maxWidth: 410, alignment: .leading)
            if showBee {
                Mascot(resting: scan.paused || scan.stopping).frame(maxWidth: 340, maxHeight: 260)
                    .overlay(alignment: .bottomLeading) {
                        Image(systemName: "folder.fill").font(.system(size: 59)).foregroundStyle(.blue.gradient)
                    }
            }
        }.padding(.horizontal, 54).frame(maxHeight: .infinity)
    }
}

struct InspectionResults: View {
    @ObservedObject var scan: Inspection
    let report: ScanReport
    let restart: () -> Void
    @AppStorage("showBee") private var showBee = true
    @State private var detail: ScanItem?
    @State private var reviewing = false
    @State private var issues = false
    @State private var filter = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(scan.sample ? "Örnek sonuçlar" : "Tarama sonuçları").font(.system(size: 30, weight: .bold))
                    Text("\(report.total.count) aday  ·  \(Volume.format(report.total.logicalSize))  ·  Salt okunur")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if showBee { Mascot().frame(width: 112, height: 78) }
                Button("Yeni tarama", action: restart)
            }
            HStack {
                TextField("Ad veya konum ara", text: $filter).textFieldStyle(.roundedBorder).frame(maxWidth: 300)
                Spacer()
                if !report.issues.isEmpty {
                    Button("\(report.issues.count) uyarı", systemImage: "exclamationmark.triangle") { issues = true }
                }
            }
            Divider()
            let items = report.items.filter { filter.isEmpty || $0.location.path.localizedCaseInsensitiveContains(filter) }
            if items.isEmpty {
                ContentUnavailableView(filter.isEmpty ? "İncelenecek öğe bulunamadı" : "Eşleşme yok",
                                       systemImage: "magnifyingglass",
                                       description: Text(report.issues.isEmpty ? "Başka bir klasör veya arama dene." : "Atlanan konumlar için uyarılara bak."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { item in
                            row(item)
                            Divider()
                        }
                    }
                }
            }
            HStack {
                Text("\(scan.selected.count) öğe seçildi  ·  \(Volume.format(scan.bytes))").font(.title3.bold())
                Spacer()
                Button("Seçimi gözden geçir", systemImage: "arrow.right") { reviewing = true }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(scan.selected.isEmpty)
            }
        }.padding(.horizontal, 46).padding(.vertical, 20)
        .sheet(item: $detail) { item in
            VStack(alignment: .leading, spacing: 14) {
                Text(item.location.lastPathComponent).font(.title2.bold())
                Text(item.location.path(percentEncoded: false)).font(.body.monospaced()).textSelection(.enabled)
                Text(item.reason.explanation)
                Text("Boyut \(Volume.format(item.logicalSize))  ·  Diskte \(Volume.format(item.allocatedSize))")
                if let date = item.modified { Text("Son değişiklik \(date.formatted())").foregroundStyle(.secondary) }
                Button("Kapat") { detail = nil }.keyboardShortcut(.cancelAction)
            }.padding(24).frame(width: 500)
        }
        .sheet(isPresented: $issues) {
            VStack(alignment: .leading) {
                Text("Atlanan konumlar").font(.title2.bold())
                Text("Bazı boyutlar eksik olabilir.").foregroundStyle(.secondary)
                List(report.issues.indices, id: \.self) { i in
                    let issue = report.issues[i]
                    Text(issue.kind.label).bold()
                    Text(issue.location.path(percentEncoded: false)).foregroundStyle(.secondary)
                }
                Button("Kapat") { issues = false }.keyboardShortcut(.cancelAction)
            }.padding().frame(width: 540, height: 350)
        }
        .sheet(isPresented: $reviewing) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Seçimi gözden geçir").font(.title2.bold())
                Text("Bu sürüm yalnızca inceleme yapar. Hiçbir dosya taşınmaz veya silinmez.")
                List(scan.choices) { item in
                    Text(item.location.path(percentEncoded: false)).font(.body.monospaced())
                    Text(item.reason.explanation).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Seçilen boyut  ·  \(Volume.format(scan.bytes))").bold()
                    Spacer()
                    Button("Geri dön") { reviewing = false }.keyboardShortcut(.cancelAction)
                }
            }.padding(22).frame(width: 570, height: 370)
        }
    }

    private func row(_ item: ScanItem) -> some View {
        let allowed = scan.canSelect(item)
        let suggested = item.isRecommended && allowed
        return HStack(spacing: 16) {
            if allowed {
                Toggle(item.location.lastPathComponent, isOn: Binding(get: { scan.selected.contains(item.id) },
                                                                        set: { _ in scan.toggle(item) }))
                    .toggleStyle(.checkbox).labelsHidden().controlSize(.large)
            } else {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 18)
            }
            Button { detail = item } label: {
                HStack(spacing: 12) {
                    Image(systemName: item.category.icon).font(.title2).foregroundStyle(Color.accentColor).frame(width: 28)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.location.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                        Text(item.category.label).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(!allowed ? "Kilitli" : suggested ? "Düşük risk" : "İncele",
                          systemImage: !allowed ? "lock" : suggested ? "checkmark.shield" : "info.circle")
                        .foregroundStyle(!allowed ? Color.secondary : suggested ? .green : .orange)
                        .frame(width: 110, alignment: .leading)
                    Text(Volume.format(item.logicalSize)).monospacedDigit().frame(width: 100, alignment: .trailing)
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.frame(height: 56).padding(.horizontal, 4)
    }
}
