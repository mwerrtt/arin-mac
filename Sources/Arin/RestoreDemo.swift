import SwiftUI
import UserNotifications

/// Entirely synthetic. No URLs, bookmarks, permissions or live history records.
struct RestoreExample: Identifiable {
    enum Issue { case conflict, missing, offline }
    let id: Int
    let name, folder, category, size, symbol: String
    let issue: Issue?
    var disk: String { id < 4 ? "Macintosh HD" : "Arşiv SSD" }
    var session: String { id < 4 ? "Bugün · 14.32" : "Dün · 10.15" }
    var suggested: String { String(name.dropLast(4)) + " 2.png" }
    static let items = [
        Self(id: 0, name: "Sunum.pdf", folder: "Belgeler", category: "Belge", size: "12 MB", symbol: "doc.richtext.fill", issue: nil),
        Self(id: 1, name: "Arayüz.zip", folder: "İndirilenler", category: "Arşiv", size: "840 MB", symbol: "doc.zipper", issue: nil),
        Self(id: 2, name: "Kapak.png", folder: "Resimler", category: "Görsel", size: "8 MB", symbol: "photo.fill", issue: .conflict),
        Self(id: 3, name: "Notlar.txt", folder: "Belgeler/Proje", category: "Belge", size: "32 KB", symbol: "doc.text.fill", issue: .missing),
        Self(id: 4, name: "Afiş.png", folder: "Tasarım", category: "Görsel", size: "4 MB", symbol: "photo.fill", issue: .conflict),
        Self(id: 5, name: "Plan.pdf", folder: "Projeler", category: "Belge", size: "3 MB", symbol: "doc.fill", issue: .offline)
    ]
}

struct RestoreFilter {
    var session = "Bugün · 14.32"
    var query = ""
    var day = "Tümü"
    var category = "Tümü"
    var disk = "Tümü"
    var visible: [RestoreExample] {
        RestoreExample.items.filter {
            (session == "Tümü" || session == $0.session) &&
            (day == "Tümü" || $0.session.hasPrefix(day)) &&
            (category == "Tümü" || category == $0.category) &&
            (disk == "Tümü" || disk == $0.disk) &&
            (query.isEmpty || ($0.name + " " + $0.folder).localizedCaseInsensitiveContains(query))
        }
    }
}

@MainActor
final class RestoreDemo: ObservableObject {
    enum Stage { case select, progress, conflict, result }
    enum Outcome: Equatable {
        case restored(String), skipped, missing, offline, cancelled
        var title: String {
            switch self {
            case .restored: "Geri yüklendi"
            case .skipped: "Atlandı"
            case .missing: "Klasör bulunamadı"
            case .offline: "Disk bağlı değil"
            case .cancelled: "Durduruldu"
            }
        }
        var completed: Bool { if case .restored = self { return true }; return false }
    }
    static var keepsMenu = false
    @Published private(set) var stage = Stage.select {
        didSet { if automatic { Self.keepsMenu = stage != .select } }
    }
    @Published var filter = RestoreFilter()
    @Published var selected: Set<Int> = [0, 1, 2, 3]
    @Published private(set) var items: [RestoreExample] = []
    @Published private(set) var results: [Int: Outcome] = [:]
    @Published private(set) var stopping = false
    @Published var draft = RestoreDraft()
    @Published var visible = false
    @Published var notify = false
    private var remembered: RestoreDraft.Choice?
    private var repaired = Set<Int>()
    private var worker: Task<Void, Never>?
    private let automatic: Bool
    init(automatic: Bool = true) { self.automatic = automatic }

    var chosen: [RestoreExample] { filter.visible.filter { selected.contains($0.id) } }
    var current: RestoreExample? { items.first { results[$0.id] == nil } }
    var successes: Int { results.values.filter(\.completed).count }
    var message: String {
        switch stage {
        case .select: "Geri Alma Merkezi"
        case .progress: stopping ? "Durduruluyor" : "\(results.count) / \(items.count) tamamlandı"
        case .conflict: "Ad çakışması · Karar gerekli"
        case .result: "\(successes) / \(items.count) geri yüklendi"
        }
    }

    func begin() {
        guard stage == .select, !chosen.isEmpty else { return }
        items = chosen
        advance()
    }

    private func advance() {
        if stopping {
            for item in items where results[item.id] == nil { results[item.id] = .cancelled }
        }
        guard current != nil else {
            worker = nil
            stopping = false
            stage = .result
            return
        }
        stage = .progress
        guard automatic else { return }
        worker = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1350)) } catch { return }
            self?.tick()
        }
    }

    func tick() {
        guard stage == .progress, let item = current else { return }
        switch item.issue {
        case .conflict:
            if let remembered {
                results[item.id] = remembered == .skip ? .skipped : .restored(item.suggested)
            } else if stopping {
                results[item.id] = .cancelled
            } else {
                draft = RestoreDraft()
                stage = .conflict
                if automatic && !visible {
                    NSApp.requestUserAttention(.informationalRequest)
                    if notify {
                        let content = UNMutableNotificationContent()
                        content.title = "Arın · Örnek geri alma"
                        content.body = "Ad çakışması için menü çubuğundan bir karar seç."
                        let request = UNNotificationRequest(identifier: "restore-demo", content: content, trigger: nil)
                        UNUserNotificationCenter.current().add(request, withCompletionHandler: { _ in })
                    }
                }
                return
            }
        case .missing where !repaired.contains(item.id): results[item.id] = .missing
        case .offline where !repaired.contains(item.id): results[item.id] = .offline
        default: results[item.id] = .restored(item.name)
        }
        advance()
    }

    var validDecision: Bool {
        guard stage == .conflict, let item = current else { return false }
        guard draft.choice == .rename else { return true }
        return RestoreDraft.valid(draft.name, original: item.name) && !draft.name.unicodeScalars.contains {
            (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) ||
            $0.properties.generalCategory == .lineSeparator || $0.properties.generalCategory == .paragraphSeparator
        }
    }

    func decide() {
        guard validDecision, let item = current else { return }
        if draft.applyAll && draft.choice != .rename { remembered = draft.choice }
        switch draft.choice {
        case .both: results[item.id] = .restored(item.suggested)
        case .skip: results[item.id] = .skipped
        case .rename: results[item.id] = .restored(draft.name)
        }
        advance()
    }

    func stop() {
        guard stage == .conflict || stage == .progress else { return }
        stopping = true
        if stage == .conflict { advance() }
    }

    func retry(_ id: Int, repair: Bool = false) {
        guard stage == .result, let outcome = results[id], !outcome.completed else { return }
        if repair && (outcome == .missing || outcome == .offline) { repaired.insert(id) }
        remembered = nil
        results[id] = nil
        advance()
    }

    func reset() {
        guard stage == .result else { return }
        items = []
        results = [:]
        repaired = []
        remembered = nil
        filter = RestoreFilter()
        selected = [0, 1, 2, 3]
        stage = .select
    }
}
