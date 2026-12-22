import SwiftUI

struct MapHit: Identifiable {
    let node: DiskNode
    let path: [Int]
    let index: Int
    var id: DiskNode.ID { node.id }
    var group: HoneyGroup { HoneyGroup.entry(node, index: index) }
    var tint: Color {
        switch node.category {
        case .applications: .blue
        case .developer: .teal
        case .documents: .purple
        case .other: .orange
        }
    }
    var explanation: String {
        if node.isProtected || node.access != .complete || node.cloudOnly || node.linkedElsewhere { return group.suggestion }
        if node.name == "DerivedData" { return "Xcode bu derleme çıktılarını yeniden oluşturabilir. İlk derleme daha uzun sürebilir." }
        if node.name == "CoreSimulator" { return "Simülatörlerde uygulama verileri bulunabilir. Önce hangi projelere ait olduklarını kontrol et." }
        return group.suggestion
    }

    // Follow each category only to its boundary. Nested categories have their own top entries.
    static func all(in map: DiskMap) -> [MapHit] {
        var hits: [MapHit] = []
        func visit(_ groups: [HoneyGroup], _ category: DiskCategory, _ path: [Int]) {
            for (i, group) in groups.enumerated() {
                guard let node = group.node, node.category == category, node.kind != .smallFiles else { continue }
                hits.append(MapHit(node: node, path: path, index: i))
                if group.canOpen { visit(group.children(in: map), category, path + [i]) }
            }
        }
        for (i, group) in HoneyGroup.roots(map.summary, map: map, after: false).enumerated() {
            if let category = group.category { visit(group.children(in: map), category, [i]) }
        }
        return hits
    }
}

struct MapFilter {
    enum Order: String, CaseIterable { case big = "En büyük önce", small = "En küçük önce", name = "Ada göre" }
    var text = ""
    var category: DiskCategory?
    var protectedOnly = false
    var minimum = 0
    var order = Order.big

    func results(_ hits: [MapHit]) -> [MapHit] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return hits.filter { hit in
            let node = hit.node
            return (query.isEmpty || node.name.localizedStandardContains(query))
                && (category == nil || category == node.category)
                && (!protectedOnly || node.isProtected)
                && (minimum == 0 || (node.access != .denied && node.size.allocated >= Int64(minimum) * HoneyGroup.billion))
        }.sorted { a,b in
            let x = a.node, y = b.node
            if order != .name {
                if (x.access == .denied) != (y.access == .denied) { return y.access == .denied }
                if x.size.allocated != y.size.allocated {
                    return order == .big ? x.size.allocated > y.size.allocated : x.size.allocated < y.size.allocated
                }
            }
            return x.name.localizedStandardCompare(y.name) == .orderedAscending
        }
    }
}

enum MapPanel: String, Identifiable {
    case search, tips
    var id: String { rawValue }
}

struct MapExplorer: View {
    let map: DiskMap
    let panel: MapPanel
    let choose: (MapHit) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("showBee") private var showBee = true
    @AppStorage("beeTalk") private var talk = BeeTalk.important
    @State private var filter = MapFilter()
    @State private var why = false
    @FocusState private var typing: Bool
    private let hits: [MapHit]

