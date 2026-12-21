# Arın | Kalıcı temizlik geçmişi

**Durum** · Taslak, inceleme bekliyor · v0.2.x sonrası · [Çöp Sepeti oturumu (PR #8)](https://github.com/mwerrtt/arin-mac/pull/8) üzerine kurulur

Bu belge temizlik geçmişinin nasıl saklanacağını, geri almanın uygulama kapandıktan sonra nasıl çalışacağını ve Geçmiş ekranındaki bal kavanozu ölçümünü tanımlar. Kod içermez. Kararlar [PLAN.md](../../PLAN.md) ile uyumludur:

- Geçmişte tarih, kategori, durum ve boyut tutulur. Kullanıcı geçmişi silebilir.
- Geri alma için gereken konum bilgileri özetlerden ayrı ve korumalı tutulur.
- Çöp Sepeti boşaltılmışsa geri alma sözü verilmez.
- Bal kavanozunda aynı gün aynı birimdeki ilk ve son ölçüm karşılaştırılır. Çöp Sepeti'ne taşınan boyutlar bu sayıya eklenmez.
- Telemetri yoktur. Hata raporlarında yollar maskelenir.

## 1. Sorun

PR #8 ile `TrashRecord`'lar yalnız bellekte duruyor. Uygulama kapanınca:

1. "Son işlemler" listesi kaybolur.
2. Çöp Sepeti'ndeki öğeler Arın üzerinden geri alınamaz.
3. Sandbox, kullanıcının seçtiği klasörlere erişimi yalnız o oturum boyunca verir. Yeniden açılışta özgün klasöre yazma izni yoktur.
4. Bal kavanozu için günün ilk ölçümü bilinmez.

## 2. Hedefler ve sınırlar

| Hedef | Sınır |
| --- | --- |
| Her temizlik oturumu ve sonucu kalıcı olarak kaydedilir | Dosya içeriği, dosya adı listesi veya kişisel yol özetlere girmez |
| Çöp Sepeti'nde duran öğeler uygulama yeniden açıldıktan sonra da geri alınabilir | Çöp Sepeti boşaltıldıysa ya da öğe değiştiyse geri alma önerilmez |
| Günlük boş alan değişimi birim bazında gösterilir | Haftalık ve aylık grafikler kapsam dışında |
| Uygulama işlem ortasında kapansa da kayıt tutarlı kalır | Ağ, bulut eşitleme ve dışa aktarma yok |
| Kullanıcı geçmişi tek adımda tamamen silebilir | Silinen geçmiş geri getirilmez |

## 3. Veri modeli

Geçmiş iki ayrı depodan oluşur. Ayrımın amacı, özetlerin hiçbir zaman yol bilgisi taşımaması.

### 3.1 Özet deposu (yol yok)

| Tip | Alanlar |
| --- | --- |
| `HistoryRun` | `id`, `startedAt`, `finishedAt`, `mode` (`moveToTrash`; dry-run kaydedilmez), `completion` (`completed` / `stopped` / `interrupted`), `appVersion`, `selected` (`Total`), `moved` (`Total`), `counts` (durum başına sayı), `volumes` (birim UUID'leri) |
| `HistoryItem` | `runID`, `ticketID` (varsa), `category`, `reason`, `risk`, `logicalSize`, `allocatedSize`, `status` (dilden bağımsız kod), `restoreState` |
| `VolumeSample` | `volumeID` (birim UUID'si), `takenAt`, `available`, `availableForImportantUsage`, `capacity`, `trigger` (`launch`, `refresh`, `beforeCleanup`, `afterCleanup`) |

- **Kalıcı birim kimliği:** `volumeID` olarak `volumeUUIDStringKey` kullanılır. `ScanItem.ID` içindeki aygıt numarası (`st_dev`) yeniden başlatmada değişebilir, bu yüzden kalıcı kayıtlarda kullanılmaz.
- **`restoreState`:** `inTrash`, `restored`, `restoredAsCopy`, `notInTrash`, `unknown`. Ekranda gösterilecek durumun kaynağıdır.

### 3.2 Geri alma deposu (korumalı)

| Tip | Alanlar |
| --- | --- |
| `RestoreTicket` | `id`, `runID`, `itemKind` (dosya/klasör), `original` (yol), `originalFolderBookmark` (güvenlik kapsamlı yer imi), `trashed` (yol), `trashedBookmark` (varsa), `volumeID`, `inode`, `fingerprint` (`ItemFingerprint`), `movedAt`, `state`, `stateCheckedAt` |

- **Kimlik:** `volumeID + inode` taşınan öğenin kalıcı kimliğidir. Aynı birimde Çöp Sepeti'ne taşıma bir yeniden adlandırmadır, dolayısıyla inode değişmez. Geri almadan önce bu çift ve parmak izi karşılaştırılır.
- **Korunma:** Depo, anahtarı Keychain'de tutulan AES-GCM (CryptoKit) ile şifrelenir. Sandbox kapsayıcısı zaten uygulamaya özeldir; şifreleme, yedeklerde ve disk görüntülerinde yolların düz metin görünmemesi için ek bir katmandır.
- **Bağlantı:** Özet tarafındaki `HistoryItem.ticketID` yalnız rastgele bir UUID taşır. Geri alma deposu silinirse özetler bozulmadan kalır, yalnız geri alma seçeneği kaybolur.

## 4. Saklama

| Konu | Karar |
| --- | --- |
| **Konum** | Sandbox kapsayıcısında `Library/Application Support/Arin/History/` |
| **Biçim** | Dış bağımlılık yok: depo başına bir JSON dosyası, `schemaVersion` alanıyla. Beklenen hacim küçük: yılda birkaç yüz oturum ve birkaç bin öğe. |
| **Yazma** | Geçici dosyaya yazılır ve `rename` ile atomik olarak değiştirilir. Yazma tek bir `HistoryStore` aktörü üzerinden sıralanır. |
| **Bozulma** | Okunamayan dosya `*.corrupt-<tarih>` adıyla kenara alınır, boş depoyla devam edilir ve arayüze "geçmiş okunamadı" bildirilir. Sessizce silinmez. |
| **Sürüm geçişi** | `schemaVersion` artınca açılışta adım adım geçiş yapılır. Geçişten önce yedek alınır. |
| **Saklama süresi** | Özetler varsayılan 90 gün. Kapanmış biletler (`restored`, `notInTrash`) 30 gün sonra silinir. `inTrash` biletler öğe Çöp Sepeti'nde kaldıkça tutulur. Süreler ayarlardan değiştirilebilir (açık soru 1). |

SwiftData ve Core Data değerlendirildi. Veri hacmi küçük ve şema basit; JSON ile hem test hem şema geçişi daha kolay. Hacim büyürse SQLite'a geçiş `HistoryStore` arayüzü değişmeden yapılabilir.

## 5. Yazma akışı ve çökme güvenliği

Taşıma ile kayıt arasında uygulama kapanırsa öğe Çöp Sepeti'nde kalır ama bileti olmaz. Bunu önlemek için kayıt, taşımadan **önce** yazılır.

```
CleanupSession                        HistoryRecorder (aktör)
──────────────                        ───────────────────────
oturum başlar           ──────────▶  HistoryRun(state: running) yaz, VolumeSample(beforeCleanup)
öğe doğrulandı          ──────────▶  RestoreTicket(state: pending, original, yer imi) yaz
trashItem başarılı      ──────────▶  bileti güncelle: trashed, state: inTrash
trashItem başarısız     ──────────▶  bileti sil, HistoryItem(status: failed)
atlandı / iptal         ──────────▶  HistoryItem(status: skipped / cancelled)
oturum biter            ──────────▶  HistoryRun(completion), VolumeSample(afterCleanup)
```

- **Kaydedici:** `HistoryRecorder`, `CleanupSession`'ın olaylarını dinler. Oturum kodu geçmişten habersiz kalır, testlerde kaydedici çıkarılabilir.
- **Engelleme:** `pending` bilet diske yazılmadan taşıma başlamaz. Bunun için `CleanupSession`'a öğe başına `willMove` adında küçük bir asenkron kanca eklenir. Bu, PR #8'deki tek API eklemesi olur.
- **Açılışta uzlaştırma:** Uygulama açılırken `pending` kalan biletler ve `running` kalan oturumlar denetlenir:
  - Öğe özgün yerindeyse (aynı inode) bilet silinir; durum `notMoved` olur.
  - Öğe yerinde yoksa Çöp Sepeti'nde aynı inode aranır. Bulunursa bilet `inTrash` olarak tamamlanır, bulunamazsa `unknown` olur ve geri alma önerilmez.
  - Oturum `interrupted` olarak kapatılır.

## 6. Uygulama yeniden açıldıktan sonra geri alma

### 6.1 Erişim

Sandbox'ta kalıcı erişim yalnız güvenlik kapsamlı yer imleriyle mümkün.

- **Yer imleri:** Taşımadan önce özgün klasör için bir yer imi alınır (`withSecurityScope`). Geri alma bu yer imini çözüp `startAccessingSecurityScopedResource` çağırır.
- **Çöp Sepeti'ndeki öğe:** `trashItem`'ın döndürdüğü konuma sandbox'lı uygulamanın erişip erişemediği, test hesabındaki `--trash-probe` sonucuna bağlı:
  - Aynı oturumda erişim varsa taşımadan hemen sonra bu konum için de yer imi alınır.
  - Erişim yoksa yeniden açılışta geri alma Finder'a yönlendirilir: arayüz Çöp Sepeti'ni öğe seçili olarak açar ve "Geri Koy" komutunu önerir. Arın bu durumda öğeyi kendisi taşımaz.
- **Yeni izin gerekir:** `com.apple.security.files.bookmarks.app-scope`. Bu bir izin değişikliği; PR'da ayrıca belirtilecek.

### 6.2 Durum denetimi

Geçmiş ekranı açıldığında ve geri almadan hemen önce, her `inTrash` bilet şu sırayla denetlenir:

1. Yer imi çözülebiliyor mu? Bayatsa yenilenir, çözülemiyorsa `unknown`.
2. Çöp Sepeti'ndeki konumda aynı `volumeID + inode` var mı? Yoksa `notInTrash`; Çöp Sepeti boşaltılmış demektir.
3. Parmak izi aynı mı? Değilse geri alma yine mümkün, ama arayüz "Çöp Sepeti'ndeyken değişti" uyarısı gösterir.
4. Özgün klasör var mı? Yoksa `originalFolderMissing`. Klasör yeniden oluşturulmaz.

Yalnız bu denetimden geçen biletler için "Geri al" düğmesi gösterilir. Böylece Çöp Sepeti boşaltılmışsa geri alma sözü verilmemiş olur.

### 6.3 Çakışma

Geri alma, PR #8'deki `TrashRestorer` ile aynı kuralları kullanır:

- Çakışmada öğe bazında "İkisini de sakla" ya da "Atla" sorulur; isteğe bağlı "Tümüne uygula" yalnız o geri alma işleminde geçerlidir.
- Taşıma `RENAME_EXCL` ile yapılır; hiçbir şeyin üzerine yazılmaz.
- Sonuç bilete ve `HistoryItem.restoreState`'e yazılır.

## 7. Bal kavanozu ölçümü

| Kural | Uygulama |
| --- | --- |
| Ölçüm anları | Açılışta, ana ekranın dakikalık yenilemesinde (en fazla 15 dakikada bir kaydedilir), her temizlikten hemen önce ve hemen sonra |
| Gün sınırı | Kullanıcının yerel takvimi. Gün değişince yeni gün ilk ölçümle başlar |
| Karşılaştırma | Aynı `volumeID` için günün ilk ve son `available` değeri |
| Kutlama | Fark pozitifse ve günde en az iki ölçüm varsa. Eksik ölçüm veya negatif fark: kutlama yok, sayı olduğu gibi gösterilir |
| Ayrı tutulan değerler | Seçilen boyut, Çöp Sepeti'ne taşınan boyut ve ölçülen boş alan değişimi hiçbir zaman toplanmaz ya da birbirinin yerine kullanılmaz |
| Purgeable alan | Ana sayı temizlenebilir alan hariç `available` üzerinden hesaplanır. `availableForImportantUsage` ayrıca saklanır; ana ekranla tutarlılık açık soru 3'te |

Not: Çöp Sepeti'ne taşımak alan açmaz. Kavanoz, kullanıcı Çöp Sepeti'ni boşalttıktan sonraki ölçümde dolar. Arayüz bunu "Çöp Sepeti boşaltıldığında alan açılır" diye açıklamalı.

## 8. Gizlilik

- **Özetler:** Yol, dosya adı veya kullanıcı adı yok; yalnız kategori, neden, boyut ve durum kodları.
- **Geri alma deposu:** Şifreli. Geçmiş silindiğinde depo, Keychain anahtarı ve yer imleri birlikte silinir.
- **"Geçmişi sil":** Hem özetleri hem biletleri siler. Çöp Sepeti'ndeki öğeler yerinde kalır, ama artık Arın'dan geri alınamaz; arayüz bunu onaydan önce söyler.
- **Günlükler ve hata raporları:** Yollar `~/…/<kategori>` biçiminde maskelenir. Ağ yok, telemetri yok, dışa aktarma yok.
- **Testler:** Yalnız geçici dizinde sentetik veri kullanılır. Kullanıcının gerçek Çöp Sepeti ve Keychain'i otomatik testlerde kullanılmaz; Keychain için sahte bir anahtar sağlayıcı kullanılır.

## 9. Arayüz için API taslağı

```swift
actor HistoryStore {
    func runs(limit: Int) -> [HistoryRun]                 // en yeni önce
    func items(in run: HistoryRun.ID) -> [HistoryItem]
    func today(on volume: String) -> DailyChange?         // ilk/son ölçüm ve fark, yoksa nil
    func restorable(in run: HistoryRun.ID) async -> [RestoreCandidate]   // 6.2 denetiminden geçenler
    func restore(_ tickets: [RestoreTicket.ID],
                 decide: @Sendable (RestoreConflict) async -> RestoreDecision) async -> RestoreResult
    func deleteAll() async throws
    var changes: AsyncStream<HistoryChange> { get }       // liste güncellemeleri
}
```

- `RestoreCandidate` arayüze yalnız görüntüleme için ad ve klasör adını verir; tam yol, ayrıntı panelinde kullanıcı isterse gösterilir.
- `DailyChange` içinde `first`, `last`, `difference` ve `isCelebration` alanları olur; kutlama kararı arayüze bırakılmaz.

## 10. Test planı

| Alan | Senaryo |
| --- | --- |
| Depo | Atomik yazma; okunamayan dosyanın kenara alınması; şema geçişi; eşzamanlı yazmaların sıralanması |
| Çökme | Her adımda (`pending`, taşındı, kaydedildi) süreç kesilmiş gibi depo bırakılır; açılışta uzlaştırma doğru durumu üretir |
| Gizlilik | Özet dosyasında hiçbir test yolunun ya da dosya adının geçmediği bayt düzeyinde aranır; geri alma deposu şifresiz okunamaz |
| Geri alma | Yeniden "açılmış" depoyla: aynı inode, Çöp Sepeti boşaltılmış, öğe değiştirilmiş, özgün klasör silinmiş, çakışma ve "Tümüne uygula" |
| Bal kavanozu | Gün sınırı, tek ölçüm, negatif fark, birden çok birim, saat dilimi değişimi |
| Silme | "Geçmişi sil" sonrası depo dosyaları, anahtar ve yer imleri yok; Çöp Sepeti'ndeki öğeler yerinde |

Testler PR #8'deki gibi sahte `TrashService`, sahte anahtar sağlayıcı ve geçici dizinle çalışır.

## 11. Önerilen PR'lar

1. **Özet deposu ve ölçümler:** `HistoryStore`, `HistoryRun`, `HistoryItem`, `VolumeSample`, `HistoryRecorder`. Geri alma yok.
2. **Geri alma biletleri:** Şifreli depo, yer imleri, `willMove` kancası, açılışta uzlaştırma, yeniden açılış sonrası geri alma. `bookmarks.app-scope` izni bu PR'da.
3. **Arayüz:** Geçmiş ekranı, bal kavanozu, "Geçmişi sil" onayı (SwiftUI ekibi).

PR 2, test hesabındaki `--trash-probe` sonucunu bekler (bkz. 6.1).

## 12. Açık sorular

1. Saklama süreleri 90 ve 30 gün olarak uygun mu, ayarlardan değiştirilebilsin mi?
2. Çöp Sepeti'ne erişim yoksa (6.1) Finder'daki "Geri Koy"a yönlendirme kabul edilebilir mi?
3. Bal kavanozunun ana sayısı `available` mı olsun, ana ekranla aynı biçimde `availableForImportantUsage` mı?
4. Geri alma deposunun Keychain ile şifrelenmesi gerekli mi, yoksa sandbox kapsayıcısı yeterli mi?
5. "Geçmişi sil" Çöp Sepeti'ndeki öğeler için ayrı bir uyarı göstersin mi, yoksa tek onay yeterli mi?
