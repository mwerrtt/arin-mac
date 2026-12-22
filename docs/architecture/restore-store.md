# Arın | Şifreli geri alma deposu ve kalıcı klasör izinleri

**Durum** · Taslak, ekip incelemesi bekliyor · Kod içermez · [Geçmiş mimarisinin](cleanup-history.md) 3.2, 5 ve 6. bölümlerini ve [geri alma kayıtlarını](restore-records.md) tamamlar

Bu belge, geri alma kayıtlarının diske nasıl yazılacağını ve uygulama kapandıktan sonra klasörlere yeniden nasıl erişileceğini tanımlar. Kayıt modeli, disk doğrulaması ve karar kuralları `main`'de hazır; burada onları saran depo anlatılır.

## 1. Özet

- **Kayıt başına bir şifreli dosya.** Anahtar Keychain'de durur. Bir dosya bozulursa yalnız o kayıt kaybedilir.
- **Kayıt yazılmadan taşıma yok.** Kayıt kalıcı olarak diske indikten sonra disk ve öğe bir kez daha doğrulanır, sonra taşınır.
- **Yer imi yalnız erişim içindir, kimlik değildir.** Nereye çözülürse çözülsün, disk UUID'si ve dosya numarası doğrulanmadan kullanılmaz ve yenilenmez.
- **Belirsizlikte kayıt korunur.** "Bakamadım" hiçbir zaman "yok" sayılmaz. Hiçbir hata kalıcı silmeye, üzerine yazmaya veya denetimin atlanmasına yol açmaz.
- **90 gün kuralı kapalı kalır.**

