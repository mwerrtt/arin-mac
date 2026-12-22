import SwiftUI

struct FileInspector<Actions: View>: View {
    let item: ScanItem
    let close: () -> Void
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.12).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("Dosya detayları", systemImage: item.category.icon).font(.title3.bold())
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Kapat").keyboardShortcut(.cancelAction)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(item.location.lastPathComponent).font(.headline)
                        Text(item.location.path(percentEncoded: false)).textSelection(.enabled).foregroundStyle(.secondary)
                        LabeledContent("Boyut", value: Volume.format(item.logicalSize))
                        LabeledContent("Diskte", value: Volume.format(item.allocatedSize))
                        if let date = item.modified {
                            LabeledContent("Son değişiklik", value: date.formatted(date: .abbreviated, time: .shortened))
                        }
                        Divider()
                        Label(item.reason.explanation, systemImage: item.isRecommended ? "info.circle" : "exclamationmark.triangle")
                            .foregroundStyle(item.isRecommended ? Color.secondary : .orange)
                        actions()
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(20).frame(width: 345).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                .shadow(color: .black.opacity(0.17), radius: 12).padding(8)
        }.transition(.move(edge: .trailing))
    }
}

struct CleanupReview: View {
    @ObservedObject var scan: Inspection
    let report: ScanReport
    @StateObject private var flow = CleanupPresentation()
    @AppStorage("mode") private var mode = Mode.standard
    @AppStorage("showBee") private var showBee = true
    @Environment(\.dismiss) private var dismiss
    @State private var detail: ScanItem?
    @State private var consent = false
    @State private var showingSkipped = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(scan.sample ? "Örnek işlem" : "Salt okunur prova", systemImage: "lock.shield")
                    .foregroundStyle(Color.accentColor)
                Text("Dosyaların değişmez.").foregroundStyle(.secondary)
                Spacer()
                if flow.stage == .planning || (!scan.sample && flow.stage == .running) {
                    Button("İptal") { dismiss() }
                }
            }
            switch flow.stage {
            case .planning: loading("Seçim doğrulanıyor…")
            case .failed:
                Text("Plan hazırlanamadı. Taramayı yenile.")
                Button("Kapat") { dismiss() }
            case .review: plan
            case .running, .stopping:
                if scan.sample { demoProgress } else { loading("Öğeler yeniden denetleniyor…") }
            case .summary: summary
            case .restore: restore
            case .restored:
                title("Geri yükleme provası tamamlandı")
                if let choice = flow.conflict {
                    let targets = flow.demo.restoreTargets(conflict: choice)
                    Text("\(targets.count) öğe geri yüklenebilir · \(flow.demo.completed.count - targets.count) atlandı")
                    List(targets, id: \.self) { Text($0.path(percentEncoded: false)) }
                }
                done
            }
        }.padding(24).frame(width: 730, height: 430, alignment: .topLeading)
        .disabled(detail != nil)
        .overlay {
            if let item = detail {
                FileInspector(item: item, close: { detail = nil }) {
                    if flow.needsApproval(item, expert: mode == .expert) {
                        Toggle("Bu öğeyi provaya dahil etmeyi onaylıyorum.", isOn: $consent)
                        Button("Onayla") {
                            flow.approved.insert(item.id)
                            detail = nil
                        }.disabled(!consent).buttonStyle(.borderedProminent)
                    }
                    Button("Seçimden çıkar") { scan.toggle(item); dismiss() }
                }
            }
        }
        .sheet(isPresented: $showingSkipped) { skippedList }
        .interactiveDismissDisabled(flow.stage == .running || flow.stage == .stopping)
        .task { await flow.prepare(report: report, request: scan.request, selection: scan.selected, sample: scan.sample) }
        .task(id: flow.stage) {
            guard flow.stage == .running else { return }
            if scan.sample { await flow.animateDemo() }
            else { await flow.rehearse(request: scan.request) }
        }
    }

    private func loading(_ text: String) -> some View {
        ProgressView(text).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func title(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 28, weight: .bold))
            Spacer()
            if showBee {
                if flow.stage == .summary && scan.sample && !flow.stopped {
                    BeeSprite(pose: .joy, playing: true).frame(width: 108, height: 96)
                } else {
                    Mascot().frame(width: 96, height: 65)
                }
            }
        }
    }
    private var plan: some View {
        Group {
            title("Temizlik planı")
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(flow.entries) { item in
                        let needs = flow.needsApproval(item, expert: mode == .expert)
                        Divider()
                        Button {
                            consent = false
                            detail = item
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: item.category.icon).foregroundStyle(Color.accentColor)
                                Text(item.location.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Label(needs ? "Ek onay ver" : "Hazır", systemImage: needs ? "info.circle" : "checkmark.shield")
                                    .foregroundStyle(needs ? .orange : .green)
                                Text(Volume.format(item.allocatedSize)).frame(width: 88, alignment: .trailing)
                                Image(systemName: "chevron.right")
                            }.frame(height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                if flow.entries.isEmpty { Text("Provaya uygun öğe kalmadı.").padding() }
            }
            skipsButton
            HStack {
                Text("Tahmini boyut · \(Volume.format(flow.estimatedBytes))").bold()
                Spacer()
                Button("Seçime dön") { dismiss() }
                Button(scan.sample ? "Taşımayı canlandır" : "Provayı başlat") { flow.stage = .running }
                    .buttonStyle(.borderedProminent).disabled(!flow.ready(expert: mode == .expert))
            }.controlSize(.large)
        }
    }

    @ViewBuilder private var skipsButton: some View {
        if !flow.skipped.isEmpty {
            Button("\(flow.skipped.count) atlanan öğeyi incele", systemImage: "shield") { showingSkipped = true }
                .buttonStyle(.link)
        }
    }
    private var skippedList: some View {
        VStack(alignment: .leading) {
            title("Atlanan öğeler")
            List(flow.skipped, id: \.itemID) { skip in
                VStack(alignment: .leading, spacing: 4) {
                    Text(skip.location?.path(percentEncoded: false) ?? "Bilinmeyen öğe").textSelection(.enabled)
                    Label(skip.reason.message, systemImage: "shield").foregroundStyle(.secondary)
                }
            }
            Button(flow.stage == .review ? "Plana dön" : "Sonuca dön") { showingSkipped = false }
        }.padding(20).frame(width: 590, height: 340)
    }

    private var demoProgress: some View {
        let paused = flow.stage == .stopping
        return Group {
            Text(paused ? "Taşıma durdurulsun mu?" : "Taşıma canlandırılıyor").font(.title.bold())
            HoneyProgress(fraction: flow.demo.fraction, paused: paused)
            let completed = flow.demo.completed.count
            ScrollView {
                ForEach(Array(flow.demo.items.enumerated()), id: \.element.id) { index, item in
                    HStack {
                        Text(item.location.lastPathComponent)
                        Spacer()
                        Text(index < completed ? "Tamamlandı" : index == completed && !paused ? "İşleniyor" : "Bekliyor")
                        Text(Volume.format(item.logicalSize)).frame(width: 90, alignment: .trailing)
                    }
                }
            }
            HStack {
                Text("\(completed) / \(flow.demo.items.count) öğe tamamlandı")
                Spacer()
                if paused {
                    Button("Durdur") { flow.stopped = true; flow.stage = .summary }
                    Button("Devam et") { flow.stage = .running }.buttonStyle(.borderedProminent)
                } else { Button("Durdur") { flow.stage = .stopping } }
            }.controlSize(.large)
        }
    }
    private var summary: some View {
        let items = flow.demo.completed
        let count = flow.result?.estimate.count ?? items.count
        let size = flow.result?.estimate.allocatedSize ?? items.reduce(0) { $0 + $1.allocatedSize }
        return Group {
            title(flow.stopped ? "Örnek işlem durduruldu" : "Prova tamamlandı")
            Text(Volume.format(size)).font(.system(size: 48, weight: .bold))
            Text("\(count) öğe · Tahmini disk boyutu").font(.title3)
            Text("Hiçbir öğe taşınmadı. Diskte yer açılmadı.").foregroundStyle(.secondary)
            skipsButton
            Spacer()
            HStack {
                if scan.sample && !items.isEmpty {
                    Button("Geri almayı dene", systemImage: "arrow.uturn.backward") { flow.stage = .restore }
                }
                Spacer()
                done
            }.controlSize(.large)
        }
    }
    private var done: some View {
        Button("Bitti") { dismiss() }.buttonStyle(.borderedProminent)
    }
    private var restore: some View {
        Group {
            title("Taşımayı geri al")
            Text("Örnek çakışma · İlk öğenin konumunda aynı adlı bir öğe var. Üzerine yazılmaz.")
            ScrollView {
                ForEach(flow.demo.completed) { item in
                    Text(item.location.path(percentEncoded: false)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Picker("İlk öğe", selection: $flow.conflict) {
                Text("İkisini de sakla").tag(Optional(CleanupDemo.Conflict.keepBoth))
                Text("Atla").tag(Optional(CleanupDemo.Conflict.skip))
            }.pickerStyle(.radioGroup)
            HStack {
                Button("Vazgeç") { flow.stage = .summary }
                Spacer()
                Button("Seçimi uygula") { flow.stage = .restored }
                    .disabled(flow.conflict == nil).buttonStyle(.borderedProminent)
            }.controlSize(.large)
        }
    }
}