    init(map: DiskMap, panel: MapPanel, choose: @escaping (MapHit) -> Void) {
        self.map = map
        self.panel = panel
        self.choose = choose
        hits = MapHit.all(in: map)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if panel == .search {
                    Image(systemName: "magnifyingglass").font(.title2)
                    TextField("Haritada dosya veya klasör ara", text: $filter.text)
                        .textFieldStyle(.plain).font(.title2).focused($typing)
                        .onSubmit { if let first = filter.results(hits).first { choose(first) } }
                } else {
                    Text(showBee && talk != .quiet ? "Bız’ın önerileri" : "İnceleme kartları").font(.title.bold())
                }
                Spacer()
                Text("Örnek veriler").foregroundStyle(.secondary)
                Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if panel == .search { search } else { suggestions }
        }.padding(22).frame(width: 720, height: 448)
            .background(.regularMaterial)
            .onAppear { typing = panel == .search }
    }

    private var search: some View {
        let results = filter.results(hits)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Kategori", selection: $filter.category) {
                    Text("Tüm kategoriler").tag(DiskCategory?.none)
                    ForEach(HoneyGroup.roots(map.summary, map: map, after: false).prefix(4), id: \.id) { group in
                        Text(group.id).tag(group.category)
                    }
                }
                Picker("Boyut", selection: $filter.minimum) {
                    Text("Tüm boyutlar").tag(0)
                    ForEach([1,10,20,50], id: \.self) { Text("\($0) GB ve üzeri").tag($0) }
                }
                Picker("Sıralama", selection: $filter.order) {
                    ForEach(MapFilter.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }.labelsHidden()
            HStack {
                Toggle("Yalnızca korunanlar", isOn: $filter.protectedOnly)
                Spacer()
                Text("\(results.count) öğe · Klasörler alt öğeleri içerir").foregroundStyle(.secondary)
                Button("Sıfırla") { filter = MapFilter(); typing = true }.buttonStyle(.link)
            }
            if results.isEmpty {
                ContentUnavailableView("Eşleşme yok", systemImage: "magnifyingglass", description: Text("Aramayı veya filtreleri değiştir."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(results) { hit in
                            Button { choose(hit) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: hit.group.symbol).frame(width: 24).foregroundStyle(hit.tint)
                                    VStack(alignment: .leading) {
                                        Text(hit.node.name).fontWeight(.medium)
                                        Text(map.path(to: hit.id).map(\.name).joined(separator: " › "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(hit.group.amount).monospacedDigit()
                                    Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                                }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 11))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var suggestions: some View {
        let sorted = MapFilter().results(hits)
        let items = sorted.filter { !$0.node.isProtected && $0.node.access == .complete && $0.node.childCount == 0 && $0.node.size.allocated > 0 }
        let main = items.first { $0.node.name == "DerivedData" } ?? items.first
        let other = sorted.first { $0.node.isProtected } ?? items.first { $0.id != main?.id }
        return ScrollView {
            if let main {
                HStack(spacing: 14) {
                    if showBee && talk != .quiet { BeeSprite(pose: .scan, playing: true).frame(width: 116,height: 116) }
                    VStack(alignment: .leading, spacing: 9) {
                        Text("\(main.node.name) diskte \(main.group.amount) yer tutuyor.").font(.title2.bold())
                        Text(main.explanation).foregroundStyle(.secondary)
                        Button(why ? "Açıklamayı gizle" : "Neden bu öğe?") { why.toggle() }.buttonStyle(.link)
                        if why {
                            Text(main.node.name == "DerivedData" ? "Yeniden oluşturulabilen derleme çıktıları öncelikli. Ölçülen boyut, kazanılacak alanı garanti etmez." : "Ölçümü tamamlanan en büyük son düzey öğelerden biri. Boyutu tek başına silme nedeni değildir.")
                                .font(.callout)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                }.padding(12).background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))
                HStack(alignment: .top) {
                    ForEach([main, other].compactMap { $0 }) { hit in
                        VStack(alignment: .leading, spacing: 10) {
                            Label(hit.node.name, systemImage: hit.group.symbol).font(.headline)
                            Text(hit.group.amount).font(.title.bold())
                            Text(hit.node.isProtected ? "Koruma açık · İçerik gizli" : "Diskte kapladığı alan").foregroundStyle(.secondary)
                            Button("Haritada incele", systemImage: "arrow.up.right") { choose(hit) }
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                    }
                }.padding(.top, 6)
            } else {
                ContentUnavailableView("Ölçülen öğe yok", systemImage: "tray")
            }
        }
    }
}