Karar bekleyen konular [bölüm 12](#12-karar-bekleyen-konular)'de.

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

**Öneri:** Yayımlanan sürüm veri korumalı Keychain'i kullanır. Bunun için Developer ID kimliği, Keychain grubu yetkisi ve provisioning profili gerekir. Derleme yapılan Mac'te şu an geçerli bir imza kimliği yok.

Uygulama çalışırken bir Keychain'den diğerine **kendiliğinden geçmez**. Geçseydi anahtar "kaybolmuş" görünür ve eski kayıtlar açılamazdı. Hangisinin kullanılacağı derlemede bellidir.

### 3.2 Anahtar

| Konu | Karar |
| --- | --- |
| Tür | 256 bit rastgele `SymmetricKey`, genel parola öğesi olarak |
| Numara | Her anahtarın rastgele bir `keyID`'si vardır; Keychain öğesinin hesap alanında ve her kayıt dosyasında yer alır |
| Erişilebilirlik | `WhenUnlockedThisDeviceOnly`: ekran kilitliyken okunmaz, başka Mac'e taşınmaz |
| iCloud | Eşitlenmez |
| Oluşturma | Yalnız ilk temizlikte ve yalnız **hiç kayıt yokken**. Kayıt var ama anahtar yoksa yeni anahtar üretilmez |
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
├── summary.json              özetler, yol yok (mevcut)
└── Restore/                  0700, yedeklemeye alınmaz
    ├── lock                  tek yazar kilidi
    ├── <kayıt kimliği>.ticket
    ├── damaged/              açılamayan kayıtlar
    └── deleting              yalnız silme sürerken bulunur
```

Her `.ticket` dosyası:

| Bölüm | İçerik |
| --- | --- |
| Başlık (açık) | Biçim imzası, biçim sürümü, `keyID` |
| Gövde (şifreli) | `AES.GCM` ile şifrelenmiş `RestoreTicket` JSON'u; her yazmada yeni rastgele nonce |
| Doğrulanan ek veri | Başlığın tamamı ve dosya adındaki kayıt kimliği |

- **Neden tek dosya değil:** Geçmiş mimarisi depo başına bir dosya öngörüyordu. Tek dosyada bir bit bozulsa AES-GCM bütün geri alma kayıtlarını açılamaz kılardı. Kayıtlar birbirinden bağımsız olduğu için dosyalar arası tutarlılık gerekmez.
- **Yer imi:** Kaydın içinde durur; Keychain'e, ayarlara veya özetlere yazılmaz.
- **Yedekleme:** Klasör Time Machine dışında bırakılır. Eski kayıtlar geri yüklendiğinde işe yaramaz, silinen geçmiş de yedekte kalmaz.
- **Tek yazar:** `flock` ile kilitlenir. İkinci bir Arın açılırsa depoyu değiştiremez, temizlik ve geri alma yapamaz; "Arın zaten açık" denir.
- **Sürüm:** Daha yeni bir Arın'ın yazdığı kayda dokunulmaz.

### 4.1 Güvenli yazma

1. Aynı klasörde yeni bir geçici dosya açılır (`O_EXCL`, izin `0600`).
2. Şifreli veri yazılır ve `F_FULLFSYNC` ile diskin kalıcı alanına indirilir. `fsync` yetmez; veriyi diskin ön belleğinde bırakabilir.
3. `rename` ile yerine konur.
4. Klasör de aynı şekilde kalıcılaştırılır.

Bir adım başarısızsa eski kayıt olduğu gibi kalır ve yazma başarısız sayılır. Yarım kalmış geçici dosyalar açılışta silinir; hiçbir zaman kayıt olarak okunmaz.

## 5. Taşıma akışı

Her öğe için sırayla:

| Adım | İşlem | Başarısızsa |
| --- | --- | --- |
| 1 | `CleanupValidator` tam denetimi: kimlik, kurallar, içerik, disk UUID'si | Öğe atlanır |
| 2 | Özgün klasörün yer imi alınır | Kayıt yer imsiz yazılır; geri alma için klasör yeniden seçilir |
| 3 | `pending` kaydı güvenli yazılır | **Taşınmaz**, `restoreRecordUnavailable` |
| 4 | Disk UUID'si, dosya numarası, değişiklik ve durum zamanı yeniden doğrulanır | Kayıt silinir, öğe atlanır |
| 5 | Çöp Sepeti'ne taşınır; 4 ile 5 arasında bekleme veya başka iş yok | Aşağıya bakın |
| 6 | Çöp Sepeti'ndeki yol, taşıma sonrası parmak izi ve varsa yer imi eklenir, kayıt `inTrash` olarak yazılır | Aşağıya bakın |
| 7 | Özet güncellenir | Oturum sürer, uyarı gösterilir (karar 5) |

- **5 başarısız:** Özgün yerde hâlâ aynı öğe varsa kayıt silinir ve `failed` bildirilir. Emin olunamıyorsa kayıt `pending` kalır, açılışta uzlaştırılır. Kalıcı silmeye hiçbir durumda geçilmez.
- **6 başarısız:** Öğe taşınmıştır ve `pending` kaydı diskte durur, yani öğe kaybolmaz. Oturum yeni öğe taşımadan durur, yazma oturum sonunda bir kez daha denenir. Olmazsa açılıştaki uzlaştırma tamamlar.
- **Oturum başında** depo açılamıyorsa (anahtar yok, erişim reddedildi, kilit alınamadı) hiçbir öğe taşınmaz ve neden baştan söylenir. "Yine de taşı" seçeneği yoktur.
- **Taşımaya etkisi:** Öğe başına yaklaşık 20 ms; 100 öğede 2 saniye.

`CleanupSession` bunun için öğe başına iki kanca alır: `willMove` (3. adım) ve `didMove` (6. adım). Oturum, depo olmadan da test edilebilir.

## 6. Çökme sonrası kurtarma

Açılışta, kilit alındıktan sonra ve yeni bir temizlikten önce çalışır. Diske yalnız bakar; hiçbir öğeyi taşımaz.

| Çökme anı | Diskte ne kalır | Açılışta |
| --- | --- | --- |
| Kayıt yazılırken | Geçici dosya veya eski kayıt | Geçici dosya silinir |
| Kayıt yazıldı, taşınmadı | `pending`, öğe yerinde | Kayıt silinir |
| Taşındı, sonuç yazılmadı | `pending`, öğe Çöp Sepeti'nde | Bulunursa `inTrash`; Çöp Sepeti okunamıyorsa `accessDenied` ve Finder'a yönlendirme |
| Sonuç yazıldı, özet yazılmadı | Kayıt güncel, özet eski | Özet kayıttan tamamlanır |
| Geri alma başladı, sonuç yazılmadı | `restoreStartedAt` dolu | Aşağıya bakın |
| Geçmiş silinirken | `deleting` işareti | Silme tamamlanır (bölüm 10) |

**Geri alma sırasında çökme.** Öğe "İkisini de sakla" ile yeni adla geri yüklenmiş ama sonuç yazılmamışsa, mevcut kurallar onu ne özgün yerinde ne Çöp Sepeti'nde bulur ve `notInTrash` der. Bu yanıltıcıdır. Öneri: geri almadan önce kayda yalnız `restoreStartedAt` yazılır. Açılışta bu alan doluysa özgün klasörde aynı dosya numarası aranır; bulunursa `restoredAsCopy` olur. Yeni ad yine **kaydedilmez** (karar 4.1 korunur).

Kurtarma ikinci kez çalışırsa aynı sonucu verir. Kurtarma sırasında çökme de güvenlidir.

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
5. Klasör doğrulanır:
   - Kayıttaki dosya numarasıyla aynıysa kabul edilir, yeri değişmiş olsa da.
   - Aynı diskte, özgün yolda **yeniden oluşturulmuş** bir klasörse kabul edilir (karar 4).
   - İkisi de değilse `folderMissing`.
6. Öğe her zaman disk UUID'si **ve** dosya numarasıyla doğrulanır. Yol eşleşmesi yetmez.

### 7.3 Yenileme

`stale = true` tek başına yenileme nedeni değildir: ölçümde yanlış dosyaya ve yanlış diske çözülen yer imleri de böyle döndü. Hemen yenilemek yanlış hedefi kalıcı yapardı. Yer imi ancak 7.2'deki bütün adımlar geçtikten sonra yenilenir. Yenilenemezse eskisi korunur.

### 7.4 Erişim kaybı

| Durum | Kayıt | Kullanıcıya sunulan |
| --- | --- | --- |
| Disk bağlı değil | `volumeOffline` | "Disk bağlantısı bekleniyor" |
| Yer imi yok, çözülemiyor veya reddediliyor | `accessDenied` | "Klasörü yeniden seç" veya Finder'da "Geri Koy" |
| Çöp Sepeti okunamıyor | `accessDenied` | Finder'da "Geri Koy" |
| Özgün klasör silinmiş | Değişmez | Geri alma yok; klasör yeniden oluşturulmaz |

**Klasörü yeniden seçme:** Sistem klasör seçicisi özgün klasörde açılır. Seçilen klasör 7.2'deki 4. ve 5. adımdan geçerse yeni yer imi kaydedilir; geçmezse "Bu, özgün klasör değil" denir ve hiçbir şey değişmez.

### 7.5 Çöp Sepeti'ne erişim

`~/.Trash` listelenemediği için "Çöp Sepeti'nin tamamı arandı" denemez. Bu yüzden başlangıç diskinde `notInTrash` sonucuna yalnız erişim gerçekten varsa ulaşılır. `--trash-probe` sonucuna göre:

| Sonuç | Geri alma |
| --- | --- |
| A. Taşınan öğeye erişim var ve yer imiyle yeniden açılışta sürüyor | Arın her zaman geri alabilir |
| B. Erişim yalnız aynı oturumda var | Oturum içinde Arın; yeniden açılıştan sonra Finder'da "Geri Koy" |
| C. Hiç erişim yok | Her zaman Finder'da "Geri Koy" |

Depo, kayıt düzeni ve yazma akışı üç durumda da aynıdır. B ve C'de Tam Disk Erişimi **istenmez**.

## 8. Harici diskler

- Kayıt ve anahtar her zaman başlangıç diskindedir. Harici diske Arın dosyası yazılmaz.
- Taşıma sırasında disk çıkarılırsa o öğe `failed` olur veya `pending` kalır; aynı diskteki sonraki öğeler disk denetiminde atlanır, başka disktekiler sürer.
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
| Klasör okunamıyor, disk dolu | Yazma hatası | Taşıma yapılmaz, var olan kayıtlara dokunulmaz |
| Kayıt daha yeni sürümden | Biçim sürümü | Dokunulmaz, "Arın'ı güncelle" |

**Anahtar gerçekten kayıpsa** kayıtlar bir daha açılamaz. Kullanıcı "Geri alma kayıtlarını sıfırla" demeden hiçbir şey silinmez ve temizlik yapılmaz. Onay penceresi şunu söyler: öğeler Çöp Sepeti'nde kalır, Arın'dan geri alınamaz, Finder'daki "Geri Koy" çalışmaya devam eder. Bu, güvenlik denetimini geçmek değildir: sonraki taşımalar yeni anahtarla aynı kurallara uyar.

Başka bir Mac'e geçişte anahtar taşınmaz; bu durum da "anahtar yok, kayıt var" olarak görülür.

## 10. Geçmişi silme

Temizlik veya geri alma sürerken başlatılamaz. Sırası çökmeye dayanıklıdır:

1. `deleting` işareti güvenli yazılır. Bundan sonra yarım kalırsa açılışta kaldığı yerden sürer.
2. **Anahtar** Keychain'den silinir. Kayıtların diskte kalan kopyaları da bu andan sonra açılamaz.
3. `.ticket` dosyaları, `damaged/` ve geçici dosyalar silinir. Yer imleri kayıtların içinde olduğu için onlarla gider.
4. Özetler ve kenara alınmış bozuk özet dosyaları silinir.
5. İşaret kaldırılır.

- **Anahtar silinemezse** dosyalar yine silinir, işaret kalır ve sonraki açılışta yeniden denenir. Kullanıcıya "Kayıtlar silindi, anahtar kaldırılamadı" denir; tam başarı gösterilmez.
- **Yalnız Arın'ın dosyaları silinir:** adı kayıt biçimine uyanlar. Klasördeki tanınmayan dosyaya dokunulmaz. Çöp Sepeti'ne dokunulmaz.
- **Bağlı olmayan disklerin** kayıtları da silinir.
- **Sınır:** SSD'de silinen verinin fiziksel olarak yok olduğu garanti edilemez. Anahtarın ayrıca silinmesinin nedeni budur.
- Yeni anahtar hemen değil, sonraki ilk temizlikte üretilir.

## 11. 90 gün kuralı

Kapalıdır: `RestoreRetention.unverifiedDays` `nil` kalır. Depo bu değeri değiştirmez, ayar olarak sunmaz ve bir test `nil` olduğunu denetler. Etkinleştirme, `--trash-probe` kalıcı bir erişim sorunu gösterirse ve ekip onaylarsa ayrı bir PR'da yapılır; o zaman da yalnız doğrulanmış başlangıç diskinde geçerli olur.

Kapanmış kayıtların 30 gün sonra silinmesi bundan bağımsızdır ve sürer. Açık kayıtlar yaşına bakılmaksızın korunur.

## 12. Karar bekleyen konular

| No | Soru | Öneri |
| --- | --- | --- |
| 1 | Hangi Keychain? | Yayımda veri korumalı Keychain. Developer ID kimliği ve provisioning profili gerekir. O zamana kadar depo sahte anahtarla geliştirilir. Test hesabı paketi, derlemede açıkça seçilen dosya tabanlı Keychain'i kullanabilir; yeni derlemede parola sorulabilir |
| 2 | Tek dosya mı, kayıt başına dosya mı? | Kayıt başına dosya (geçmiş mimarisinin 4. bölümünü değiştirir) |
| 3 | Anahtar kayıpsa temizlik sürsün mü? | Hayır; kullanıcı kayıtları sıfırlayana kadar taşıma yapılmasın |
| 4 | Özgün yolda yeniden oluşturulmuş klasöre geri alınsın mı? | Evet, aynı diskteyse. Önbellek klasörlerini uygulamalar sık sık yeniden oluşturur; üzerine yazma zaten yok |
| 5 | Geri alma kaydı yazıldı ama özet yazılamadı. Temizlik sürsün mü? | Evet, uyarıyla. Geri almayı sağlayan kayıt güvendedir; özet sonra ondan tamamlanır |
| 6 | Kayıtlar yedeklenmesin mi? | Yedeklenmesin (bölüm 4) |

**Onaylanırsa ortak modelde değişecekler:** `RestoreTicket.folderIdentity` ve `restoreStartedAt` alanları, kapanışta yer imlerinin silinmesi, yeni atlama nedeni `CleanupSkipReason.restoreRecordUnavailable` ve depo durumu. Kayıtlar henüz hiçbir yere yazılmadığı için veri geçişi gerekmez.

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
| `storageFailed` | Kapalı | "Geri alma kaydı yazılamıyor. Boş alanı denetle." |
| `deletionIncomplete` | Kapalı | "Geçmiş tam silinemedi. Yeniden dene." |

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

## 15. Önerilen PR'lar

1. **Şifreli depo:** dosya düzeni, güvenli yazma, bozuk kayıt, silme. Sahte anahtarla; Keychain ve yeni izin yok.
2. **Erişim ve kurtarma:** yer imi doğrulama ve yenileme, açılışta uzlaştırma. Sahte yer imi çözücüyle.
3. **Oturuma bağlama:** `willMove` ve `didMove`, `restoreRecordUnavailable`. #8 birleştikten sonra.
4. **Keychain ve izinler:** gerçek anahtar sağlayıcısı, imza yetkileri. Karar 1 ve test hesabı sonuçlarından sonra.
5. **Arayüz:** depo durumları, "Klasörü yeniden seç", "Kayıtları sıfırla" (SwiftUI ekibi).

Gerçek taşıma, 1–4 tamamlanıp test hesabında doğrulanmadan yayımlanan sürümde açılmaz.
