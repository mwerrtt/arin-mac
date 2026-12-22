import SwiftUI

extension SampleDiskMapEngine.Scenario {
    var title: String {
        switch self {
        case .normal: "Tam analiz"
        case .accessDenied: "Erişim reddedildi"
        case .protectedFolder: "Korunan klasör"
        case .cancelled: "Eksik analiz"
        case .unmeasured: "İlk açılış"
        case .sharedExcess: "Ortak alan"
        }
    }
}

struct HoneyGroup {
    enum Role { case regular, protected, system, unknown, free }
    let id: String
    let symbol: String
    let color: Color
    let gb: Int
    var role: Role = .regular
    var category: DiskCategory?
    var node: DiskNode?
    var canOpen = false
    var pending = false

    static let billion: Int64 = 1_000_000_000
    // The sample engine only emits whole decimal GB.
    static func size(_ bytes: Int64) -> Int { Int(bytes / billion) }

    var notMeasured: Bool { category != nil && !pending && !canOpen && gb == 0 }

    var amount: String {
        if notMeasured { return "Ölçülmedi" }
        if node?.access == .denied { return "Erişilemedi" }
        if node?.cloudOnly == true { return "iCloud" }
        if node?.linkedElsewhere == true { return "Bağlantı" }
        if pending && gb == 0 { return "Bekliyor" }
        if pending || node?.access == .partial { return "En az \(gb) GB" }
        return "\(gb) GB"
    }

    var suggestion: String {
        if notMeasured { return "Bu kategori için henüz ölçüm yok." }
        if role == .protected { return "Bu klasör koruma listende. İçeriği gizli." }
        if node?.access == .denied { return "Bu klasörün boyutu bilinmiyor." }
        if node?.cloudOnly == true { return "Yalnızca iCloud’da. Diske indirilmedi." }
        if node?.linkedElsewhere == true { return "Bu dosyanın alanı başka bir konumda sayıldı." }
        if let node, Self.size(node.size.allocated) != gb {
            return "Bu kategorinin payı \(gb) GB. Klasörün tüm kategorilerdeki toplamı \(Self.size(node.size.allocated)) GB."
        }
        if pending || node?.access == .partial { return "Bu bölümün ölçümü tamamlanmadı." }
        switch role {
        case .unknown: return "Seçilmemiş klasörler, erişim kısıtları ve yerel anlık görüntüler bu alana dahil olabilir."
        case .free: return "Kullanıma hazır alan. Çöp Sepeti’ndeki öğeler hâlâ yer kaplar."
        case .system: return "macOS ve sistem birimlerinin kullandığı alan."
        default: return canOpen ? "Alt öğelerin diskte kapladığı alanı inceleyebilirsin." : "Bu öğe için daha fazla ayrıntı yok."
        }
    }

    static func entry(_ node: DiskNode, share: DiskSize? = nil, index: Int) -> HoneyGroup {
        let colors: [Color] = [.teal, .indigo, .pink, .orange, .purple]
        let symbol = node.isProtected ? "lock.fill" : node.access == .denied ? "hand.raised.fill"
            : node.cloudOnly ? "icloud" : node.linkedElsewhere ? "link" : node.kind == .folder ? "folder.fill" : "doc.fill"
        return HoneyGroup(id: node.kind == .smallFiles ? "Küçük dosyalar" : node.name,
                          symbol: symbol, color: colors[index % colors.count],
                          gb: size((share ?? node.size).allocated), role: node.isProtected ? .protected : .regular,
                          node: node, canOpen: !node.isProtected && node.access != .denied && node.childCount > 0)
    }

    func children(in map: DiskMap) -> [HoneyGroup] {
        guard canOpen else { return [] }
        if let category {
            return map.top(in: category).enumerated().map { Self.entry($1.node, share: $1.categorySize, index: $0) }
        }
        guard let node else { return [] }
        return map.children(of: node.id).enumerated().map { Self.entry($1, index: $0) }
    }

