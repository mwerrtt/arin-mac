# Arın | Kalıcı temizlik geçmişi

**Durum** · Kararlar alındı (bölüm 12) · v0.2.x sonrası · [Çöp Sepeti oturumu (PR #8)](https://github.com/mwerrtt/arin-mac/pull/8) üzerine kurulur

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
| `HistoryRun` | `id`, `startedAt`, `finishedAt`, `state` (`running` / `completed` / `stopped` / `interrupted`), `appVersion`, `volumes` (birim UUID'leri), `freeSpaceChange`, `items`. Seçilen ve taşınan toplamlar `items` üzerinden hesaplanır, ayrıca saklanmaz. Dry-run kaydedilmez. |
| `HistoryItem` | `id` (rastgele), `category`, `reason`, `risk`, `logicalSize`, `allocatedSize`, `status` (dilden bağımsız kod); PR 2 ile `ticketID` ve `restoreState` |
| `VolumeDay` | `volumeID` (birim UUID'si), `day` (yerel gün), `first`, `last` (`VolumeSample`) |
| `VolumeSample` | `takenAt`, `available`, `availableForImportantUsage`, `capacity` |

- **Kalıcı birim kimliği:** `volumeID` olarak `volumeUUIDStringKey` kullanılır. `ScanItem.ID` içindeki aygıt numarası (`st_dev`) yeniden başlatmada değişebilir, bu yüzden kalıcı kayıtlarda kullanılmaz.
- **`restoreState`:** `inTrash`, `restored`, `restoredAsCopy`, `notInTrash`, `accessDenied`, `volumeOffline`, `expiredUnverified`. Ekranda gösterilecek durumun kaynağıdır.

### 3.2 Geri alma deposu (korumalı)

> Anahtar, dosya düzeni, yer imleri ve kurtarma için ayrıntılar: [restore-store.md](restore-store.md). Bölüm 4'teki "depo başına bir dosya" kararı bu depo için kayıt başına dosya olarak değişti.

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
| **Bozulma** | Çözümlenemeyen dosya `*.corrupt-<kimlik>` adıyla kenara alınır, boş depoyla devam edilir ve arayüze "geçmiş okunamadı" bildirilir. Sessizce silinmez. Dosyaya erişilemiyorsa ya da dosya daha yeni bir Arın sürümünden kalmışsa yerinde bırakılır ve üzerine yazılmaz. |
| **Sürüm geçişi** | `schemaVersion` artınca açılışta adım adım geçiş yapılır. Geçişten önce yedek alınır. |
| **Saklama süresi** | Özetler ve ölçümler varsayılan 90 gün. Kapanmış biletler (`restored`, `restoredAsCopy`, `notInTrash`, `expiredUnverified`) 30 gün sonra silinir. İki süre de ayarlardan değiştirilebilir. `inTrash` biletler öğe Çöp Sepeti'nde kaldıkça tutulur; böyle bir bileti olan oturumun özeti de 90 gün dolsa bile silinmez, yoksa geri alma ekrandan ulaşılamaz olurdu. |

SwiftData ve Core Data değerlendirildi. Veri hacmi küçük ve şema basit; JSON ile hem test hem şema geçişi daha kolay. Hacim büyürse SQLite'a geçiş `HistoryStore` arayüzü değişmeden yapılabilir.

## 5. Yazma akışı ve çökme güvenliği

Taşıma ile kayıt arasında uygulama kapanırsa öğe Çöp Sepeti'nde kalır ama bileti olmaz. Bunu önlemek için kayıt, taşımadan **önce** yazılır.

```
CleanupSession                        HistoryRecorder (aktör)
──────────────                        ───────────────────────
oturum başlar           ──────────▶  HistoryRun(state: running) yaz, boş alanı ölç
öğe doğrulandı          ──────────▶  RestoreTicket(state: pending, original, yer imi) yaz
trashItem başarılı      ──────────▶  bileti güncelle: trashed, state: inTrash
trashItem başarısız     ──────────▶  bileti sil, HistoryItem(status: failed)
atlandı / iptal         ──────────▶  HistoryItem(status: skipped / cancelled)
oturum biter            ──────────▶  HistoryRun(state, freeSpaceChange), boş alanı ölç
```

- **Kaydedici:** `HistoryRecorder`, `CleanupSession`'ın olaylarını dinler. Oturum kodu geçmişten habersiz kalır, testlerde kaydedici çıkarılabilir.
- **Engelleme:** `pending` bilet diske yazılmadan taşıma başlamaz. Bunun için `CleanupSession`'a öğe başına `willMove` adında küçük bir asenkron kanca eklenir. Bu, PR #8'deki tek API eklemesi olur.
- **Disk kimliği:** Geri alma kaydı öğeyi disk UUID'siyle bulur, bu yüzden diski doğrulanamayan öğe taşınmaz. Ayrıntılar: [restore-records.md](restore-records.md), bölüm 4.5.
- **Açılışta uzlaştırma:** Uygulama açılırken `pending` kalan biletler ve `running` kalan oturumlar denetlenir:
  - Öğe özgün yerindeyse (aynı inode) bilet silinir; durum `notMoved` olur.
  - Öğe yerinde yoksa Çöp Sepeti'nde aynı inode aranır. Bulunursa bilet `inTrash` olarak tamamlanır. Çöp Sepeti'nin tamamı arandı ve bulunamadıysa `notInTrash`, erişim yoksa `accessDenied`, disk bağlı değilse `volumeOffline` olur. Ayrıntılar: [restore-records.md](restore-records.md).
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

1. Yer imi çözülebiliyor mu? Bayatsa yenilenir; çözülemiyorsa `accessDenied`, disk bağlı değilse `volumeOffline`.
2. Çöp Sepeti'ndeki konumda aynı `volumeID + inode` var mı? Yoksa `notInTrash`; Çöp Sepeti boşaltılmış demektir.
3. Parmak izi aynı mı? Değilse öğe Arın'dan geri alınmaz (`modified`) ve arayüz "Çöp Sepeti'ndeyken değişti" der.
4. Özgün klasör var mı? Yoksa `originalFolderMissing`. Klasör yeniden oluşturulmaz. Yerinde başka bir klasör varsa öğe ancak kullanıcı o klasörü onaylarsa geri alınır.

Yalnız bu denetimden geçen biletler için "Geri al" düğmesi gösterilir. Böylece Çöp Sepeti boşaltılmışsa geri alma sözü verilmemiş olur.

### 6.3 Çakışma

Geri alma, PR #8'deki `TrashRestorer` ile aynı kuralları kullanır:

- Çakışmada öğe bazında "İkisini de sakla" ya da "Atla" sorulur; isteğe bağlı "Tümüne uygula" yalnız o geri alma işleminde geçerlidir.
- Taşıma `RENAME_EXCL` ile yapılır; hiçbir şeyin üzerine yazılmaz.
- Sonuç bilete ve `HistoryItem.restoreState`'e yazılır.

## 7. Bal kavanozu ölçümü

| Kural | Uygulama |
| --- | --- |
| Ölçüm anları | Açılışta, ana ekranın dakikalık yenilemesinde, her temizlikten hemen önce ve hemen sonra |
| Saklanan | Birim ve gün başına yalnız ilk ve son ölçüm. Son ölçüm bellekte hep günceldir, diske en fazla 15 dakikada bir yazılır |
| Gün sınırı | Kullanıcının yerel takvimi. Gün değişince yeni gün ilk ölçümle başlar |
| Karşılaştırma | Aynı `volumeID` için günün ilk ve son `available` değeri |
| Kapasite değişimi | Birimin kapasitesi gün içinde değişirse karşılaştırma o andan yeniden başlar |
| Kutlama | Fark pozitifse ve günde en az iki ölçüm varsa. Eksik ölçüm veya negatif fark: kutlama yok, sayı olduğu gibi gösterilir |
| Ayrı tutulan değerler | Seçilen boyut, Çöp Sepeti'ne taşınan boyut ve ölçülen boş alan değişimi hiçbir zaman toplanmaz ya da birbirinin yerine kullanılmaz |
| Purgeable alan | Kavanoz gerçek boş alanı, yani temizlenebilir alan hariç `available` değerini kullanır. `availableForImportantUsage` yalnız bilgi olarak saklanır |

Not: Çöp Sepeti'ne taşımak alan açmaz. Kavanoz, kullanıcı Çöp Sepeti'ni boşalttıktan sonraki ölçümde dolar. Arayüz bunu "Çöp Sepeti boşaltıldığında alan açılır" diye açıklamalı.

## 8. Gizlilik

- **Özetler:** Yol, dosya adı veya kullanıcı adı yok; yalnız kategori, neden, boyut ve durum kodları.
- **Geri alma deposu:** Şifreli. Geçmiş silindiğinde depo, Keychain anahtarı ve yer imleri birlikte silinir.
- **"Geçmişi sil":** Hem özetleri hem biletleri siler. Çöp Sepeti'ndeki öğeler yerinde kalır, ama artık Arın'dan geri alınamaz. Onay penceresi bunu açıkça belirtir. Finder'daki "Geri Koy" denenebilir, ama çalışacağı garanti edilmez.
- **Günlükler ve hata raporları:** Yollar `~/…/<kategori>` biçiminde maskelenir. Ağ yok, telemetri yok, dışa aktarma yok.
- **Testler:** Yalnız geçici dizinde sentetik veri kullanılır. Kullanıcının gerçek Çöp Sepeti ve Keychain'i otomatik testlerde kullanılmaz; Keychain için sahte bir anahtar sağlayıcı kullanılır.
- **Belirli bir dönemi silme:** `previewDeletion(of:)` son 24 saat, 7 gün, 30 gün veya tüm geçmiş için etkilenecek özet, ölçüm ve geri alma kayıtlarını sayar ve kapsamı o anda sabitler. `delete(_:givesUpRestoring:)` yalnız bu kapsamı siler; önizlemeden sonra oluşan kayıtlar tarihleri ne olursa olsun kalır. Açık geri alma kaydı etkileniyorsa ayrı onay zorunludur. Kapsam silmeden önce diske yazılır; yarım kalırsa açılışta aynı kapsam tamamlanır.
- **Dönemin tarihi:** Özet, temizliğin başlangıcına göre seçilir ve geri alma kayıtlarını birlikte götürür. Özeti olmayan kaydın kendi tarihi geçerlidir. Ölçümler tek tek değerlendirilir. Tarihi okunamayan (hasarlı veya anahtarı olmayan) kayıtlar yalnız "tüm geçmiş" seçilince silinir.

## 9. Arayüz için API taslağı

```swift
actor HistoryStore {
    func runs(limit: Int) -> [HistoryRun]                 // en yeni önce, öğeleriyle
    func today(on volume: String) -> DailyChange?         // ilk/son ölçüm ve fark, yoksa nil
    func restorable(in run: HistoryRun.ID) async -> [RestoreCandidate]   // 6.2 denetiminden geçenler
    func restore(_ tickets: [RestoreTicket.ID],
                 decide: @Sendable (RestoreConflict) async -> RestoreDecision) async -> RestoreResult
    func deleteAll() throws
    func changes() -> AsyncStream<Void>                   // her değişiklikte; yeniden oku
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

1. **Özet deposu ve ölçümler:** `HistoryStore`, `HistoryRun`, `HistoryItem`, `VolumeSample`. Geri alma yok. Oturum olaylarını depoya bağlayan `HistoryRecorder`, PR #8 birleştikten sonra eklenir.
2. **Geri alma biletleri:** Şifreli depo, yer imleri, `willMove` kancası, açılışta uzlaştırma, yeniden açılış sonrası geri alma. `bookmarks.app-scope` izni bu PR'da.
3. **Arayüz:** Geçmiş ekranı, bal kavanozu, "Geçmişi sil" onayı (SwiftUI ekibi).

PR 2, test hesabındaki `--trash-probe` sonucunu bekler (bkz. 6.1).

## 12. Kararlar

1. **Saklama:** Özetler 90 gün, kapanmış geri alma kayıtları 30 gün; ikisi de ayarlardan değiştirilebilir. Aktif geri alma kayıtları öğe Çöp Sepeti'nde kaldığı sürece korunur.
2. **Sandbox erişimi yoksa:** Kullanıcı Finder'daki "Geri Koy" seçeneğine yönlendirilir.
3. **Bal kavanozu:** Aynı gün ve aynı disk üzerindeki gerçek boş alan (`available`) değişimi kullanılır.
4. **Geri alma deposu:** Keychain destekli şifrelemeyle saklanır.
5. **"Geçmişi sil":** Onay, Arın üzerinden geri alma imkânının kaybolacağını açıkça belirtir.

Bekleyen tek konu, test hesabındaki `--trash-probe` sonucu (bkz. 6.1).
