# Arın | Şifreli geri alma deposu ve kalıcı klasör izinleri

**Durum** · Kararlar alındı (bölüm 12), son inceleme bekliyor · Kod içermez · [Geçmiş mimarisinin](cleanup-history.md) 3.2, 5 ve 6. bölümlerini ve [geri alma kayıtlarını](restore-records.md) tamamlar

Bu belge, geri alma kayıtlarının diske nasıl yazılacağını ve uygulama kapandıktan sonra klasörlere yeniden nasıl erişileceğini tanımlar. Kayıt modeli, disk doğrulaması ve karar kuralları `main`'de hazır; burada onları saran depo anlatılır.

## 1. Özet

- **Kayıt başına bir şifreli dosya.** Anahtar Keychain'de durur. Bir dosya bozulursa yalnız o kayıt kaybedilir.
- **Kayıt yazılmadan taşıma yok.** Önce oturumun ilk özeti, sonra öğenin geri alma kaydı kalıcı olarak yazılır. Ardından öğenin bütün içeriği ve diski bir kez daha doğrulanır, sonra taşınır.
- **Yer imi yalnız erişim içindir, kimlik değildir.** Nereye çözülürse çözülsün, disk UUID'si ve dosya numarası doğrulanmadan kullanılmaz ve yenilenmez.
- **Belirsizlikte kayıt korunur.** "Bakamadım" hiçbir zaman "yok" sayılmaz. Hiçbir hata kalıcı silmeye, üzerine yazmaya veya denetimin atlanmasına yol açmaz.
- **Geri alma garanti edilmez.** Arın geri almayı yalnız erişim ve kimlik o anda doğrulanıyorsa sunar. Finder'daki "Geri Koy" bir öneridir, söz değildir.
- **90 gün kuralı kapalı kalır.**

