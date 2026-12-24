import SwiftUI

/// The window of the Restore Center: this Mac, or the example.
struct RestoreHome: View {
    @ObservedObject var live: RestoreModel
    @ObservedObject var example: RestoreDemo
    @Binding var showsExample: Bool
    let logAccess: (AccessEvent) -> Void

    var body: some View {
        Group {
            if showsExample { RestoreCenter(model: example) } else { RestoreLiveCenter(model: live, logAccess: logAccess) }
        }.safeAreaInset(edge: .top, spacing: 0) {
            Picker("Kaynak", selection: $showsExample) {
                Text("Bu Mac").tag(false)
                Text("Örnek").tag(true)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().padding(.top, 14)
        }
    }
}

struct RestoreLiveCenter: View {
    @ObservedObject var model: RestoreModel
    let logAccess: (AccessEvent) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var detail: RestoreListing?
    @State private var denied = false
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
        case .select: return "Neleri geri alalım?"
        case .progress: return model.isStopping ? "İşlem durduruluyor" : "Öğeler geri alınıyor"
        case .conflict:
            if case .folder = model.question?.kind { return "Klasör yeniden oluşturulmuş" }
            return "Bu ad zaten kullanılıyor"
        case .result: return model.successes == 0 ? "Hiçbir öğe geri alınmadı" : "\(model.successes) öğe geri alındı"
        }
    }
    private var help: String {
        switch model.stage {
        case .select: "Yalnızca görünür ve seçili öğeler geri alınır."
        case .progress: "Durdurursan taşınmakta olan öğe tamamlanır, diğerleri Çöp Sepeti’nde kalır."
        case .conflict: "Sen karar verene kadar hiçbir şey taşınmaz."
        case .result: model.isComplete ? "Tüm öğeler yerinde." :
            "\(model.items.count - model.successes) öğe geri alınmadı. Nedenini görmek için satırı seç."
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 16) {
                if showBee {
                    RestoreBee(stage: model.stage, personality: personality, success: model.isComplete,
                               offline: model.results.values.contains(.skipped(.volumeIdentityUnavailable)))
                        .frame(width: 114, height: 108)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 28, weight: .bold))
                    Text(help).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.stage {
                    case .select: selection
                    case .progress:
                        Text(model.message).font(.headline)
                        ProgressView(value: Double(model.results.count), total: Double(max(1, model.items.count))).tint(accent)
                        rows(model.items)
                    case .conflict: question
                    case .result: rows(model.items)
                    }
                }.padding(3)
            }
            if showBee && talk.speaks(important: model.stage == .conflict || model.stage == .result) {
                Label(personality.line(model.stage, success: model.isComplete, example: false), systemImage: "hexagon.fill")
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
        .task { await model.observe() }
        .sheet(item: $detail) { resolution($0) }
        .alert("Bildirim izni yok", isPresented: $denied) {
            Button("Tamam") {}
        } message: { Text("Karar bekleyen işlemi menü çubuğundan izleyebilirsin.") }
    }

    // MARK: Choosing

    @ViewBuilder private var selection: some View {
        if let store = model.store, store.state != .ready {
            HStack {
                RestoreNote(title: store.state.privacyTitle, text: store.state.privacyDetail, icon: "lock.shield", color: .orange)
                if store.state.canRetry { Button("Yeniden dene") { Task { await model.retryStore() } } }
            }
        }
        if let store = model.store, store.unopenedTickets + store.damagedTickets > 0 {
            RestoreNote(title: "\(store.unopenedTickets + store.damagedTickets) kayıt okunamadı",
                        text: "Bu kayıtların öğeleri hâlâ Çöp Sepeti’nde olabilir. Finder’dan geri koyabilirsin.",
                        icon: "doc.badge.ellipsis", color: .orange)
        }
        if model.isLoading {
            ProgressView("Kayıtlar denetleniyor").frame(maxWidth: .infinity).padding(40)
        } else if model.listings.isEmpty {
            // Records that cannot be read are not the same as none.
            let isKnown = model.store.map { $0.state == .ready && $0.unopenedTickets + $0.damagedTickets == 0 } ?? false
            ContentUnavailableView(isKnown ? "Geri alınacak öğe yok" : "Liste gösterilemiyor", systemImage: "tray",
                                   description: Text(isKnown ? "Arın’ın Çöp Sepeti’ne taşıdığı öğeler burada listelenir."
                                                     : "Kayıtlar okunamadığı için geri alınabilecek öğe olup olmadığı bilinmiyor."))
                .frame(maxWidth: .infinity)
        } else {
            filters
            rows(model.visibleListings)
            RestoreNote(title: "Başlamadan önce", text: "Hiçbir dosyanın üzerine yazılmaz. Aynı adda bir öğe varsa sana sorulur.",
                        icon: "checkmark.shield", color: .blue)
        }
    }

    private var filters: some View {
        HStack {
            TextField("Dosya veya klasör ara", text: $model.filter.query).textFieldStyle(.roundedBorder)
            Picker("Tarih", selection: $model.filter.day) {
                Text("Tümü").tag(Date?.none)
                ForEach(Set(model.listings.map { Calendar.current.startOfDay(for: $0.item.ticket.createdAt) }).sorted(by: >), id: \.self) {
                    Text($0.formatted(.dateTime.day().month().locale(Self.turkish))).tag(Date?.some($0))
                }
            }.fixedSize()
            Picker("Tür", selection: $model.filter.category) {
                Text("Tümü").tag(ScanCategory?.none)
                ForEach(ScanCategory.allCases.filter { type in model.listings.contains { $0.category == type } }, id: \.self) {
                    Text($0.label).tag(ScanCategory?.some($0))
                }
            }.fixedSize()
            Picker("Disk", selection: $model.filter.disk) {
                Text("Tümü").tag(String?.none)
                ForEach(Set(model.listings.map(\.item.ticket.identity.volumeID)).sorted(), id: \.self) { id in
                    Text(model.listings.first { $0.item.ticket.identity.volumeID == id }?.disk ?? "Bağlı olmayan disk").tag(String?.some(id))
                }
            }.fixedSize()
            let ids = Set(model.visibleListings.filter(\.canRestore).map(\.id))
            let all = !ids.isEmpty && ids.isSubset(of: model.selected)
            Button(all ? "Seçimi kaldır" : "Tümünü seç") {
                if all { model.selected.subtract(ids) } else { model.selected.formUnion(ids) }
            }.disabled(ids.isEmpty)
        }
    }

    // MARK: Rows

    private func rows(_ list: [RestoreListing]) -> some View {
        LazyVStack(spacing: 0) {
            if list.isEmpty { ContentUnavailableView("Eşleşme yok", systemImage: "magnifyingglass") }
            ForEach(list) { listing in
                if listing.id != list.first?.id { Divider() }
                row(listing)
            }
        }.padding(.horizontal, 18).padding(.vertical, 5).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func row(_ listing: RestoreListing) -> some View {
        HStack(spacing: 14) {
            if model.stage == .select {
                Toggle(listing.name, isOn: Binding(get: { listing.canRestore && model.selected.contains(listing.id) }, set: {
                    if $0 { model.selected.insert(listing.id) } else { model.selected.remove(listing.id) }
                })).labelsHidden().toggleStyle(.checkbox).disabled(!listing.canRestore)
            }
            Image(systemName: listing.category?.icon ?? (listing.item.ticket.kind == .folder ? "folder" : "doc"))
                .font(.title2).foregroundStyle(accent)
                .frame(width: 38, height: 38).background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(listing.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text((listing.disk ?? "Bağlı olmayan disk") + " › " + listing.folder.path(percentEncoded: false))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            switch model.stage {
            case .select, .conflict:
                VStack(alignment: .trailing, spacing: 4) {
                    Text(listing.item.summary.map { Volume.format($0.logicalSize) } ?? "Boyut bilinmiyor")
                    if let note = listing.offer.note { Text(note).font(.callout).foregroundStyle(.orange) }
                    else { Text(Self.date(listing.item.ticket.createdAt)).font(.callout).foregroundStyle(.secondary) }
                }
            case .progress, .result:
                if let status = model.results[listing.id] {
                    Label(status.title, systemImage: status.isRestored ? "checkmark.circle.fill" : "exclamationmark.triangle")
                        .foregroundStyle(status.isRestored ? Color.green : .orange)
                    if model.stage == .result {
                        Button("İncele", systemImage: "chevron.right") { detail = listing }.labelStyle(.iconOnly)
                    }
                } else {
                    Text(listing.id == model.active ? "Denetleniyor" : "Sırada").foregroundStyle(.secondary)
                }
            }
        }.frame(height: 60).contentShape(Rectangle()).onTapGesture {
            if model.stage == .result { detail = listing }
        }.accessibilityElement(children: .contain)
    }

    // MARK: Questions

    @ViewBuilder private var question: some View {
        switch model.question?.kind {
        case let .conflict(conflict): self.conflict(conflict)
        case let .folder(question): folder(question)
        case nil: EmptyView()
        }
    }

    private func conflict(_ conflict: RestoreConflict) -> some View {
        let listing = model.items.first { $0.id == conflict.record.ticket }
        let original = conflict.record.original
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                card("Yerinde duran öğe", "folder", conflict.existing.lastPathComponent, model.existing.map {
                    ($0.isDirectory ? "Klasör" : $0.size.map(Volume.format) ?? "") + " · " + Self.date($0.modified)
                } ?? "Bilgileri okunamadı") { if model.existing != nil { actions(.existing) } }
                card("Çöp Sepeti’ndeki öğe", "trash", original.lastPathComponent,
                     (listing?.item.summary.map { Volume.format($0.logicalSize) } ?? "Boyut bilinmiyor")
                        + " · Taşındı: " + Self.date(conflict.record.movedAt)) { actions(.trashed) }
            }.id(model.question?.id)
            switch conflict.problem {
            case .nameTaken: Text("Bu ad da kullanılıyor. Başka bir ad seç.").foregroundStyle(.orange)
            case let .invalidName(problem): Text(problem.message).foregroundStyle(.orange)
            case nil: EmptyView()
            }
            Picker("Karar", selection: $model.draft.choice) {
                ForEach(RestoreDraft.Choice.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
            switch model.draft.choice {
            case .both:
                let example = ExclusiveMove.numbered(original, 2, isDirectory: listing?.item.ticket.kind == .folder)
                Label("Boştaki ilk ad kullanılır, örneğin “\(example.lastPathComponent)”.", systemImage: "doc.on.doc")
            case .skip: Text("Bu öğe Çöp Sepeti’nde kalır.")
            case .rename:
                TextField("Uzantı dahil yeni ad", text: $model.draft.name).textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await model.decide() } }
                if !model.draft.name.isEmpty, let problem = model.nameProblem { Text(problem.message).foregroundStyle(.orange) }
            }
            if model.draft.choice != .rename {
                Toggle("Bu işlemde kalan tüm ad çakışmalarına uygula", isOn: $model.draft.applyAll)
            }
        }
    }

    private func actions(_ side: RestoreModel.Side) -> some View {
        FileActions(open: { try await model.look(at: side, for: $0) }, logAccess: logAccess) {
            ($0 as? ItemAccess.Refusal ?? .unreadable).message
        }
    }

    private func folder(_ question: RestoreFolderQuestion) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                card("Öğe", "trash", question.record.original.lastPathComponent, "Çöp Sepeti’nde")
                card("Şu anki klasör", "folder.badge.questionmark",
                     question.comparison.selected?.location.lastPathComponent ?? "",
                     question.comparison.selected?.location.path(percentEncoded: false) ?? "")
            }
            Text("Öğenin geldiği klasör silinmiş ve aynı yerde yeni bir klasör oluşturulmuş. Onaylarsan yalnızca bu öğe yeni klasöre konur.")
        }
    }

    private func card(_ title: String, _ icon: String, _ name: String, _ text: String,
                      @ViewBuilder actions: () -> some View = { EmptyView() }) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).foregroundStyle(.secondary)
            Text(name).font(.title3.bold()).lineLimit(2).truncationMode(.middle)
            Text(text).lineLimit(2).truncationMode(.middle)
            actions()
        }.frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading).padding(18)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: One result

    @ViewBuilder private func resolution(_ listing: RestoreListing) -> some View {
        let status = model.results[listing.id]
        VStack(alignment: .leading, spacing: 16) {
            Text(listing.name).font(.title2.bold()).lineLimit(2).truncationMode(.middle)
            Text(listing.folder.path(percentEncoded: false)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            if let status {
                Label(status.title, systemImage: status.isRestored ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(status.isRestored ? Color.green : .orange)
                Text(status.detail).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let refusal = model.refusal[listing.id] {
                    Text(refusal.message + " Başka bir klasör seç.").foregroundStyle(.orange)
                }
                if !status.isRestored {
                    Text("Finder’da Çöp Sepeti’ni açıp öğeye sağ tıklayarak Geri Koy’u da kullanabilirsin.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Button("Kapat") { detail = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if let status, status.canRetry {
                    if status.asksForFolder { Button("Klasörü seç…") { choose(listing) } }
                    Button("Yeniden dene") {
                        detail = nil
                        Task { await model.retry(listing.id) }
                    }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(24).frame(width: 460)
    }

    private func choose(_ listing: RestoreListing) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "“\(listing.name)” öğesinin geldiği klasörü seç."
        panel.prompt = "Bu klasörü kullan"
        panel.directoryURL = listing.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await model.choose(url, for: listing.id)
            if model.refusal[listing.id] == nil { detail = nil }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            switch model.stage {
            case .select:
                if model.isEnabled {
                    Toggle("Karar bildirimi", isOn: Binding(get: { model.notify }, set: { enabled in
                        guard enabled else { model.notify = false; return }
                        Task {
                            model.notify = await RestoreAttention.allow()
                            denied = !model.notify
                        }
                    }))
                } else {
                    Label("Gerçek geri alma, doğrulama testleri bitene kadar kapalı.", systemImage: "lock.fill")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(model.chosen.isEmpty ? "Geri al" : "\(model.chosen.count) öğeyi geri al", systemImage: "arrow.uturn.backward") {
                    model.begin()
                }.buttonStyle(.borderedProminent).disabled(!model.isEnabled || model.chosen.isEmpty)
            case .progress, .conflict:
                Button("Durdur") { Task { await model.stop() } }.disabled(model.isStopping)
                Spacer()
                if case .folder = model.question?.kind {
                    Button("Çöp Sepeti’nde bırak") { Task { await model.answer(useFolder: false) } }.keyboardShortcut(.defaultAction)
                    Button("Bu klasöre geri al") { Task { await model.answer(useFolder: true) } }
                } else if model.stage == .conflict {
                    Button(model.draft.choice == .rename ? "Yeni adla geri al" : model.draft.choice.rawValue) {
                        Task { await model.decide() }
                    }.buttonStyle(.borderedProminent).disabled(model.nameProblem != nil)
                } else {
                    Button("Arka planda sürdür") { model.visible = false; dismiss() }.buttonStyle(.borderedProminent)
                }
            case .result:
                Spacer()
                Button("Listeye dön") { Task { await model.reset() } }
                Button("Bitti") {
                    Task { await model.reset() }
                    dismiss()
                }.buttonStyle(.borderedProminent)
            }
        }
    }

    private static let turkish = Locale(identifier: "tr_TR")
    private static func date(_ date: Date) -> String {
        date.formatted(.dateTime.day().month().hour().minute().locale(turkish))
    }
}

/// A coloured remark with an icon.
struct RestoreNote: View {
    let title, text, icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(color)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }.padding(16).background(color.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }
}
