enum SectionID: String, CaseIterable, Identifiable {
    case overview = "Genel bakış"
    case cache = "Önbellekler"
    case developer = "Geliştirici"
    case downloads = "İndirilenler"
    case protected = "Korunanlar"

    var id: Self { self }
    var icon: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .cache: "square.3.layers.3d"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .downloads: "arrow.down.circle"
        case .protected: "lock.shield"
        }
    }
}

struct Entry: Identifiable {
    let name: String
    let section: SectionID
    let icon: String
    let tenthsGB: Int
    let path: String
    let note: String
    var id: String { path }
    var locked: Bool { section == .protected }
}

func sizeLabel(_ tenths: Int) -> String {
    let fraction = tenths % 10
    return "\(tenths / 10)" + (fraction == 0 ? "" : ",\(fraction)") + " GB"
}

struct Demo {
    static let entries = [
        Entry(name: "Xcode DerivedData", section: .developer, icon: "hammer.fill", tenthsGB: 124,
              path: "~/Library/Developer/Xcode/DerivedData/OrnekProje/Build",
              note: "Derleme çıktıları. Xcode’u kapat. Bir sonraki derleme daha uzun sürebilir."),
        Entry(name: "Video önbelleği", section: .cache, icon: "film.fill", tenthsGB: 86,
              path: "~/Library/Caches/OrnekVideo/Previews",
              note: "Geçici önizlemeler yeniden oluşturulabilir. Video uygulamasını önce kapat."),
        Entry(name: "Tasarım Aracı.dmg", section: .downloads, icon: "externaldrive.fill", tenthsGB: 32,
              path: "~/Downloads/Tasarım Aracı.dmg",
              note: "Kurulum disk kalıbı. Kurulumu tamamladığını ve bu kopyaya ihtiyacın kalmadığını kontrol et."),
        Entry(name: "Tarayıcı önbelleği", section: .cache, icon: "globe", tenthsGB: 18,
              path: "~/Library/Caches/OrnekTarayici/WebCache",
              note: "Tarayıcıyı kapat. Sayfalar ilk açılışta daha yavaş yüklenebilir."),
        Entry(name: "Sanal makine", section: .protected, icon: "desktopcomputer", tenthsGB: 480,
              path: "~/Virtual Machines/Ornek.utm",
              note: "Bir işletim sistemi ve kişisel belgeler içerebilir. Sanal makineyi kendi uygulamasından yönet."),
        Entry(name: "Posta arşivi", section: .protected, icon: "envelope.fill", tenthsGB: 190,
              path: "~/Library/Thunderbird",
              note: "Yerel iletilerin tek kopyası burada olabilir. Posta arşivleri temizlik dışında tutulur."),
        Entry(name: "Docker verileri", section: .protected, icon: "shippingbox.fill", tenthsGB: 65,
              path: "~/Library/Containers/com.docker.docker",
              note: "Kalıcı veritabanları içerebilir. Docker verilerini kendi yönetim araçlarıyla incele.")
    ]

    private(set) var selected = Set<String>()
    private(set) var moved = Set<String>()
    var remaining: [Entry] { Self.entries.filter { !moved.contains($0.id) } }
    var review: [Entry] { remaining.filter { !$0.locked && selected.contains($0.id) } }
    var total: Int { review.map(\.tenthsGB).reduce(0, +) }
    var candidates: Int { remaining.filter { !$0.locked }.map(\.tenthsGB).reduce(0, +) }
    var inTrash: Int { Self.entries.filter { moved.contains($0.id) }.map(\.tenthsGB).reduce(0, +) }

    func visible(in section: SectionID) -> [Entry] {
        remaining.filter { section == .overview ? !$0.locked : $0.section == section }
    }

    mutating func toggle(_ id: String) {
        guard remaining.contains(where: { $0.id == id && !$0.locked }) else { return }
        if !selected.insert(id).inserted { selected.remove(id) }
    }

    mutating func simulateMove() {
        moved.formUnion(review.map(\.id))
        selected.removeAll()
    }
}