    static func roots(_ summary: DiskSummary, map: DiskMap?, after: Bool) -> [HoneyGroup] {
        let types: [(DiskCategory, String, String, Color)] = [
            (.applications,"Uygulamalar","square.grid.2x2.fill",.blue),
            (.documents,"Belgeler","doc.fill",.purple),
            (.developer,"Geliştirici","hammer.fill",.teal),
            (.other,"Diğer","archivebox.fill",.orange)
        ]
        // An explicitly labelled, root-only preview of a second free space measurement.
        let gain = after ? 8 : 0
        var groups = types.map { category, name, icon, color in
            let bytes = summary.categories[category]?.allocated ?? 0
            let entries = map?.top(in: category) ?? []
            return HoneyGroup(id: name, symbol: icon, color: color,
                              gb: size(bytes) - (category == .other ? gain : 0),
                              category: category, canOpen: !entries.isEmpty && !(after && category == .other),
                              pending: map == nil || entries.contains { $0.node.access == .partial })
        }
        groups.append(HoneyGroup(id: "Boş alan", symbol: "circle.dashed", color: .gray, gb: size(summary.available)+gain, role: .free))
        groups.append(HoneyGroup(id: "Sistem", symbol: "gearshape.fill", color: Color(red: 0.43, green: 0.49, blue: 0.58), gb: size(summary.system), role: .system))
        groups.append(HoneyGroup(id: "Ölçülemeyen", symbol: "questionmark.diamond", color: .secondary, gb: size(summary.unmeasured), role: .unknown))
        return groups
    }
}

struct HoneyLayout {
    let groups: [HoneyGroup]
    let cells: [HoneyCell]
    let width: Double
    let height: Double
    let total: Int
    let names: [String]
    let shares: [Double]
    var unit: Int { max(1, total / max(1, cells.count)) }
    var approximate: Bool { shares.contains { abs(($0 * Double(cells.count)).rounded() - $0 * Double(cells.count)) > 0.0001 } }

    init(summary: DiskSummary, map: DiskMap?, path: [Int] = [], after: Bool = false) {
        var list = HoneyGroup.roots(summary, map: map, after: after)
        var trail = [summary.volumeName]
        if let map {
            for index in path {
                let parent = list[index]
                trail.append(parent.id)
                list = parent.children(in: map)
            }
        }
        names = trail
        groups = list
        let capacity = path.isEmpty ? HoneyGroup.size(summary.capacity) : list.reduce(0) { $0 + $1.gb }
        total = capacity
        let measured = list.prefix(4).reduce(0) { $0 + $1.gb }
        let scale = path.isEmpty && summary.sharedExcess > 0
            ? Double(HoneyGroup.size(summary.used - summary.system)) / Double(max(1, measured)) : 1
        let weights = list.map { Double($0.gb) * ($0.category == nil ? 1 : scale) / Double(max(1,capacity)) }
        shares = weights
        let count = min(capacity, HoneyCell.grid.count)
        let exact = weights.map { $0 * Double(count) }
        var counts = exact.map { Int($0) }
        let order = counts.indices.sorted {
            let a = exact[$0] - Double(counts[$0]), b = exact[$1] - Double(counts[$1])
            return a == b ? $0 < $1 : a > b
        }
        for i in order.prefix(max(0, count - counts.reduce(0,+))) { counts[i] += 1 }
        let sequence = path.isEmpty ? [0,1,5,6,3,4,2] : Array(list.indices)
        let indices = sequence.flatMap { Array(repeating: $0, count: counts[$0]) }
        let points = HoneyCell.centered.prefix(count).sorted { $0.id < $1.id }
        cells = zip(points, indices).map { HoneyCell(id: $0.id, x: $0.x, y: $0.y, category: $1) }
        width = 1.4 + 2 * (cells.map { abs($0.x) }.max() ?? 0)
        height = 1.6 + 2 * (cells.map { abs($0.y) }.max() ?? 0)
    }

    func share(_ index: Int) -> String {
        if groups[index].notMeasured { return "Ölçülmedi" }
        if groups[index].node?.access == .denied { return "Boyut bilinmiyor" }
        return shares[index].formatted(.percent.precision(.fractionLength(1)).locale(Locale(identifier: "tr_TR")))
    }

    func center(_ index: Int) -> HoneyCell {
        let subset = cells.filter { $0.category == index }
        guard !subset.isEmpty else { return HoneyCell(id: -1, x: 0, y: 0, category: index) }
        let x = subset.reduce(0) { $0 + $1.x } / Double(subset.count)
        let y = subset.reduce(0) { $0 + $1.y } / Double(subset.count)
        return subset.min { hypot($0.x-x,$0.y-y) < hypot($1.x-x,$1.y-y) } ?? subset[0]
    }
}
