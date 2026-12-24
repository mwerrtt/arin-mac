import Foundation

// Every text for what a restore can answer. The switches are exhaustive on purpose: a new
// reason in the engine does not compile without a text here.

extension RestoreOutcome.Status {
    var isRestored: Bool {
        switch self {
        case .restored, .restoredAsCopy: true
        case .skipped, .failed: false
        }
    }

    var title: String {
        switch self {
        case .restored: "Geri alındı"
        case .restoredAsCopy: "Yeni adla geri alındı"
        case let .skipped(reason): reason.title
        case let .failed(failure): failure.restoreTitle
        }
    }

    var detail: String {
        switch self {
        case let .restored(url): "Yerinde: \(url.path(percentEncoded: false))"
        case let .restoredAsCopy(url): "Mevcut öğeye dokunulmadı. Yeni adı: \(url.lastPathComponent)"
        case let .skipped(reason): reason.detail
        case let .failed(failure): failure.restoreDetail
        }
    }

    /// Choosing the folder again can help, because it also gives access to it.
    var asksForFolder: Bool {
        switch self {
        case .skipped(.originalFolderMissing), .skipped(.originalFolderChanged), .skipped(.permissionDenied),
             .failed(.permissionDenied): true
        case .restored, .restoredAsCopy, .skipped, .failed: false
        }
    }
}

extension RestoreSkipReason {
    var title: String {
        switch self {
        case .notInTrash: "Çöp Sepeti’nde yok"
        case .identityChanged: "Yerinde başka bir öğe var"
        case .modified: "Çöp Sepeti’nde değişmiş"
        case .fingerprintUnavailable: "Doğrulanamıyor"
        case .originalFolderMissing: "Klasör bulunamadı"
        case .originalFolderChanged: "Klasör değişmiş"
        case .volumeIdentityUnavailable: "Disk doğrulanamadı"
        case .volumeIdentityChanged: "Başka bir disk"
        case .conflictSkipped: "Atlandı"
        case .permissionDenied: "Erişim izni yok"
        case .recordUnavailable: "Kaydı güncellenemedi"
        case .cancelled: "Durduruldu"
        }
    }

    var detail: String {
        switch self {
        case .notInTrash: "Öğe artık Çöp Sepeti’nde değil. Sepet boşaltılmış veya öğe başka bir yere taşınmış olabilir."
        case .identityChanged: "Çöp Sepeti’nde aynı adla başka bir öğe duruyor. Karışmaması için dokunulmadı."
        case .modified: "Öğe Çöp Sepeti’ndeyken değiştirilmiş. Arın değişen bir öğeyi geri koymaz; Finder’dan geri koyabilirsin."
        case .fingerprintUnavailable: "Öğenin taşındığı andaki hali kaydedilememiş. Değişip değişmediği bilinemediği için Finder’dan geri koyman gerekir."
        case .originalFolderMissing: "Öğenin geldiği klasör artık yerinde değil. Klasörü taşıdıysan yeni yerini seç."
        case .originalFolderChanged: "Özgün klasörün yerinde başka bir klasör var ve kullanılmadı. Özgün klasörü seçerek yeniden deneyebilirsin."
        case .volumeIdentityUnavailable: "Disk bağlı değil veya kimliği okunamıyor. Diski bağlayıp yeniden dene."
        case .volumeIdentityChanged: "Bağlı olan disk, öğenin taşındığı disk değil. Doğru diski bağlayıp yeniden dene."
        case .conflictSkipped: "Aynı adda bir öğe olduğu için Çöp Sepeti’nde bırakıldı."
        case .permissionDenied: "Arın klasöre veya Çöp Sepeti’ne erişemedi. Klasörü seçerek erişim verebilir ya da Finder’dan geri koyabilirsin."
        case .recordUnavailable: "Geri alma kaydı güncellenemediği için öğe taşınmadı. Boş disk alanını denetleyip yeniden dene."
        case .cancelled: "Sıra bu öğeye gelmeden işlem durduruldu. Öğe Çöp Sepeti’nde."
        }
    }
}

extension CleanupFailure {
    var restoreTitle: String {
        switch self {
        case .permissionDenied: "Erişim izni yok"
        case .notFound: "Öğe bulunamadı"
        case .trashUnavailable, .other: "Geri alınamadı"
        }
    }

    var restoreDetail: String {
        switch self {
        case .permissionDenied: RestoreSkipReason.permissionDenied.detail
        case .notFound: "İşlem sırasında öğe veya klasör yerinden ayrıldı. Yeniden deneyebilirsin."
        case .trashUnavailable, .other: "macOS taşımayı tamamlamadı. Öğe Çöp Sepeti’nde; yeniden deneyebilir veya Finder’dan geri koyabilirsin."
        }
    }
}

extension RestoreOffer {
    /// Nil when it can be restored without a remark.
    var note: String? {
        switch self {
        case let .restore(changed, conflict):
            changed == true ? "Çöp Sepeti’nde değişmiş" : conflict ? "Aynı adda bir öğe var, sana sorulacak" : nil
        case .finder: "Arın erişemiyor · Finder’da Geri Koy’u kullan"
        case .waitingForVolume: "Diskin bağlanması bekleniyor"
        case let .unavailable(reason): reason.note
        }
    }
}

extension RestoreOffer.Reason {
    var note: String {
        switch self {
        case .closed: "Çöp Sepeti’nde değil"
        case .expiredUnverified: "Uzun süredir doğrulanamadı"
        case .folderMissing: "Geldiği klasör artık yok"
        case .notChecked: "Henüz denetlenmedi"
        }
    }
}

extension RestoreName.Problem {
    var message: String {
        switch self {
        case .empty: "Bir ad gir."
        case .reserved: "Bu ad kullanılamaz."
        case .containsSeparator: "Ad “/” veya “:” içeremez."
        case .containsControlCharacter: "Ad görünmeyen karakterler içeriyor."
        case .surroundingWhitespace: "Adın başında veya sonunda boşluk olamaz."
        case .tooLong: "Ad çok uzun."
        case .notSupported: "Disk bu adı kabul etmedi."
        }
    }
}

extension ItemAccess.Refusal {
    /// Why an item is not shown in Finder or Quick Look.
    var message: String {
        switch self {
        case .missing: "Öğe artık bu konumda değil."
        case .changed: "Bu konumda artık başka bir öğe var."
        case .permissionDenied: "Bu öğeye erişim izni yok."
        case .unreadable: "Öğe okunamadı."
        case .volumeIdentityUnavailable: "Öğenin diski bağlı değil veya kimliği doğrulanamadı."
        case .volumeIdentityChanged: "Bu konumda başka bir disk var."
        case .notDownloaded: "Öğe yalnızca iCloud’da. Önizleme indirmeyi başlatacağı için açılmadı; Finder’da gösterebilirsin."
        }
    }
}

extension FolderComparison.Result {
    /// Why the chosen folder was not used.
    var message: String {
        switch self {
        case .same: "Özgün klasör."
        case .recreated: "Aynı yerde yeniden oluşturulmuş klasör."
        case .otherVolume: "Bu klasör başka bir diskte."
        case .accessDenied: "Bu klasöre erişilemiyor."
        case .otherFolder: "Bu, öğenin geldiği klasör değil."
        case .missing: "Klasör artık yerinde değil."
        case .volumeOffline: "Klasörün diski bağlı değil."
        case .volumeUnidentified: "Diskin kimliği doğrulanamadı."
        case .unreadable: "Klasör okunamadı."
        }
    }
}
