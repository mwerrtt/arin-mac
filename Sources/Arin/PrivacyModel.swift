import Foundation

enum PrivacyPeriod: String, CaseIterable {
    case day = "24 saat", week = "7 gün", month = "30 gün", all = "Tümü"
    func contains(_ date: Date, now: Date) -> Bool {
        let hours: Int
        switch self {
        case .day: hours = 24
        case .week: hours = 7 * 24
        case .month: hours = 30 * 24
        case .all: return true
        }
        return date <= now && date >= now.addingTimeInterval(-Double(hours) * 3600)
    }
}

struct PrivacyExample {
    struct Summary: Identifiable {
        let id: Int
        let date: Date
        let tickets: Int
    }
    var records: [Summary]
    var attached = false
    var granted = false
    var locked = true
    var historyDays = 90
    var closedDays = 30

    init(now: Date = .now) {
        records = [2, 16, 72, 144, 384, 960].enumerated().map {
            Summary(id: $0.offset, date: now.addingTimeInterval(-Double($0.element) * 3600),
                    tickets: [1, 0, 1, 0, 1, 0][$0.offset])
        }
    }

    func selected(_ period: PrivacyPeriod, now: Date) -> [Summary] {
        records.filter { period.contains($0.date, now: now) }
    }

    mutating func erase(_ period: PrivacyPeriod, at date: Date, acknowledged: Bool) {
        let affected = selected(period, now: date)
        guard acknowledged || affected.allSatisfy({ $0.tickets == 0 }) else { return }
        let ids = Set(affected.map(\.id))
        records.removeAll { ids.contains($0.id) }
    }
}

struct PrivacyOverview {
    var status: HistoryStoreStatus?
    var summaries = 0
    var volumes: [MountedVolume] = []
    var waiting: [String: Int] = [:]
    var openTickets = 0
    var closedTickets = 0

    static func read(store: HistoryStore = .shared) async -> Self {
        let status = await store.status()
        let runs = await store.runs()
        let tickets = await store.restoreTickets()
        let open = tickets.filter { !$0.state.isClosed }
        let disks = MountedVolume.connected()
        return Self(status: status, summaries: runs.count, volumes: disks,
                    waiting: Dictionary(grouping: open, by: { $0.identity.volumeID }).mapValues(\.count),
                    openTickets: open.count, closedTickets: tickets.count - open.count)
    }

    func pending(on disk: MountedVolume) -> Int? {
        guard let id = disk.id, MountedVolume.only(id, in: volumes) != nil else { return nil }
        return waiting[id, default: 0]
    }

    var disconnected: Int {
        waiting.reduce(0) { sum, pair in
            sum + (MountedVolume.only(pair.key, in: volumes) == nil ? pair.value : 0)
        }
    }

    // No user-provided strings, filenames, disk labels, identifiers or timestamps.
    func diagnostic(events: Int) -> String {
        ["Arın · Gizlilik", "Depo · " + (status?.state.rawValue ?? "unknown"),
         "Özet · \(summaries)", "Okunabilen açık kayıt · \(openTickets)",
         "Kapalı kayıt · \(closedTickets)", "Doğrulanamayan disklerdeki kayıt · \(disconnected)",
         "Oturum olayları · \(events)", "Hasarlı kayıt · \(status?.damagedTickets ?? 0)"].joined(separator: "\n")
    }
}

extension RestoreStoreState {
    var privacyTitle: String {
        switch self {
        case .ready: "Depo hazır"
        case .keyUnavailable: "Anahtara erişilemiyor"
        case .keyMissing: "Geri alma anahtarı bulunamadı"
        case .inUse: "Başka bir Arın oturumu açık"
        case .newerVersion: "Arın’ı güncelle"
        case .writeUncertain: "Kayıt doğrulanamadı"
        case .storageFailed: "Depoya erişilemiyor"
        case .deletionIncomplete: "Geçmiş kısmen silindi"
        }
    }
    var privacyDetail: String {
        switch self {
        case .ready: "Kayıtlar için depo kullanılabilir. Bu sürümde gerçek taşıma kapalı."
        case .keyUnavailable: "Anahtar kaybolmuş sayılmaz. Bu sürümde gerçek Anahtar Zinciri bağlantısı henüz etkin değil."
        case .keyMissing: "Kayıtlar korunuyor. Anahtar olmadan geri alma yapılamaz."
        case .inUse: "Diğer oturumu kapatıp tekrar dene."
        case .newerVersion: "Yeni sürümle oluşturulan kayıtlar değiştirilmeyecek."
        case .writeUncertain: "Yazmanın tamamlandığı doğrulanamadı. Yeni taşıma başlatılamaz."
        case .storageFailed: "Disk alanını ve klasör erişimini denetle."
        case .deletionIncomplete: "Yarım kalan silme tamamlanana kadar yeni kayıt oluşturulamaz."
        }
    }
}

enum AccessEvent: String {
    case scan = "Klasör taraması başlatıldı", finished = "Tarama sona erdi"
    case forget = "Tarama seçimi unutuldu", finder = "Finder’da gösterildi", preview = "Önizleme istendi"
}

struct AccessEntry: Identifiable {
    let id = UUID()
    let date = Date()
    let event: AccessEvent
}