Ekip kararları [bölüm 12](#12-ekip-kararları)'de.

## 2. Ölçümler

macOS 26.6.2'de, geçici klasörler, geçici disk görüntüleri ve ad-hoc imzalı deneme uygulamalarıyla yapıldı. Gerçek Çöp Sepeti ve kişisel klasör kullanılmadı, Keychain'e yazılmadı.

| Soru | Sonuç | Tasarıma etkisi |
| --- | --- | --- |
| Öğe taşındı, eski yolda **başka** bir dosya var. Yer imi nereye çözülür? | Eski yoldaki **yanlış** dosyaya (`stale = true`) | Kimlik doğrulanmadan kullanılmaz |
| Aynı adlı **başka** bir disk takılı | **Yanlış** diske çözülür (`stale = true`) | UUID her seferinde doğrulanır |
| İki disk de bağlı, doğru olan `/Volumes/… 1` konumunda | Doğru diske çözülür | Kayıtlı yol tek başına kullanılmaz |
| Öğe veya klasör taşındı, eski yol boş | Yeni yerine çözülür (`stale = true`) | Finder'da adı değişen klasör bulunabilir |
| Disk bağlı değil | Çözülemez (Cocoa hatası 4) | Önce diske bakılır; bu hata "silinmiş" demek değildir |
| Yer iminde ne var? | Yol, klasör ve disk adı **düz metin** | Yalnız şifreli kaydın içinde durur |
| Anahtar yanlış, veri bozuk veya kayıt başka kaydın yerine konmuş | Üçü de aynı hata: `authenticationFailure` | Dosyada anahtar numarası tutulur |
| Şifreleyip kalıcı yazma (dosya ve klasör için `F_FULLFSYNC`), 2 KB'lık tek kayıt | Ortanca 9 ms, en çok 10 ms | Öğe başına iki yazma, yaklaşık 20 ms |
| Aynı işlem, 500 kayıtlık tek dosya / 5000 kayıtlık tek dosya | 9 ms / 13 ms | Hız iki düzende de yeterli; seçim dayanıklılığa göre yapıldı |
| Yedekleme dışı ayarı klasöre verildi, içindeki dosya `rename` ile değiştirildi | Ayar korunuyor; `tmutil` dosyayı da dışarıda sayıyor | Ayar klasöre verilir |
| Aynı klasör silinip yeniden oluşturuldu | Ayar **kayboluyor** | Her oluşturmadan sonra yeniden verilir ve okunarak doğrulanır |
| `HistoryStore.deleteAll()` özeti sildikten sonra hata verdi, ardından boş alan ölçüldü | Silinen geçmiş diske **geri yazıldı** (`main`'deki kod) | Bölüm 10; ilk uygulama PR'ında düzeltilecek |

**Yer imi izni:** `com.apple.security.files.bookmarks.app-scope` olmadan da sandbox içinde güvenlik kapsamlı yer imi oluşturulup çözülebildi. Deneme klasörü uygulamanın kendi alanındaydı ve ona erişim zaten vardı. Bu nedenle sonuç, kullanıcının seçtiği bir klasöre yeniden erişilebileceğini **kanıtlamaz** ve macOS 14 için bir şey söylemez.

**Henüz bilinmeyenler** (test hesabında bakılacak):

1. Arın kendi taşıdığı öğeye Çöp Sepeti'nde erişebiliyor mu, bu erişim yeniden açılışta sürüyor mu? Ev klasörü seçiliyken `~/.Trash` listelenemiyor (`EPERM`).
2. Kullanıcının seçtiği klasörün yer imi, uygulama yeniden açıldığında yazma erişimi veriyor mu? Yukarıdaki izin gerekli mi?
3. Veri korumalı Keychain'e yazılabiliyor mu? Ad-hoc imzalı sandbox uygulamasında olmayan bir öğeyi aramak izin hatası değil "bulunamadı" döndürdü. Yazma denenmedi; ad-hoc ve gerçek imzayla ayrıca bakılacak.

## 3. Anahtar yönetimi

### 3.1 Hangi Keychain

macOS'ta iki Keychain vardır ([Apple TN3137](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)):

| | Veri korumalı | Dosya tabanlı (`login`) |
| --- | --- | --- |
| Apple'ın önerisi | Varsayılan seçim | Kaldırılma yolunda |
| Erişim ölçüsü | İmzadaki Keychain grubu | Öğe başına erişim listesi |
| Gereksinim | Provisioning profiliyle onaylanan yetki | Yok |
| Ad-hoc imzalı paket | Apple'a göre yetki profille onaylanmalı; ölçümde yalnız arama denendi | Yeni derleme farklı uygulama sayılabilir ve kullanıcıya parola sorulabilir |

**Karar:** Yayımlanan sürüm yalnız veri korumalı Keychain'i kullanır. Bunun için Developer ID kimliği, Keychain grubu yetkisi ve provisioning profili gerekir.

- **Otomatik geçiş yok.** Veri korumalı Keychain'e erişilemezse dosya tabanlı olana dönülmez; depo `keyUnavailable` olur. Geçiş yapılsaydı anahtar "kaybolmuş" görünür ve eski kayıtlar açılamazdı.
- **Geliştirme** sahte anahtar sağlayıcısıyla sürer. Sahte sağlayıcı yalnız test hedefinde bulunur, uygulamaya girmez. Gerçek sağlayıcı eklenene kadar uygulamada anahtar yoktur ve gerçek taşıma kapalıdır.
- **Gerçek Keychain** ayrı onay ve test aşamasındadır.

### 3.2 Anahtar

| Konu | Karar |
| --- | --- |
| Tür | 256 bit rastgele `SymmetricKey`, genel parola öğesi olarak |
| Numara | Her anahtarın rastgele bir `keyID`'si vardır; Keychain öğesinin hesap alanında ve her kayıt dosyasında yer alır |
| Erişilebilirlik | `WhenUnlockedThisDeviceOnly`: ekran kilitliyken okunmaz, başka Mac'e taşınmaz |
| iCloud | Eşitlenmez |
| Oluşturma | Yalnız ilk gerçek temizlikte ve yalnız **hiç kayıt yokken**. Kayıt var ama anahtar yoksa yeni anahtar üretilmez |
| Çakışma | Öğe zaten varsa üzerine yazılmaz, var olan okunur |
| Bellekte | Yalnız depo aktöründe tutulur; günlüğe ve hata metnine girmez |

Anahtar erişimi `RestoreKeyProvider` protokolünün arkasındadır. Otomatik testler sahte sağlayıcı kullanır, gerçek Keychain'e dokunmaz.

### 3.3 Neye karşı korur

- **Korur:** Yedekte, disk görüntüsünde veya kopyalanmış dosyada yolların okunmasına; kaydın değiştirilmesine; bir kaydın başka birinin yerine konmasına.
- **Korumaz:** Kullanıcının açık oturumunda çalışan ve Keychain'e erişebilen kötü amaçlı yazılıma; bir kaydın kendi eski sürümüyle değiştirilmesine. Eski kayıt zarar vermez, çünkü karar her zaman diskte görülene göre verilir.
- **Gizlemez:** Kayıt sayısını, dosya boyutlarını ve tarihlerini.

## 4. Dosya düzeni ve şifreleme

```
Library/Application Support/Arin/History/     (sandbox kapsayıcısında)
├── lock                      iki depo için tek yazar kilidi
├── deleting                  yalnız silme sürerken bulunur
├── summary.json              özetler, yol yok (mevcut)
└── Restore/                  0700, yedeklemeye alınmaz
    ├── <kayıt kimliği>.ticket
    └── damaged/              açılamayan kayıtlar
```

Her `.ticket` dosyası:

| Bölüm | İçerik |
| --- | --- |
| Başlık (açık) | Biçim imzası, biçim sürümü, `keyID` |
| Gövde (şifreli) | `AES.GCM` ile şifrelenmiş `RestoreTicket` JSON'u; her yazmada yeni rastgele nonce |
| Doğrulanan ek veri | Başlığın tamamı ve dosya adındaki kayıt kimliği |

- **Neden tek dosya değil:** Geçmiş mimarisi depo başına bir dosya öngörüyordu. Tek dosyada bir bit bozulsa AES-GCM bütün geri alma kayıtlarını açılamaz kılardı. Kayıtlar birbirinden bağımsız olduğu için dosyalar arası tutarlılık gerekmez.
- **Yer imi:** Kaydın içinde durur; Keychain'e, ayarlara veya özetlere yazılmaz.
- **Yedekleme:** `Restore/` klasörü yedekleme dışındadır (`isExcludedFromBackup`). Özetler yol içermez ve bu ayarın dışındadır.
  - Ayar klasör her oluşturulduğunda verilir ve yeni bir `URL` ile okunarak doğrulanır.
  - Açılışta, her oturumun başında ve geçmiş silindikten sonra yeniden okunur; kaybolmuşsa yeniden verilir.
  - Verilemiyorsa taşıma sürer ve durum arayüze bildirilir. Kayıtlar şifrelidir, anahtar da yedekten başka bir Mac'e taşınmaz.
- **Tek yazar:** `flock` ile kilitlenir ve özetleri de kapsar. İkinci bir Arın açılırsa iki depoya da yazamaz, temizlik ve geri alma yapamaz; "Arın zaten açık" denir.
- **Sürüm:** Daha yeni bir Arın'ın yazdığı kayda dokunulmaz.

### 4.1 Güvenli yazma

1. Aynı klasörde yeni bir geçici dosya açılır (`O_EXCL`, izin `0600`).
2. Şifreli veri yazılır ve `F_FULLFSYNC` ile diskin kalıcı alanına indirilir. `fsync` yetmez; veriyi diskin ön belleğinde bırakabilir.
3. `rename` ile yerine konur.
4. Klasör de aynı şekilde kalıcılaştırılır.

Yazmanın üç sonucu vardır:

| Sonuç | Ne zaman | Diskte ne var |
| --- | --- | --- |
| `saved` | Dört adım da başarılı | Yeni kayıt |
| `notSaved` | 1. veya 2. adım başarısız | Eski kayıt, olduğu gibi. Geçici dosya silinir |
| `uncertain` | 3. veya 4. adım hata verdi | **Bilinmiyor.** Elektrik kesilirse eski veya yeni kayıt kalabilir |

Yarım kalmış geçici dosyalar açılışta silinir; hiçbir zaman kayıt olarak okunmaz.

### 4.2 Belirsiz yazma

`rename` başarılı olup klasör kalıcılaştırılamadıysa uygulama yeni kaydı görür, ama elektrik kesilirse eskisi geri gelebilir. Bu durumda **eski kaydın korunduğu da yeni kaydın kalıcı olduğu da varsayılmaz**.

1. Depo `writeUncertain` durumuna geçer. **Hiçbir yeni taşıma başlamaz**; oturumda kalan öğeler `restoreRecordUnavailable` ile atlanır.
2. Belirsiz kalan kayıt silinmez.
   - `pending` yazılırken olduysa öğe taşınmaz. Kayıt diskte kalırsa açılışta öğe yerinde görülür ve kayıt silinir.
   - `inTrash` yazılırken olduysa öğe zaten taşınmıştır. Diskte `pending` de kalsa `inTrash` da kalsa açılıştaki uzlaştırma aynı sonuca varır.
3. Yeniden denemede yalnız kalıcılaştırma tekrarlanmaz. Başarısız bir kalıcılaştırmadan sonraki çağrı, veri diske inmeden başarılı dönebilir. Kayıt yeni bir geçici dosyayla baştan yazılır.
4. Dört adım da başarılı olunca depo yeniden `ready` olur. Olmazsa taşıma kapalı kalır; tarama, disk haritası ve prova çalışır.

Kayıt silmede de aynı kural geçerlidir: klasör kalıcılaştırılamadıysa silinen kayıt geri gelebilir. Zararsızdır, açılışta yeniden değerlendirilir.

## 5. Taşıma akışı

**Oturum başında**, hiçbir öğeye dokunmadan:

1. Depo açık, kilit alınmış ve anahtar okunabilir olmalı.
2. Oturumun ilk özeti `HistoryStore.begin()` ile, bölüm 4.1'deki güvenli yazmayla kaydedilir. **Kaydedilemezse taşıma başlamaz.**

Biri başarısızsa hiçbir öğe taşınmaz ve neden baştan söylenir. "Yine de taşı" seçeneği yoktur.

**Her öğe için** sırayla:

| Adım | İşlem | Başarısızsa |
| --- | --- | --- |
| 1 | `CleanupValidator` tam denetimi, plandaki parmak izine karşı | Öğe atlanır |
| 2 | Özgün klasörün yer imi ve kimliği (disk UUID'si, dosya numarası) alınır | Kimlik alınamazsa öğe atlanır. Yalnız yer imi alınamazsa kayıt yer imsiz yazılır |
| 3 | `pending` kaydı güvenli yazılır | **Taşınmaz**, `restoreRecordUnavailable` |
| 4 | Son doğrulama (aşağıda) | Kayıt silinir, öğe nedeniyle atlanır |
| 5 | Çöp Sepeti'ne taşınır | Aşağıya bakın |
| 6 | Çöp Sepeti'ndeki yol, taşıma sonrası parmak izi ve varsa yer imi eklenir, kayıt `inTrash` olarak yazılır | Aşağıya bakın |
| 7 | Özet güncellenir | Oturum uyarıyla sürer; özet sonra tamamlanır (bölüm 6.2) |

### 5.1 Son doğrulama

Kaydı yazmak zaman alır; bu sırada klasörün içi değişebilir. Yalnız üst klasörün zamanına bakmak yetmez: alt klasördeki bir değişiklik üst klasörün zamanlarını değiştirmez. Bu yüzden 4. adım 1. adımın **tamamını** yineler:

1. Öğenin türü, kimliği, kuralları ve sahip uygulaması yeniden denetlenir.
2. İçerik baştan sona yeniden gezilir. Parmak izi her öğenin göreli yolunu, türünü, dosya numarasını, boyutunu, değişiklik ve durum değişikliği zamanını kapsar. Eklenen, silinen, taşınan veya aynı boyutla yeniden yazılan her dosya farkı ortaya çıkarır.
3. Sonuç **1. adımda kullanılan plan parmak iziyle** karşılaştırılır. Araya yeni bir temel değer konmaz; konsaydı iki denetim arasındaki değişiklik kabul edilmiş olurdu.
4. En son disk UUID'si sorulur. Bununla 5. adım arasında bekleme, dosya yazma veya kullanıcıya soru yoktur.

- **Maliyet:** Klasör içeriği öğe başına iki kez gezilir. Büyük klasörlerdeki süre bağlama PR'ında ölçülecek.
- **Kalan aralık:** macOS bir klasörü taşıma için kilitlemeye izin vermez. Son bakış ile taşıma arasındaki çok kısa sürede yapılan değişiklik yakalanamaz. Böyle bir değişiklik kaybolmaz, öğeyle birlikte Çöp Sepeti'ne gider.

### 5.2 Hatalar

- **5 başarısız:** Özgün yerde hâlâ aynı öğe varsa kayıt silinir ve `failed` bildirilir. Emin olunamıyorsa kayıt `pending`, özet `unknown` kalır ve açılışta uzlaştırılır. Kalıcı silmeye hiçbir durumda geçilmez.
- **6 başarısız:** Öğe taşınmıştır ve diskte en az `pending` kaydı vardır. Oturum yeni öğe taşımadan durur, yazma oturum sonunda bir kez daha denenir. Olmazsa açılıştaki uzlaştırma tamamlar.
- **7 başarısız:** Geri almayı sağlayan kayıt yazılmıştır, oturum uyarıyla sürer. Bu yalnız ilk özet başarıyla yazıldıysa geçerlidir.
- **Süre:** Kayıt yazma öğe başına yaklaşık 20 ms ekler; ikinci içerik gezisi buna dahil değildir.

`CleanupSession` bunun için öğe başına iki kanca alır: `willMove` (2. ve 3. adım) ve `didMove` (6. adım). Oturum, depo olmadan da test edilebilir.

## 6. Çökme sonrası kurtarma

Açılışta, kilit alındıktan ve varsa yarım kalmış silme bitirildikten sonra, yeni bir temizlikten önce çalışır. Hiçbir öğeyi taşımaz.

### 6.1 Kayıtlar

| Çökme anı | Diskte ne kalır | Açılışta |
| --- | --- | --- |
| Kayıt yazılırken | Geçici dosya veya eski kayıt | Geçici dosya silinir |
| Kayıt yazıldı, taşınmadı | `pending`, öğe yerinde | Özet "taşınmadı" olur, sonra kayıt silinir |
| Taşındı, sonuç yazılmadı | `pending`, öğe Çöp Sepeti'nde | Bulunursa `inTrash`; Çöp Sepeti okunamıyorsa `accessDenied` ve Finder'a yönlendirme |
| Sonuç yazıldı, özet yazılmadı | Kayıt güncel, özet eski | Özet kayıttan tamamlanır (6.2) |
| Geri alma başladı, sonuç yazılmadı | `restoreStartedAt` dolu | Aşağıya bakın |
| Geçmiş silinirken | `deleting` işareti | Önce silme tamamlanır (bölüm 10); kurtarma çalışmaz |

**Geri alma sırasında çökme.** Öğe "İkisini de sakla" ile yeni adla geri yüklenmiş ama sonuç yazılmamışsa, mevcut kurallar onu ne özgün yerinde ne Çöp Sepeti'nde bulur ve `notInTrash` der. Bu yanıltıcıdır. Bu yüzden geri almadan önce kayda yalnız `restoreStartedAt` yazılır. Açılışta bu alan doluysa özgün klasörde aynı dosya numarası aranır; bulunursa `restoredAsCopy` olur. Yeni ad yine **kaydedilmez** ([restore-records.md](restore-records.md), bölüm 4.1).

### 6.2 Özetlerin tamamlanması

`HistoryStore` açılışta yarım kalan oturumları `interrupted` olarak kapatır, sonucu bilinmeyen öğeleri `unknown` yapar. `record()` ise yalnız çalışan oturumu günceller; kapanmış oturumda `notRunning` hatası verir. Bu yüzden `record()` gevşetilmez, ayrı bir metot eklenir:

```swift
/// Geri alma kayıtlarından öğrenilen sonuçları kapanmış oturumlara işler.
/// Aynı girdiyle yeniden çağrılabilir: değişecek bir şey yoksa dosyaya yazmaz.
func recover(_ outcomes: [RecoveredOutcome]) throws -> HistoryRecovery

struct RecoveredOutcome: Hashable, Sendable {
    enum Result { case moved, notMoved }
    let runID: HistoryRun.ID
    let itemID: HistoryItem.ID
    let result: Result
}

struct HistoryRecovery: Hashable, Sendable {
    let completed: Int    // unknown iken kesinleşen
    let unchanged: Int    // zaten kesin ve aynı
    let conflicting: Int  // zaten kesin ama farklı; dokunulmadı
    let missing: Int      // oturum veya öğe geçmişte yok
}
```

| Kural | Neden |
| --- | --- |
| Yalnız `unknown` öğeler değişir | Kesinleşmiş bir sonuç sonradan ezilmez |
| Oturumun durumu, bitiş saati ve boş alan değişimi değişmez | Ölçülmemiş bir değer uydurulmaz; `interrupted` oturum `completed` yapılmaz |
| `completed` ve `stopped` oturumlar da kapsanır | Oturum bitmiş ama tek bir özet güncellemesi başarısız olmuş olabilir |
| Çalışan oturuma dokunmaz | Onu `record()` günceller |
| Olmayan oturum veya öğe **oluşturulmaz** | Silinmiş geçmiş geri gelmez |
| Bütün sonuçlar tek yazmada işlenir | Yarım kurtarma kalmaz |
| Taşındığı hiç görülmemiş `accessDenied` ve `volumeOffline` kayıtlar gönderilmez | "Bakamadım" bir sonuç değildir; özet `unknown` kalır |

- **Sıra:** Önce özet güvenli yazılır, sonra gereksiz kalan kayıt silinir. Arada çökerse kurtarma bir kez daha çalışır ve aynı sonuca varır.
- **"Taşınmadı"** mevcut `skipped` türünün `notMoved` koduyla saklanır. Yeni bir tür eklenmez; önceki sürüm onu tanımadığı için dosyayı bozuk sayardı.
- **Özeti olmayan kayıt:** Özet dosyası bozulup kenara alındıysa geri alma kaydı yine geçerlidir. Arayüz bunları "Özeti bulunamayan işlemler" altında gösterir.
- **Saklama süresi:** `HistoryStore` bugün açılışta süresi dolan özetleri siliyor. Açık kaydı olan oturumların korunması için önce geri alma deposu açılır ve `protectedRuns` ona verilir. Depo açılamıyorsa hangi oturumların korunacağı bilinemez; o açılışta **hiçbir özet süreyle silinmez**.

Kurtarma ikinci kez çalışırsa aynı sonucu verir. Kurtarma sırasında çökme de güvenlidir.

### 6.3 Uygulanan hali

- `CleanupJournal`, 5. bölümdeki akışı `CleanupSession` için yürütür. Gerçek temizlik onsuz başlatılmamalıdır; yalnız taşıdığını hemen geri alan `--trash-probe` onu kullanmaz.
- `RestoreReconciler` açık kayıtları disklerle karşılaştırır, `HistoryStore.settle()` sonucu tek seferde işler. Geri alma veya o kaydın temizliği sürerken kayda dokunmaz.
- Çöp Sepeti'nin yeri bilinmiyorsa kullanıcının gerçek ana klasöründen veya diskin `.Trashes` klasöründen bulunur. Tahmin edilen yer yoksa sonuç "boş" değil `accessDenied` olur.
- Kaydı olan bir öğe yalnız kaydıyla birlikte geri alınır (`RestoreSession(records:store:)`). Kayıt güncellenemezse `recordUnavailable` döner ve öğe Çöp Sepeti'nde kalır.
- Çökmeden sonra bulunan öğenin parmak izi o anda alınır. Çökme ile açılış arasında Çöp Sepeti'nde yapılan bir değişiklik bu yüzden fark edilmez.
- Oturumun bittiği yazılamazsa sonraki denetimde yeniden denenir; oturum o arada "sürüyor" sayılıp geçmişi silmeyi engellemez.
- **Henüz yok:** yer imleri. İzin değişikliği gerektirdiği için 4. PR'dadır; o zamana kadar klasör ve Çöp Sepeti erişimi her açılışta yeniden gerekebilir.

## 7. Kalıcı klasör erişimi

### 7.1 Kapsam

- Yalnız taşınan öğenin **özgün klasörü** için, taşıma anında yer imi alınır. Kullanıcının seçtiği kök klasör için alınmaz.
- Taramada seçilen klasörleri sonraki açılışta hatırlamak ayrı bir özelliktir; bu belgenin kapsamında değildir.
- Yer imi yalnız denetim veya geri alma sürerken açılır, sonra hemen kapatılır.
- Kayıt kapanınca (`restored`, `notInTrash` …) yer imleri kayıttan silinir; artık gerekmez.

### 7.2 Çözme sırası

1. Kaydın diski bağlı mı? `MountedVolume.holding` UUID ile arar. Değilse `volumeOffline`; yer imi hiç çözülmez.
2. Yer imi `withSecurityScope`, `withoutUI` ve `withoutMounting` ile çözülür. macOS'un pencere açmasına veya disk bağlamasına izin verilmez.
3. Erişim başlatılır. Reddedilirse `accessDenied`.
4. Ulaşılan yerin disk UUID'si doğrulanır. Farklıysa bakılan yer yok sayılır ve kayıt `volumeOffline` olur.
5. Klasör, kayıttaki kimliğiyle doğrulanır:
   - Dosya numarası aynıysa kabul edilir. Yeri değiştiyse yeni yeri kullanıcıya gösterilir.
   - Özgün yolda başka bir klasör varsa `folderReplaced`: **kendiliğinden kabul edilmez** (7.6).
   - İkisi de değilse `folderMissing`.
6. Öğe her zaman disk UUID'si **ve** dosya numarasıyla doğrulanır. Yol eşleşmesi yetmez.

### 7.3 Yenileme

`stale = true` tek başına yenileme nedeni değildir: ölçümde yanlış dosyaya ve yanlış diske çözülen yer imleri de böyle döndü. Hemen yenilemek yanlış hedefi kalıcı yapardı. Yer imi ancak 7.2'deki bütün adımlar geçtikten sonra yenilenir. Yeniden oluşturulmuş klasör için kullanıcı onayı da gerekir. Yenilenemezse eskisi korunur.

### 7.4 Erişim kaybı

| Durum | Kayıt | Kullanıcıya sunulan |
| --- | --- | --- |
| Disk bağlı değil | `volumeOffline` | "Disk bağlantısı bekleniyor" |
| Yer imi yok, çözülemiyor veya reddediliyor | `accessDenied` | "Klasörü yeniden seç" veya Finder'da "Geri Koy" önerisi |
| Çöp Sepeti okunamıyor | `accessDenied` | Finder'da "Geri Koy" önerisi |
| Özgün klasör silinmiş | Değişmez | Geri alma yok; klasör yeniden oluşturulmaz |
| Özgün klasör yeniden oluşturulmuş | Değişmez | Onayla geri alma (7.6) |

**Klasörü yeniden seçme:** Sistem klasör seçicisi özgün klasörde açılır. Seçilen klasör 7.2'deki 4. ve 5. adımdan geçerse yeni yer imi kaydedilir. Özgün yoldaki yeniden oluşturulmuş klasör seçildiyse 7.6'daki onay ayrıca istenir. Hiçbirine uymuyorsa "Bu, özgün klasör değil" denir ve hiçbir şey değişmez.

### 7.5 Çöp Sepeti'ne erişim

`~/.Trash` listelenemediği için "Çöp Sepeti'nin tamamı arandı" denemez. Bu yüzden başlangıç diskinde `notInTrash` sonucuna yalnız erişim gerçekten varsa ulaşılır. `--trash-probe` sonucuna göre:

| Sonuç | Geri alma |
| --- | --- |
| A. Taşınan öğeye erişim var ve yer imiyle yeniden açılışta sürüyor | Her denetimde erişim ve kimlik doğrulanırsa Arın sunar |
| B. Erişim yalnız aynı oturumda var | Oturum içinde, doğrulanırsa Arın; yeniden açılıştan sonra Finder'da "Geri Koy" önerisi |
| C. Hiç erişim yok | Yalnız Finder'da "Geri Koy" önerisi |

Depo, kayıt düzeni ve yazma akışı üç durumda da aynıdır. B ve C'de Tam Disk Erişimi **istenmez**.

**Garanti yok.** Öğe Çöp Sepeti'nden silinebilir, Finder'ın geri koyma bilgisi eksik olabilir veya özgün klasör kalmamış olabilir. Arın Finder'daki "Geri Koy"un çalışacağını denetleyemez. Metinler "geri alabilirsin" değil, "Finder'da Geri Koy'u deneyebilirsin" der. Taşımadan önceki onay da geri almayı koşulsuz vaat etmez.

### 7.6 Yeniden oluşturulmuş klasör

Önbellek klasörlerini uygulamalar sık sık yeniden oluşturur. Yeni klasör aynı yolda olsa da öğenin alındığı klasör değildir. Geri almak için üç koşulun hepsi gerekir:

1. **Disk doğrulaması:** Yeni klasör, kayıttaki UUID'yi taşıyan disktedir ve sembolik bağlantı değildir.
2. **Kullanıcı onayı:** "Özgün klasör sonradan yeniden oluşturulmuş. Öğe bu klasöre geri alınsın mı?" Varsayılan yanıt "Vazgeç"tir. Onay, gösterilen klasörün kimliğine (UUID ve dosya numarası) bağlıdır ve yalnız o geri alma için geçerlidir. Saklanmaz, "Tümüne uygula" ile başka klasörlere taşınmaz.
3. **İşlem öncesi yeniden doğrulama:** Taşımadan hemen önce klasörün kimliği onaylananla karşılaştırılır. Değiştiyse onay düşer ve öğe Çöp Sepeti'nde kalır.

### 7.7 Karar beklendikten sonra

Çakışma veya klasör onayı penceresi dakikalarca açık kalabilir. Beklemeden önceki denetim artık bir şey kanıtlamaz. Kullanıcının yanıtından sonra sıra şöyledir:

1. `restoreStartedAt` güvenli yazılır (bölüm 6.1). Yazılamazsa geri alma başlamaz.
2. Kaynak öğe: Çöp Sepeti'ndeki yolda hâlâ aynı disk UUID'si, dosya numarası ve taşımadan sonraki parmak izi.
3. Disk: Hem kaynağın hem hedefin UUID'si yeniden sorulur.
4. Hedef klasör: Beklemeden önce doğrulanan veya onaylanan klasörün aynısı.
5. `RENAME_EXCL` ile, üzerine yazmadan taşınır.

Biri tutmazsa taşıma yapılmaz. Yol bulunamadığında önce disk sorulur: disk gittiyse "Çöp Sepeti'nde yok" denmez. "Tümüne uygula" yalnız çakışma sorusunu atlar, bu denetimleri atlamaz.

Oturum içi geri alma 2.–5. adımları **her denemeden önce** uygular; ilk deneme de buna dahildir:

- `TrashRecord.folder`, özgün klasörün taşımadan önce alınan yeri ve kimliğidir. Alınamazsa öğe taşınmaz.
- Klasörü `FolderAuthorizer` karşılaştırır. Yeniden oluşturulmuş klasör `confirmFolder` ile öğe başına sorulur; yanıt verecek bir arayüz yoksa yanıt "hayır"dır.
- Taşıma, doğrulanan klasör açık tutularak onun içine yapılır. Yolun bir parçası bu arada bağlantıya dönüşse de öğe başka yere gitmez.
- Aygıt numarası karşılaştırılmaz: aynı disk yeniden takılınca değişir. Disk UUID'siyle, öğe dosya numarasıyla tanınır; Çöp Sepeti'ndeki parmak izi de aygıt numarası içermez.
- Parmak izi farklıysa `modified`, hiç alınamamışsa `fingerprintUnavailable` döner ve öğe Çöp Sepeti'nde kalır.

1. adım ve kalıcı kayıtlardan (`RestoreTicket`) geri alma, bağlama PR'ındadır.

`RestoreSession` bu motorun üzerinde ilerlemeyi, soruları ve durdurmayı yönetir:

- Sorular olay olarak gelir, yanıt oturuma verilir. Yanıt gelene kadar başka öğe taşınmaz; süre sınırı yoktur.
- "Durdur", taşınmakta olan öğeyi tamamlar. Yanıt bekleyen öğe ve sıradakiler `cancelled` olarak Çöp Sepeti'nde kalır; sonradan gelen yanıt kabul edilmez.
- Oturum pencereye bağlı değildir; uygulama boyunca yaşayan bir sahibi olmalıdır. Son sahibi bırakınca durur.
- Tek öğeyi yeniden denemek yeni bir oturumdur: bütün denetimler baştan yapılır, "Tümüne uygula" taşınmaz.

## 8. Harici diskler

- Kayıt ve anahtar her zaman başlangıç diskindedir. Harici diske Arın dosyası yazılmaz.
- Taşıma sırasında disk çıkarılırsa o öğe `failed` olur veya `pending` kalır; aynı diskteki sonraki öğeler disk denetiminde atlanır, başka disktekiler sürer. Bir geri alma kaydı yazılamazsa oturum bütünüyle durur (bölüm 5.2).
- Disk dönünce `VolumeEvents` olayıyla kayıtlar bir kez yeniden denetlenir. Zamanlayıcı yoktur.
- Aynı adlı başka disk, UUID'si okunamayan disk ve aynı UUID'li iki disk kabul edilmez; kayıt değişmeden bekler.
- `volumeOffline` kayıtlar süreyle kapanmaz.

## 9. Bozuk kayıt, kayıp anahtar, erişim reddi

Başlıktaki `keyID` sayesinde nedenler ayrılır:

| Durum | Nasıl anlaşılır | Davranış |
| --- | --- | --- |
| Tek kayıt bozuk | `keyID` aynı, açılmıyor | `damaged/` içine alınır, silinmez; diğer kayıtlar ve temizlik çalışır |
| Kayıt başka anahtarla yazılmış | `keyID` farklı | Yerinde bırakılır, "açılamıyor" sayılır |
| Anahtar yok, kayıt var | Keychain "bulunamadı" diyor | Depo kilitlenir, taşıma yapılmaz; kullanıcıya sorulur |
| Keychain kilitli veya erişim reddedildi | Keychain hata kodu | Depo kilitlenir, "Yeniden dene"; anahtar kayıp **sayılmaz**, sıfırlama önerilmez |
| Anahtar yok, kayıt da yok | | Olağan ilk kullanım |
| Klasör okunamıyor, disk dolu | Yazma `notSaved` | Taşıma yapılmaz, var olan kayıtlara dokunulmaz |
| Yazmanın kalıcı olduğu bilinmiyor | Yazma `uncertain` | Yeni taşımalar durur (bölüm 4.2) |
| Kayıt daha yeni sürümden | Biçim sürümü | Dokunulmaz, "Arın'ı güncelle" |

**Anahtar gerçekten kayıpsa** kayıtlar bir daha açılamaz. Kullanıcı "Geri alma kayıtlarını sıfırla" demeden hiçbir şey silinmez ve temizlik yapılmaz. Onay penceresi şunu söyler: öğelere dokunulmaz, Arın'dan geri alınamazlar, hâlâ Çöp Sepeti'ndelerse Finder'da "Geri Koy" denenebilir. Bu, güvenlik denetimini geçmek değildir: sonraki taşımalar yeni anahtarla aynı kurallara uyar.

Başka bir Mac'e geçişte anahtar taşınmaz; bu durum da "anahtar yok, kayıt var" olarak görülür.

## 10. Geçmişi silme

Temizlik veya geri alma sürerken başlatılamaz. Sırası çökmeye dayanıklıdır:

1. İki depo da yeni yazmaya kapatılır; sırada bekleyen yazmalar biter veya reddedilir.
2. `deleting` işareti güvenli yazılır. Yazılamazsa silme başlamaz ve hiçbir şey değişmez. Bundan sonra yarım kalırsa açılışta kaldığı yerden sürer.
3. **Bellekteki özetler, ölçümler ve kayıtlar boşaltılır**, dosyalardan önce.
4. **Anahtar** Keychain'den silinir. Kayıtların diskte veya yedekte kalan kopyaları da bu andan sonra açılamaz.
5. `.ticket` dosyaları, `damaged/` ve geçici dosyalar silinir. Yer imleri kayıtların içinde olduğu için onlarla gider.
6. Özetler ve kenara alınmış bozuk özet dosyaları silinir.
7. Klasör kalıcılaştırılır, işaret kaldırılır, `Restore/` klasörünün yedekleme ayarı doğrulanır. Depolar yeniden açılır.

### 10.1 Silinen geçmişin geri gelmemesi

`main`'deki `deleteAll()` belleği dosyalardan **sonra** boşaltıyor. Özet silindikten sonra başka bir dosya silinemezse bellekte eski geçmiş kalıyor ve dakikalık boş alan ölçümü onu diske geri yazıyor (bölüm 2'de ölçüldü). Kurallar:

- **Dönem numarası:** Her silme yeni bir dönem başlatır. Oturum, ölçüm ve kurtarma başladıkları dönemin numarasını taşır; eski dönemden gelen yazma `HistoryError.deleted` ile reddedilir.
- **Bekleyen ölçüm:** Silme sırasında gelen ölçüm sıraya alınmaz, atılır. Silmeden sonraki ilk ölçüm günün yeni ilk ölçümü olur; eskisi geri konmaz.
- **Yarım silme:** `deleting` işareti durdukça iki depo da yazmaz. Açılışta önce işarete bakılır; varsa eski özet belleğe hiç okunmadan silme bitirilir.
- **Kurtarma:** `recover()` olmayan oturumu oluşturmaz, silme bitmeden de çalışmaz.
- **İkinci kopya:** Kilit özetleri de kapsadığı için eski geçmişi bellekte tutan ikinci bir Arın onu geri yazamaz.

### 10.2 Sınırlar

- **Anahtar silinemezse** dosyalar yine silinir, işaret kalır ve sonraki açılışta yeniden denenir. Kullanıcıya "Kayıtlar silindi, anahtar kaldırılamadı" denir; tam başarı gösterilmez.
- **Yalnız Arın'ın dosyaları silinir:** adı kayıt biçimine uyanlar. Klasördeki tanınmayan dosyaya dokunulmaz. Çöp Sepeti'ne dokunulmaz.
- **Bağlı olmayan disklerin** kayıtları da silinir.
- **Sınır:** SSD'de silinen verinin fiziksel olarak yok olduğu garanti edilemez. Anahtarın ayrıca silinmesinin nedeni budur.
- Yeni anahtar hemen değil, sonraki ilk temizlikte üretilir.

## 11. 90 gün kuralı

Kapalıdır: `RestoreRetention.unverifiedDays` `nil` kalır. Depo bu değeri değiştirmez, ayar olarak sunmaz ve bir test `nil` olduğunu denetler. Etkinleştirme, `--trash-probe` kalıcı bir erişim sorunu gösterirse ve ekip onaylarsa ayrı bir PR'da yapılır; o zaman da yalnız doğrulanmış başlangıç diskinde geçerli olur.

Kapanmış kayıtların 30 gün sonra silinmesi bundan bağımsızdır ve sürer. Açık kayıtlar yaşına bakılmaksızın korunur.

## 12. Ekip kararları

| No | Konu | Karar |
| --- | --- | --- |
| 1 | Keychain | Yayın sürümünde veri korumalı Keychain. Geliştirmede sahte anahtar sağlayıcısı. Türler arasında otomatik geçiş yok |
| 2 | Dosya düzeni | Her geri alma kaydı ayrı şifreli dosyada (geçmiş mimarisinin 4. bölümünü değiştirir) |
| 3 | Kayıp anahtar | Gerçek taşıma engellenir. Tarama, disk haritası ve prova çalışır |
| 4 | Yeniden oluşturulmuş klasör | Kendiliğinden kabul edilmez. Disk doğrulaması, kullanıcı onayı ve işlem öncesi yeniden doğrulama gerekir (7.6) |
| 5 | Özet hatası | İlk oturum özeti oluşturulamazsa taşıma başlamaz. Oluşturulduysa ve geri alma kaydı güvenle yazıldıysa sonraki özet hatalarında uyarıyla sürer |
| 6 | Yedekleme | Geri alma kayıtları yedekleme dışında. Ayarın korunduğu dosya işlemlerinden sonra doğrulanır |

**Ortak modelde değişecekler:**

| Tip | Değişiklik |
| --- | --- |
| `RestoreTicket` | `folderIdentity`, `restoreStartedAt`; kapanışta yer imleri silinir |
| `RestoreEvidence.Original` | `folderReplaced` |
| `RestoreOffer` | Klasör onayı gerektiren durum |
| `CleanupSkipReason` | `restoreRecordUnavailable` |
| `HistoryStore` | `recover()`, dönem numarası, `protectedRuns`, güvenli yazma |
| `HistoryError` | `deleted` |

Geri alma kayıtları henüz hiçbir yere yazılmadığı için veri geçişi gerekmez. `summary.json` biçimi değişmez.

**İzin değişiklikleri**, kodla birlikte ayrıca onaya sunulacak: `bookmarks.app-scope` (gerekli olduğu ölçülürse) ve Keychain grubu. Ağ ve Tam Disk Erişimi yok.

## 13. Arayüzün göstereceği durumlar

| Depo durumu | Temizlik | Önerilen metin |
| --- | --- | --- |
| `ready` | Açık | |
| `ready`, bozuk kayıt var | Açık | "3 geri alma kaydı okunamadı. Öğeler Çöp Sepeti'nde olabilir." |
| `keyUnavailable` | Kapalı | "Anahtar Zinciri'ne erişilemiyor. Yeniden dene." |
| `keyMissing` | Kapalı | "Geri alma kayıtlarının anahtarı bulunamadı." + "Kayıtları sıfırla" |
| `inUse` | Kapalı | "Arın zaten açık." |
| `newerVersion` | Kapalı | "Kayıtlar daha yeni bir Arın sürümünden. Arın'ı güncelle." |
| `writeUncertain` | Kapalı | "Geri alma kaydının yazıldığı doğrulanamadı. Yeniden dene." |
| `storageFailed` | Kapalı | "Geri alma kaydı yazılamıyor. Boş alanı denetle." |
| `deletionIncomplete` | Kapalı | "Geçmiş tam silinemedi. Yeniden dene." |

Oturum sürerken: "Temizlik sürüyor, ama geçmiş özeti güncellenemedi. Sonra tamamlanacak." Geri almada: "Özgün klasör sonradan yeniden oluşturulmuş. Öğe bu klasöre geri alınsın mı?"

"Kapalı" yalnız gerçek taşıma içindir. Tarama, disk haritası ve prova her durumda çalışır. Hiçbir durumda "yine de devam et" sunulmaz.

## 14. Test senaryoları

[restore-records.md](restore-records.md) listesinin devamı. **D:** sahte anahtar, sahte yer imi, sahte Çöp Sepeti ve geçici klasörle otomatik. **H:** test hesabında elle.

| No | Durum | Beklenen | Nerede |
| --- | --- | --- | --- |
| G48 | Yazma, dört adımın her birinde kesiliyor | Eski kayıt sağlam veya yeni kayıt tam; yarım kayıt okunmaz | D |
| G49 | Kayıt yazıldıktan sonra, taşımadan önce disk veya öğe değişti | Taşınmaz, kayıt silinir, diğer öğeler sürer | D |
| G50 | Taşındı, `inTrash` yazılamadı | Oturum durur; açılışta tamamlanır | D |
| G51 | Taşıma hata döndürdü ama öğe yerinde değil | Kayıt `pending` kalır, silinmez | D |
| G52 | Yer imi eski yoldaki başka dosyaya veya klasöre çözülüyor | Öğe kabul edilmez, yer imi yenilenmez | D |
| G53 | Yer imi aynı adlı başka diske çözülüyor | `volumeOffline`, kayıt ve yer imi değişmez | D, H |
| G54 | Klasörün adı Finder'da değişti | Dosya numarasıyla doğrulanır, yer imi yenilenir | D, H |
| G55 | Klasör yeniden seçildi: doğru / yanlış klasör | Yenilenir / hiçbir şey değişmez | D, H |
| G56 | "İkisini de sakla" sonrası, sonuç yazılmadan çökme | `restoredAsCopy`; yeni ad kayıtta yok | D |
| G57 | Tek kayıt bozuk | Kenara alınır, diğerleri açılır, temizlik sürer | D |
| G58 | İki kayıt dosyasının adları değiştirildi | İkisi de açılmaz, yanlış öğe geri alınmaz | D |
| G59 | Kayıt var, anahtar yok | Taşıma yok, yeni anahtar üretilmez, dosyalar aynen durur | D |
| G60 | Keychain reddediyor, sonra izin veriyor | Önce kilitli, sonra kayıtlar aynen açılır | D, H |
| G61 | Kayıtlar sıfırlandı | Yalnız kayıtlar gider; Çöp Sepeti'ne dokunulmaz; yeni anahtar farklı | D |
| G62 | Geçmiş silme, her adımda kesiliyor | Açılışta tamamlanır; anahtar, kayıt, yer imi kalmaz | D |
| G63 | Geçmiş silinirken anahtar silinemiyor | Dosyalar silinir, eksik kaldığı bildirilir, yeniden denenir | D |
| G64 | Depo klasöründe tanınmayan dosya var | Okunmaz ve silinmez | D |
| G65 | İkinci Arın açıldı | Yazamaz, taşıyamaz; ilki etkilenmez | D |
| G66 | Kapanan kayıt | Yer imleri kayıttan silinir | D |
| G67 | Dosyalarda, günlükte ve hata metinlerinde test yolu aranıyor | Bulunmaz | D |
| G68 | Taşıma sırasında harici disk çıkarıldı | O diskteki öğeler atlanır, diğer disktekiler sürer | D, H |
| G69 | `unverifiedDays` | `nil`; yıllarca bekleyen kayıt açık kalır | D |
| G70 | Paket güncellendi veya yeniden imzalandı | Anahtar ve yer imleri çalışır | H |

İnceleme sonrası eklenenler. **#8:** oturum içi geri almada otomatik test edildi; kalıcı depoda D olarak yinelenecek.

| No | Durum | Beklenen | Nerede |
| --- | --- | --- | --- |
| G71 | `recover()` aynı sonuçlarla iki kez çağrıldı | İkincisi hiçbir şeyi değiştirmez, dosyaya yazmaz | D |
| G72 | Özet tamamlandı, kayıt silinmeden uygulama kapandı | Sonraki açılışta aynı sonuç; çift öğe veya çift boyut yok | D |
| G73 | Oturum bitmiş, tek öğenin özeti yazılamamış | `unknown` öğe tamamlanır; oturumun durumu, saati ve boş alan değişimi değişmez | D |
| G74 | Özet kesin, kayıt farklı sonuç gösteriyor | Özete dokunulmaz, `conflicting` olarak sayılır | D |
| G75 | Kaydın oturumu geçmişte yok | Oturum oluşturulmaz; açık kayıt "Özeti bulunamayan işlemler"de görünür | D |
| G76 | Çalışan oturum varken `recover()` | O oturum değişmez | D |
| G77 | Açık kaydı olan oturum 90 günden eski, depo açılamıyor | O açılışta hiçbir özet süreyle silinmez | D |
| G78 | `pending` için `rename` başarılı, klasör kalıcılaştırılamadı | Öğe taşınmaz, kayıt silinmez, `writeUncertain`; kalan öğeler atlanır | D |
| G79 | Aynı hata `inTrash` yazılırken | Yeni taşıma yok; diskte eski kayıt da yeni kayıt da kalsa açılışta aynı sonuç | D |
| G80 | Belirsiz yazma yeniden deneniyor | Kayıt baştan yazılır; yalnız dört adım da başarılıysa taşıma açılır | D |
| G81 | `pending` yazıldıktan sonra alt klasörde dosya eklendi, silindi veya değişti | `modified`, taşınmaz, kayıt silinir, diğer öğeler sürer | D |
| G82 | Aynı anda alt klasördeki dosya aynı boyutla yeniden yazıldı, değişiklik tarihi geri alındı | Durum değişikliği zamanıyla yakalanır, taşınmaz | D |
| G83 | `pending` yazıldıktan sonra sahip uygulama açıldı | `ownerAppRunning`, taşınmaz | D |
| G84 | Çakışma kararı beklenirken Çöp Sepeti'ndeki öğe değiştirildi veya silindi | Taşınmaz: `identityChanged` / `modified` / `notInTrash` | #8, D |
| G85 | Karar beklenirken disk değişti veya çıkarıldı | Taşınmaz: `volumeIdentityChanged` / `volumeIdentityUnavailable`; "Çöp Sepeti'nde yok" denmez | #8, D, H |
| G86 | Karar beklenirken hedef klasör değiştirildi veya silindi | Taşınmaz: `originalFolderChanged` / `originalFolderMissing`; yeni klasöre bir şey yazılmaz | #8, D |
| G87 | "Tümüne uygula" sonrası disk değişti | Kalan öğelerin hepsi yeniden denetlenir, taşınmaz | #8, D |
| G88 | Özgün klasör yeniden oluşturulmuş, onay yok | Taşınmaz, yer imi yenilenmez, kayıt açık kalır | D |
| G89 | Onay verildi / onaydan sonra klasör yine değişti | Geri alınır / onay düşer, taşınmaz | D, H |
| G90 | Yeniden oluşturulmuş klasör başka diskte veya sembolik bağlantı | Onay hiç sorulmaz, geri alma yok | D |
| G91 | İlk oturum özeti yazılamadı | Hiçbir öğe taşınmaz, geri alma kaydı oluşmaz | D |
| G92 | İlk özet yazıldı, sonraki güncelleme başarısız | Uyarıyla sürer; özet sonra `recover()` ile tamamlanır | D |
| G93 | Geçmiş silme, özet silindikten sonra hata verdi, ardından ölçüm geldi | Silinen geçmiş ne bellekte ne diskte geri gelir | D |
| G94 | Ölçüm veya oturum yazması sırada beklerken geçmiş silindi | Eski dönemden gelen yazma reddedilir; uygulama yeniden açılınca da geçmiş boş | D |
| G95 | Yarım kalan silmeden sonra uygulama açıldı | Eski özet okunmadan silme biter, sonra yazma açılır | D |
| G96 | Kayıt yazıldı, değiştirildi, silindi; klasör yeniden oluşturuldu | Yedekleme dışı ayarı her adımdan sonra yerinde | D |
| G97 | Veri korumalı Keychain'e erişilemiyor | Dosya tabanlı olana geçilmez, yeni anahtar üretilmez | D, H |
| G98 | Anahtar kayıp | Tarama, disk haritası ve prova çalışır; gerçek taşıma başlamaz | D |
| G99 | Çöp Sepeti'ne erişim veya öğenin kimliği doğrulanamıyor | "Geri al" sunulmaz; Finder yalnız öneri olarak gösterilir, metin garanti vermez | D |

## 15. Önerilen PR'lar

1. **Şifreli depo:** dosya düzeni, güvenli ve belirsiz yazma, bozuk kayıt, yedekleme ayarı, kayıtların ve özetlerin birlikte silinmesi (10.1'deki düzeltme dahil). Sahte anahtarla; Keychain ve yeni izin yok.
2. **Erişim ve kurtarma:** yer imi doğrulama ve yenileme, açılışta uzlaştırma, `recover()`, `protectedRuns`. Sahte yer imi çözücüyle.
3. **Oturuma bağlama:** ilk özet koşulu, `willMove` ve `didMove`, son doğrulama, `folderIdentity` ve klasör onayı. #8 birleştikten sonra.
4. **Keychain ve izinler:** gerçek anahtar sağlayıcısı, imza yetkileri. Ayrı onaydan ve test hesabı sonuçlarından sonra.
5. **Arayüz:** depo durumları, "Klasörü yeniden seç", klasör onayı, "Kayıtları sıfırla" (SwiftUI ekibi).

Gerçek taşıma, 1–4 tamamlanıp test hesabında doğrulanmadan yayımlanan sürümde açılmaz.

## Geri Alma Merkezi

- `RestoreModel` listeyi `RestoreReconciler.listings()` ile alır ve geri almayı `RestoreSession` ile yürütür. Uygulama açık olduğu sürece yaşar; pencere kapansa da işlem sürer ve menü çubuğunda görünür.
- Denetim uygulama açılırken, pencere açılınca, disk veya kayıtlar değişince ve bir öğe yeniden denenmeden önce çalışır.
- **Gerçek geri alma tek bir anahtarla kapalıdır:** `RestoreModel.movesRealItems`. Test hesabındaki doğrulamalar bitmeden açılmaz.
- Motorun her sonucu `RestorePresentation.swift` içinde ayrı bir metne sahiptir; yeni bir sonuç metin yazılmadan derlenmez.
- Ad çakışmasında iki öğe de Finder ve Quick Look ile incelenebilir. Her açılıştan önce öğe ve diski yeniden doğrulanır (`ItemAccess`); karar verilince erişim kapanır.
- Klasör yeniden seçildiğinde yalnız özgün klasör kabul edilir. Yeniden oluşturulmuş klasör her öğe için ayrıca sorulur.
- İşlem sürerken çıkılırsa kullanıcıya sorulur. "Durdur ve çık", taşınmakta olan öğe ve kaydı tamamlanana kadar bekler.
