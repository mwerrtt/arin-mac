# Arın | Geri alma kayıtları: veri modeli ve test senaryoları

**Durum** · Taslak, ekip incelemesi bekliyor · Geçmiş mimarisinin ([PR #9](https://github.com/mwerrtt/arin-mac/pull/9)) 3.2, 5 ve 6. bölümlerini ayrıntılandırır

Bu aşama **veri modeli, karar kuralları ve bağlı disk bilgisidir**. Klasör açma, diske yazma, şifreleme, yer imi ve gerçek taşıma içermez; yeni izin gerektirmez. Bunlar test hesabındaki `--trash-probe` sonucundan sonra eklenecek.

Depo, şifreleme ve yer imleri: [restore-store.md](restore-store.md) (G48–G99).

## 1. Model

`Sources/Arin/RestoreTicket.swift` (kararlar) ve `Sources/Arin/RestoreVolumes.swift` (diskler):

| Tip | Görevi |
| --- | --- |
| `RestoreTicket` | Bir öğenin geri alma kaydı: kimlik, özgün yol, Çöp Sepeti'ndeki yeri, durum. Yol içerir; yalnız şifreli depoda tutulur |
| `MountedVolume` | Bağlı diskler arasında kaydın diskini UUID ile bulur |
| `StartupVolume` | Doğrulanmış başlangıç diski; doğrulanamazsa `nil` |
| `VolumeEvents` | Disk bağlanınca veya ayrılınca haber verir |
| `RestoreEvidence` | Diske bakıldığında ne görüldüğü. Depo ve denetim kodu bunu üretir |
| `RestoreCheck.update` | Kayıt ile görüleni karşılaştırır, yeni durumu verir |
| `RestoreCheck.offer` | Arayüzün ne sunabileceği: geri al, Finder'a yönlendir, diski bekle ya da hiçbiri |
| `RestoreRetention` | 30 gün kuralı, özetleri koruyan kayıtlar ve erişim kaybı süresi |

```
pending ──▶ inTrash ◀──▶ accessDenied · volumeOffline
   │           │            │
   │           └─────┬──────┘
   ▼                 ▼
kayıt silinir   restored · restoredAsCopy · notInTrash   (kapalı, bir daha değişmez)
(taşınmamış)

accessDenied ──▶ expiredUnverified   (kapalı; yalnız 4.2'deki süre etkinse ve başlangıç diskinde)
```

`pending` doğrudan `accessDenied`, `volumeOffline` ve `notInTrash` durumuna da geçebilir. `accessDenied` ile `volumeOffline` birbirine dönebilir.

### Disk ve depo durumu

- **Özet:** `RestoreMonitor.overview()` disk başına açık kayıt sayılarını, bağlantı durumunu ve depo durumunu verir. Kayıt, dosya adı veya yol içermez; yazdırıldığında disk adı ve UUID'si de görünmez.
- **Bilinmeyen sıfır değildir:** Depo okunamıyorsa ya da hasarlı veya açılamayan kayıt varsa sayı `nil` olur.
- **Bildirim:** `updates()` önce güncel özeti, sonra yalnız gerçek değişiklikleri gönderir. `VolumeEvents` ve deponun kendi bildirimlerini kullanır; belirli aralıklarla yoklama yapmaz. Disk bağlandığında geri alma başlamaz.

## 2. İlk tasarıma göre üç düzeltme

1. **Parmak izi taşımadan sonra alınır.** Ölçüldü: taşıma dosya numarasını ve değişiklik tarihini korur ama öğenin durum değişikliği zamanını (`ctime`) yeniler. `ctime` parmak izinin parçasıdır. Taşımadan önceki değerle karşılaştırılsaydı her öğe "Çöp Sepeti'ndeyken değişti" görünürdü.
2. **"Bakamadım" ile "yok" ayrıdır.** Erişim yoksa kayıt `accessDenied`, disk bağlı değilse `volumeOffline` olur ve açık kalır. Yalnız Çöp Sepeti'nin tamamı arandıysa ve öğe bulunmadıysa `notInTrash` denir.
3. **Finder'daki "Geri Koy" tanınır.** Öğe özgün yerinde aynı kimlikle bulunursa kayıt `restored` olarak kapanır.

## 3. Test senaryoları

**M:** modelde, bu PR'da otomatik test edildi. **D:** depo PR'ında, sahte servis ve geçici dizinle. **H:** yalnız test hesabında, elle.

| No | Durum | Beklenen | Nerede |
| --- | --- | --- | --- |
| G1 | Kayıt yazıldı, taşımadan önce uygulama kapandı | Kayıt silinir | M, D |
| G2 | Taşındı, sonucu yazılamadan kapandı | `inTrash`; Çöp Sepeti'ndeki yeni adıyla tamamlanır | M, D |
| G3 | Kapandı, Çöp Sepeti okunamıyor | `accessDenied`, Finder'a yönlendir | M, H |
| G4 | Kapandı, öğe iki yerde de yok | `notInTrash` | M, D |
| G5 | Öğe Çöp Sepeti'nde, değişmemiş | Geri al | M, D, H |
| G6 | Çöp Sepeti'ndeyken değişmiş veya karşılaştırılamıyor | Geri al, uyarıyla; uyarı sonraki denetimde kaybolmaz | M, D |
| G7 | Özgün yerde başka öğe var | Çakışma: "İkisini de sakla" ya da "Atla" | M, D, H |
| G8 | Özgün klasör silinmiş | Geri alma yok, kayıt açık kalır | M, D |
| G9 | Çöp Sepeti boşaltılmış | `notInTrash` | M, H |
| G10 | Kullanıcı Finder'da "Geri Koy" demiş | `restored` | M, H |
| G11 | Disk bağlı, klasöre erişim yok | `accessDenied`; asla "yok" denmez | M, D, H |
| G12 | Erişim geri geldi | Yeniden `inTrash`, geri al | M, H |
| G13 | Kapalı kayıt yeniden denetleniyor | Değişmez | M |
| G14 | 30 gün doldu | Yalnız kapalı kayıtlar silinir | M, D |
| G15 | Açık kaydı olan oturumun 90 günü doldu | Özet korunur | M, D |
| G16 | Kayıt günlüğe ya da hata metnine yazılırsa | Yol görünmez | M |
| G17 | Taşıma kimliği korur, `ctime` değerini değiştirir | Bölüm 2'deki varsayım | M |
| G18 | Depo dosyası şifresiz okunmaya çalışılıyor | Yol ve dosya adı bulunamaz | D |
| G19 | Keychain anahtarı yok, reddedilmiş veya değişmiş | Depo açılmaz, üzerine yazılmaz, arayüze bildirilir | D |
| G20 | `pending` kaydı diske yazılamıyor | O öğe **taşınmaz**, diğerleriyle devam edilir | D |
| G21 | Taşıma başarısız | Kayıt silinir, öğe yerinde, kalıcı silme yok | D |
| G22 | "Geçmişi sil" | Bağlı olmayan diskteki kayıtlar dahil hepsi, anahtar ve yer imleri silinir; Çöp Sepeti'ne dokunulmaz | D, H |
| G23 | Klasör yer imi bayat | Yenilenir; çözülemezse `accessDenied`, disk bağlı değilse `volumeOffline` | D, H |
| G24 | Geri alma sırasında uygulama kapandı | Sonraki denetim: özgün yerdeyse `restored`, Çöp Sepeti'ndeyse `inTrash` | D |
| G25 | Aynı kayıt için iki geri alma isteği | İkincisi bir şey yapmaz | D |
| G26 | Başlangıç diskinde erişim 90 gün boyunca kesintisiz yok | İlk başarısız denetimden sayılır, sıfırlanmaz; `expiredUnverified` | M, D |
| G27 | Süre dolmadan erişim geri geldi, sonra yine kesildi | Süre baştan başlar | M |
| G28 | Uygulama aylarca açılmadı, erişim artık var | Görülen durum geçerlidir, süre değil | M, D |
| G29 | Süre henüz etkinleştirilmedi | Kayıt ne kadar beklerse beklesin `accessDenied` kalır | M |
| G30 | "İkisini de sakla" ile geri alındı | Yeni ad ve yol kayıtta yok; işlem tarihi var | M, D |
| G31 | Aynı işlemin sonucu | Yeni konum arayüze döner, depoda ve oturumda kalmaz | D |
| G32 | Disk 90 günden uzun süre bağlı değil | `volumeOffline`; kapanmaz, silinmez, özeti korunur, "Disk bağlantısı bekleniyor" | M, D |
| G33 | Disk aylar sonra yeniden bağlandı | Öğe duruyorsa geri al; Çöp Sepeti boşaltılmışsa `notInTrash` | M, D, H |
| G34 | Erişim reddi sürerken bağlantı kesildi | Süre silinir; dönünce ret sürüyorsa sıfırdan başlar | M, D |
| G35 | Aynı adlı farklı disk bağlı | UUID uymadığı için kabul edilmez, kayıt değişmez | M, D |
| G36 | Taşımadan önce kapandı, ilk denetim başarısız, öğe sonra özgün yerinde bulundu | Kayıt silinir; "geri yüklendi" denmez | M |
| G37 | Disk başka bir noktaya bağlandı | Klasör yer imiyle bulunur, UUID'si doğrulanır | D, H |
| G38 | Harici diskte erişim 90 günden uzun süre reddedildi | `accessDenied` kalır, kapanmaz | M, D |
| G39 | Başlangıç diski doğrulanamadı | Hiçbir kayıt süre aşımına uğramaz | M, D |
| G40 | Harici diskte öğe geri alınmış veya Çöp Sepeti'nde değil | Kayıt her zamanki gibi kapanır, 30 gün sonra silinir | M, D |
| G41 | Uygulama açıkken disk bağlandı veya ayrıldı | Olay gelir, bir kez yeniden denetlenir; dinleme görevle birlikte biter | M, D |
| G42 | Kayıtta, diskte veya denetimde disk kimliği boş ya da yalnız boşluk | Hiçbir diskle eşleşmez: `volumeOffline`, "Disk bağlantısı bekleniyor"; geri alma, silinme ve süre aşımı yok | M, D |
| G43 | Taramada disk kimliği yok, boş ya da iki diskte aynı | Öğe boyutuyla gösterilir; seçilemez, toplamlara girmez | M |
| G44 | Planlamada kimlik okunamıyor veya farklı | `volumeIdentityUnavailable` / `volumeIdentityChanged`; yalnız o öğe atlanır | M |
| G45 | Plandan sonra, son denetimden önce disk değişti | Aynı nedenler; diğer öğelerle devam edilir | M |
| G46 | Klasör ölçülürken disk değişti | Ölçümden sonraki ikinci denetim yakalar | M |
| G47 | Öğenin diski hiç kaydedilmemiş (örnek veri) | Gerçek temizlikte `volumeIdentityUnavailable` | M |

D senaryolarında gerçek Çöp Sepeti ve Keychain kullanılmaz.

## 4. Ekip kararları

### 4.1 "İkisini de sakla"

- **Kalıcı kayıtta** yeni ad ve yol tutulmaz. `restoredAsCopy` durumu ve işlem tarihi (`closedAt`) yeterlidir.
- **İşlem sonucunda** yeni konum arayüze bir kez döner: PR #8'deki `RestoreOutcome.Status.restoredAsCopy(URL)`. Sonuç ekranı yeni adı ve "Finder'da göster" düğmesini bununla gösterir.
- **Sonuç ekranı kapanınca** arayüz `RestoreResult` değerini bırakır. Depo ve oturum bu sonucun kopyasını tutmaz, günlüğe yazmaz.
- **Geçmiş ekranı** yalnız "Farklı adla geri yüklendi" yazar.

### 4.2 Uzun süre `accessDenied` kalan kayıtlar

- **Şimdilik kapalı:** `RestoreRetention.unverifiedDays` değeri `nil`, yani hiçbir kayıt bu yolla kapanmaz. Test hesabındaki `--trash-probe` kalıcı bir erişim sorunu doğrularsa 90 gün (`agreedUnverifiedDays`) etkinleştirilir.
- **Süre,** kesintisiz erişim kaybının ilk başarısız denetiminden başlar (`accessDeniedSince`). Sonraki başarısız denetimler sıfırlamaz. Öğe yeniden görülürse süre silinir; sonraki kayıpta baştan başlar.
- **Kapanma,** yalnız yeni bir denetim de başarısız olduğunda gerçekleşir. Uygulama aylarca açılmadıysa önce diske bakılır; öğe bulunursa kayıt açık kalır.
- **Durum** `expiredUnverified` olur. Öğenin silindiği ya da Çöp Sepeti'nde olmadığı anlamına gelmez; arayüz de böyle göstermez. Yalnız geri alma kaydı kapanır, öğeye dokunulmaz. Kapanan kayıt diğerleri gibi 30 gün sonra silinir.

### 4.3 Bağlı olmayan disk

- **Ayrı durum:** Disk bağlı değilse `volumeOffline`, bağlı ama okunamıyorsa `accessDenied`. Arşiv diskleri aylarca takılmayabilir; `volumeOffline` kayıtlar kendiliğinden hiç kapanmaz.
- **Süre:** Disk bağlı değilken 4.2'deki süre başlamaz. Başlamışsa bağlantı kesilince silinir; disk dönüp erişim yine reddedilirse sıfırdan başlar.
- **Doğrulama:** Disk yalnız UUID ile tanınır (`MountedVolume.holding`). Aynı adlı başka disk, UUID'si okunamayan ya da boş olan disk ve aynı UUID'yi taşıyan iki disk kabul edilmez. Yanlış diske bakılmış olsa bile kayıt değişmez, `volumeOffline` sayılır.
- **Arayüz:** `RestoreOffer.waitingForVolume`, yani "Disk bağlantısı bekleniyor". Geri alma da Finder yönlendirmesi de sunulmaz.
- **Elle silme:** "Geçmişi sil" bu kayıtları da siler (G22).
- **Yollar:** Disk başka bir noktaya bağlanabilir (`/Volumes/Arşiv 1`), eski yolunda başka bir disk olabilir. Depo, kayıttaki yolu tek başına kullanmaz; yer imini çözer ve ulaştığı klasörün UUID'sini doğrular (G37).

- **Olaylar:** Uygulama açıkken bağlanma ve ayrılma `VolumeEvents.changes()` ile dinlenir; zamanlayıcıyla sorgulama yapılmaz. Depo önce dinlemeye başlar, sonra ilk denetimi yapar; her olayda `MountedVolume.connected()` bir kez sorulur ve kayıtlar yeniden denetlenir.

### 4.4 Süre yalnız başlangıç diskinde

- **Kapsam:** 4.2'deki süre yalnız doğrulanmış başlangıç diskindeki kayıtlara uygulanır. Arın kapalıyken harici bir diskin çıkarılıp takıldığı bilinemez; başlangıç diskinde bu sorun yoktur.
- **Harici diskler:** `accessDenied` ve `volumeOffline` hiçbir zaman süre aşımına uğramaz. Kayıt yalnız geri alma, öğenin Çöp Sepeti'nde olmadığının görülmesi veya "Geçmişi sil" ile kapanır ya da silinir.
- **Doğrulanamazsa** süre uygulanmaz: `StartupVolume.current()` `nil` döner ve `RestoreCheck.update` hiçbir kaydı kapatmaz.

**Sistem ve veri birimi.** macOS başlangıç diskini iki birime böler; ölçülen değerler (macOS 26.6, sandbox içinde de aynı sonuç):

| Kaynak | `/` (sistem) | `/System/Volumes/Data` ve ev klasörü (veri) |
| --- | --- | --- |
| Foundation `volumeUUIDString` | veri biriminin UUID'si | veri biriminin UUID'si |
| `getattrlist` `ATTR_VOL_UUID` | sistem biriminin **kendi** UUID'si | veri biriminin UUID'si |

Bu yüzden kayıtlarda her yerde Foundation değeri kullanılır; `getattrlist` değeri kimlik olarak yazılmaz. Başlangıç diski ancak şunların hepsi tutarsa doğrulanmış sayılır: iki birim beklenen noktalara bağlı, Foundation ikisini de kök dosya sistemi sayıyor, ikisine aynı UUID'yi veriyor ve veri biriminin kendi UUID'si de bu değere eşit.

### 4.5 Disk kimliği doğrulanmadan taşıma yok

- **Tarama:** Her öğe diskiyle birlikte kaydedilir (`ScanItem.volume`). Kimlik okunamıyorsa, boşsa veya bağlı birden fazla diskte aynıysa `unavailable` olur. Öğe boyutuyla gösterilir, ama `ScanItem.isCleanable` `false` döner: seçilemez, otomatik önerilmez ve toplamlara girmez. Disk haritası bu denetimden etkilenmez.
- **Planlama ve taşıma öncesi:** `CleanupValidator` diski ilk adımda ve içerik ölçüldükten sonra, yani taşımadan hemen önce bir kez daha sorar. Yanıt önbellekten gelmez.
- **Atlama:** Yalnız ilgili öğe atlanır. `volumeIdentityUnavailable` kimliğin doğrulanamadığını, `volumeIdentityChanged` taramadakinden başka bir diskte olduğunu bildirir.
- **Geçersiz kılma yok:** Bu denetimi kapatan bir ayar, parametre veya onay bulunmaz.
- **Kalıcı depo bağlandığında:** Son denetimden geçen öğenin `pending` kaydı diske yazılmadan taşıma başlamaz (G20). Kaydı beklemek zaman aldığı için depo PR'ında disk, kayıt yazıldıktan sonra yeniden denetlenecek.

## Klasör kimliği ve saklanan erişimler

- **Kayıttaki klasör:** Özgün klasörün kimliği (disk UUID'si ve dosya numarası) taşımadan önce `folderIdentity` alanına yazılır. Yol tek başına kimlik sayılmaz; alan boşsa klasör karşılaştırılamaz.
- **Karşılaştırma:** `FolderAuthorizer.compare` seçilen klasörü açar, içeriğini okumaz. Sembolik bağlantı, bulunduğu yer değil gösterdiği yer sayılır; özgün konuma konan bir bağlantı yeniden oluşturulmuş klasör kabul edilmez. Önce diski, sonra dosya numarasını karşılaştırır.
- **Onay:** Aynı klasör onay istemez; yeri değiştiyse yeni yeri gösterilir. Yeniden oluşturulmuş klasör, gösterilen klasöre bağlı ve bir kez geçerli onay ister. Farklı disk hiçbir onayla kabul edilmez.
- **Son denetim:** `authorize` işlemden hemen önce çağrılır ve klasöre yeniden bakar. Gösterilenden farklıysa onay düşer.
- **Erişimleri kaldırma:** `removeFolderAccesses` yalnız listelenen kayıtların klasör yer imini siler; geri alma kaydı kalır. macOS izinleri değişmez.
