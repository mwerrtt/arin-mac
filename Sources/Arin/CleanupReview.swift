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
    @State private var showingReceipt = false
    @State private var draft = RestoreDraft()
    @State private var restoring = Set<ScanItem.ID>()
    @State private var choosing = true
    @State private var daily: Int64?
    @State private var previous: Int64?
    @State private var lowerBound = false
    private var targets: [ScanItem] { flow.simulatedMoves.filter { restoring.contains($0.id) } }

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
                Text("\(draft.targets.count) öğe geri yüklenebilir · \(targets.count - draft.targets.count) atlandı")
                List(draft.targets, id: \.self) { Text($0.path(percentEncoded: false)) }
                done
            }
        }.padding(24).frame(width: 760, height: 550, alignment: .topLeading)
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
                    if !scan.sample {
                        FileActions(open: { [roots = scan.request.roots + scan.request.projects] in
                            try await ItemAccess.open(ItemTarget(item), for: $0, scopes: roots)
                        }, logAccess: scan.logAccess)
                    }
                    Button("Koruma listesine ekle", systemImage: "shield") {
                        scan.protect(item)
                        dismiss()
                    }
                    Text("Koruma Arın kapanana kadar geçerli.").font(.caption).foregroundStyle(.secondary)
                    Button("Seçimden çıkar") { scan.toggle(item); dismiss() }
                }
            }
        }
        .sheet(isPresented: $showingReceipt) { ReceiptSheet(receipt: receipt) }
        .sheet(isPresented: $showingSkipped) { skippedList }
        .interactiveDismissDisabled(flow.stage == .running || flow.stage == .stopping)
        .task { await flow.prepare(report: report, request: scan.request, selection: scan.selected, sample: scan.sample) }
        .task(id: flow.stage) {
            if flow.stage == .summary {
                if scan.sample {
                    let example = HistoryDisplay.example(at: Date())
                    daily = example.day.difference
                    previous = example.runs.first?.moved.allocatedSize
                } else {
                    let ids = flow.entries.compactMap { item -> String? in
                        guard case let .identified(id) = item.volume else { return nil }
                        return id
                    }
                    guard ids.count == flow.entries.count, !ids.isEmpty else { return }
                    let disks = Array(Set(ids))
                    if disks.count == 1, let id = disks.first {
                        daily = await HistoryStore.shared.today(on: id)?.difference
                    }
                    let figures = await HistoryStore.shared.previousCompleted(on: disks)?.figures
                    previous = figures?.moved.allocatedSize
                    lowerBound = (figures?.unknown.count ?? 0) > 0
                }
            }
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
                if flow.stage == .summary && scan.sample && !flow.stopped && flow.simulatedSkips.isEmpty && !flow.simulatedMoves.isEmpty {
                    BeeSprite(pose: .joy, playing: true).frame(width: 108, height: 96)
                } else if flow.stage == .summary {
                    BeeSprite(pose: .wait, playing: false).frame(width: 86, height: 75)
                } else {
                    Mascot().frame(width: 96, height: 65)
                }
            }
        }
    }
    private var plan: some View {
        Group {
            HStack {
                BeeSprite(pose: .scan, playing: showBee).frame(width: showBee ? 88 : 0, height: 78).clipped()
                VStack(alignment: .leading, spacing: 5) {
                    Text("Son kontrol").font(.title.bold())
                    Text("\(flow.entries.count) öğe · Detayları incelemek için bir öğe seç.").foregroundStyle(.secondary)
                }
                Spacer()
                Text(Volume.format(flow.estimatedBytes)).font(.largeTitle.bold().monospacedDigit())
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(ScanCategory.allCases, id: \.self) { category in
                        let group = flow.entries.filter { $0.category == category }
                        if !group.isEmpty {
                            HStack {
                                Label(category.label, systemImage: category.icon).bold()
                                Spacer()
                                Text(Volume.format(group.reduce(0) { $0 + $1.allocatedSize }))
                            }.foregroundStyle(Color.accentColor).padding(.vertical, 9)
                            ForEach(group) { item in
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
                    }
                }
                if flow.entries.isEmpty { Text("Provaya uygun öğe kalmadı.").padding() }
            }
            skipsButton
            Label("Kalıcı silme yapılmaz. Çöp Sepeti otomatik boşaltılmaz.", systemImage: "lock.shield")
                .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            HStack {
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
            let completed = flow.demo.completed.count
            let items = flow.demo.items
            let colors: [Color] = items.indices.map { index in
                if index < completed { return items[index].category == .developer ? .orange : .accentColor }
                return index == completed ? Color.accentColor.opacity(0.38) : .secondary.opacity(0.18)
            }
            VStack(spacing: 10) {
                HStack {
                    if items.indices.contains(completed) {
                        Label(items[completed].location.lastPathComponent, systemImage: items[completed].category.icon)
                            .lineLimit(1).truncationMode(.middle).font(.headline)
                    }
                    Spacer()
                    Text(flow.shielding ? "Koruma denetimi" : "Örnek işlem").foregroundStyle(.secondary)
                }
                HoneyProgress(fraction: flow.demo.fraction, paused: paused, shielding: flow.shielding, segments: colors, weights: items.map(\.logicalSize))
                HStack {
                    Label("\(flow.simulatedMoves.count) örnek taşıma", systemImage: "checkmark.circle").foregroundStyle(.mint)
                    Label("\(flow.simulatedSkips.count) atlandı", systemImage: "shield").foregroundStyle(.orange)
                    Spacer()
                    Text(Volume.format(flow.simulatedMoves.reduce(0) { $0 + $1.allocatedSize }))
                }.font(.headline)
            }.padding(14).background(Color.accentColor.opacity(0.075), in: RoundedRectangle(cornerRadius: 16))
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        let skipped = index < completed && item.category == .developer
                        HStack(spacing: 12) {
                            Image(systemName: skipped ? "shield.fill" : index < completed ? "checkmark.circle.fill" : item.category.icon)
                                .foregroundStyle(skipped ? Color.orange : index < completed ? .mint : .secondary)
                            Text(item.location.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(skipped ? "Atlandı · Xcode açık (örnek)" : index < completed ? "Tamamlandı" : index == completed && !paused ? "İşleniyor" : "Bekliyor")
                                .foregroundStyle(skipped ? Color.orange : .secondary)
                            Text(Volume.format(item.logicalSize)).monospacedDigit().frame(width: 90, alignment: .trailing)
                        }.frame(height: 38)
                        if index + 1 < items.count { Divider() }
                    }
                }.padding(.horizontal, 14).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
            Text("Durdurduğunda tamamlanan adımlar korunur, kalanlar işlenmez.").foregroundStyle(.secondary)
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
    private var receipt: CleanupReceipt {
        let selected = report.items.filter { scan.selected.contains($0.id) }.reduce(Int64(0)) { $0 + $1.allocatedSize }
        return CleanupReceipt(sample: scan.sample, stopped: flow.stopped,
                              count: flow.result?.estimate.count ?? flow.simulatedMoves.count, selected: selected,
                              eligible: flow.result?.estimate.allocatedSize ?? flow.simulatedMoves.reduce(0) { $0 + $1.allocatedSize },
                              daily: daily, previous: previous, lowerBound: lowerBound)
    }

    private var summary: some View {
        let record = receipt
        return Group {
            title(flow.simulatedSkips.isEmpty || flow.stopped ? record.status :
                  "\(record.count) örnek taşıma, \(flow.simulatedSkips.count) öğe atlandı")
            HStack {
                ForEach(0..<3, id: \.self) { index in
                    let row = record.metrics[index]
                    VStack(alignment: .leading, spacing: 8) {
                        Text(row.0).font(.callout)
                        Text(row.1).font(.title2.bold().monospacedDigit())
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    .background([Color.purple, .blue, .mint][index].opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                }
            }
            HStack(spacing: 20) {
                if showBee { HistoryJar(bytes: daily) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Günlük boş alan değişimi · " + HistoryDisplay.delta(daily)).font(.headline)
                    Text(record.comparison)
                    Text("Bu provada dosya taşınmadı. Kavanoz günlük ölçümü gösterir.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(.horizontal, 12).background(.orange.opacity(0.075), in: RoundedRectangle(cornerRadius: 14))
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(record.count) uygun öğe · \(flow.skipped.count + flow.simulatedSkips.count) atlandı")
                    if flow.stopped { Text("\(flow.entries.count - flow.demo.completed.count) öğe işlenmedi.") }
                    ForEach(flow.simulatedSkips) { item in
                        Label(item.location.lastPathComponent + " · Xcode açık (örnek)", systemImage: "checkmark.shield")
                            .foregroundStyle(.orange)
                    }
                    skipsButton
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Makbuz", systemImage: "doc.richtext") { showingReceipt = true }
                Spacer()
                if scan.sample && !flow.simulatedMoves.isEmpty {
                    Button("Geri alınacakları seç", systemImage: "arrow.uturn.backward") {
                        restoring = Set(flow.simulatedMoves.map(\.id))
                        choosing = true
                        flow.stage = .restore
                    }
                }
                done
            }.controlSize(.large)
        }
    }

    private var done: some View {
        Button("Bitti") { dismiss() }.buttonStyle(.borderedProminent)
    }

    @ViewBuilder private var restore: some View {
        if choosing {
            title("Geri alınacakları seç")
            List(flow.simulatedMoves) { item in
                Toggle(item.location.lastPathComponent, isOn: Binding(get: { restoring.contains(item.id) }, set: { enabled in
                    if enabled { restoring.insert(item.id) } else { restoring.remove(item.id) }
                }))
            }
            HStack {
                Button("Vazgeç") { flow.stage = .summary }
                Spacer()
                Button("Çakışmaları incele") { draft = RestoreDraft(); choosing = false }
                    .disabled(restoring.isEmpty).buttonStyle(.borderedProminent)
            }
        } else {
            ConflictReview(items: targets, draft: $draft, cancel: { choosing = true }, finish: { flow.stage = .restored })
        }
    }
}
