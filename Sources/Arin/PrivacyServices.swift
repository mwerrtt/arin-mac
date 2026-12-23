import SwiftUI

extension PrivacyPeriod {
    var backend: DeletionPeriod {
        switch self {
        case .day: .day
        case .week: .week
        case .month: .month
        case .all: .all
        }
    }
}

extension HistoryError {
    var privacyMessage: String {
        switch self {
        case .cleanupRunning: "Temizlik sürüyor. Tamamlandığında yeniden dene."
        case .restoreRunning: "Geri alma sürüyor. Tamamlandığında yeniden dene."
        case .ticketConsentRequired: "Geri alma hakkından vazgeçmek için ayrı onay gerekli."
        case .inUse: "Geçmiş başka bir Arın oturumunda açık."
        case .deletionIncomplete: "Silme yarım kaldı. Arın yeniden açıldığında aynı işlem sürdürülecek."
        case .deletionNotStarted: "Silme başlatılamadı. Kayıtlar korunuyor."
        case .restoreUnavailable(let state): state.privacyDetail
        case .deleted, .notFound, .notRunning: "Geçmiş değişti. Önizlemeyi yenile."
        case .unavailable, .notSaved, .uncertain: "İşlem doğrulanamadı. Depo durumunu kontrol et."
        }
    }
}

@MainActor
final class PrivacyDeletion: ObservableObject {
    private let store: HistoryStore
    @Published private(set) var preview: HistoryDeletionPreview?
    @Published private(set) var message = ""
    @Published private(set) var busy = false
    @Published private(set) var loading = false
    @Published var consent = false
    private var revision = UUID()

    init(store: HistoryStore = .shared) { self.store = store }

    func load(_ period: PrivacyPeriod) async {
        guard !busy else { return }
        let request = UUID()
        revision = request
        consent = false
        preview = nil
        loading = true
        message = ""
        defer { if revision == request { loading = false } }
        do {
            let result = try await store.previewDeletion(of: period.backend)
            guard revision == request, !Task.isCancelled else { return }
            preview = result
        } catch {
            guard revision == request else { return }
            message = (error as? HistoryError)?.privacyMessage ?? "Önizleme alınamadı."
        }
    }

    func allowed(_ item: HistoryDeletionPreview) -> Bool {
        !busy && !item.isEmpty && preview?.id == item.id && (!item.needsTicketConsent || consent)
    }

    func confirm(_ item: HistoryDeletionPreview) async {
        guard allowed(item) else { return }
        busy = true
        let agreed = consent
        consent = false
        preview = nil
        defer { busy = false }
        do {
            let result = try await store.delete(item, givesUpRestoring: agreed)
            message = "\(result.summaries) özet, \(result.measurements) ölçüm ve \(result.tickets) geri alma kaydı silindi."
        } catch {
            message = (error as? HistoryError)?.privacyMessage ?? "Silme doğrulanamadı."
        }
    }
}

struct LiveDeletionView: View {
    let period: PrivacyPeriod
    @ObservedObject var deletion: PrivacyDeletion
    @State private var confirming: HistoryDeletionPreview?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if deletion.busy || deletion.loading { ProgressView().controlSize(.small) }
            if !deletion.message.isEmpty { Text(deletion.message) }
            if let item = deletion.preview, item.period == period.backend {
                LabeledContent("Özetler / boş alan ölçümleri", value: "\(item.summaries) / \(item.measurements)")
                LabeledContent("Açık / kapalı geri alma kayıtları", value: "\(item.activeTickets) / \(item.closedTickets)")
                if !item.scope.setAside.isEmpty {
                    Text("\(item.scope.setAside.count) hasarlı geçmiş dosyası da silinecek.")
                }
                if item.keptUnreadableTickets > 0 {
                    Text("Tarihi okunamayan \(item.keptUnreadableTickets) kayıt korunacak.").foregroundStyle(.secondary)
                }
                if item.unreadableTickets > 0 {
                    Text("Tarihi okunamayan \(item.unreadableTickets) kayıt da silinecek.").foregroundStyle(.orange)
                }
                if item.needsTicketConsent {
                    Toggle("Bu öğeleri artık Arın’dan geri alamayacağımı anlıyorum.", isOn: $deletion.consent)
                }
                if item.isEmpty { Text("Bu dönemde silinecek kayıt yok.").foregroundStyle(.secondary) }
                else {
                    Button("Geçmişi sil…", role: .destructive) { confirming = item }
                        .disabled(!deletion.allowed(item))
                }
            }
            Button("Önizlemeyi yenile") { Task { await deletion.load(period) } }
                .disabled(deletion.busy || deletion.loading)
        }
        .task(id: period) { await deletion.load(period) }
        .alert(item: $confirming) { item in
            Alert(title: Text("\(period.rawValue) için geçmiş silinsin mi?"),
                  message: Text("\(item.summaries) özet, \(item.measurements) ölçüm ve \(item.tickets) geri alma kaydı silinecek. Bu işlem geri alınamaz. Çöp Sepeti boşaltılmaz."),
                  primaryButton: .destructive(Text("Geçmişi sil")) {
                      guard item.period == period.backend else { return }
                      Task { await deletion.confirm(item) }
                  }, secondaryButton: .cancel(Text("Vazgeç")))
        }
    }
}

struct StoredAccessView: View {
    let accesses: [StoredFolderAccess]
    let complete: Bool
    @State private var target: StoredFolderAccess?
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !complete { Text("Bazı kayıtlara erişilemiyor. Liste eksik olabilir.").foregroundStyle(.orange) }
            else if accesses.isEmpty { Text("Kayıtlı klasör erişimi yok.") }
            ForEach(accesses) { access in
                HStack {
                    Text(access.location.path(percentEncoded: false)).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Button("Erişimi kaldır…") { target = access }.disabled(busy)
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .alert(item: $target) { access in
            Alert(title: Text("Arın’ın klasör erişimi kaldırılsın mı?"),
                  message: Text("\(access.location.path(percentEncoded: false))\n\(access.tickets.count) kayıttan erişim kaldırılacak. Geri alırken klasörü tekrar seçmen gerekebilir. macOS izinleri değişmez."),
                  primaryButton: .destructive(Text("Erişimi kaldır")) {
                      busy = true
                      Task {
                          defer { busy = false }
                          do {
                              let result = try await HistoryStore.shared.removeFolderAccesses([access])
                              message = "\(result.removed) kayıttan erişim kaldırıldı. Doğrulanamayan kayıt sayısı \(result.failed)."
                          } catch {
                              message = (error as? HistoryError)?.privacyMessage ?? "Erişim değişikliği doğrulanamadı."
                          }
                      }
                  }, secondaryButton: .cancel(Text("Vazgeç")))
        }
    }
}
