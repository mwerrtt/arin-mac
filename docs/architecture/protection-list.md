# Kalıcı koruma listesi: mimari

Durum: **ekip kararları alındı (bölüm 11), belge inceleme bekliyor.** Bu belge kod içermez. Depo kuralları için temel, [PR #23](https://github.com/mwerrtt/arin-mac/pull/23)'teki şifreli geri alma deposu belgesidir (`restore-store.md`).

## 1. Özet

Bugün koruma listesi yalnız Arın açıkken geçerlidir: arayüz yolları bellekte tutar ve `ScanRequest.excluded` ile taramaya verir. Kalıcı liste için kararlar:

- Liste geçmişten **ayrı** bir depodur. "Geçmişi sil" koruma listesini silmez.
- Bir öğe **yoluyla veya kimliğiyle** eşleşirse korunur. Şüphede kalınan her durumda koruma sürer.
- Hiçbir kayıt kendiliğinden silinmez: disk çıkarılsa, klasör silinse veya erişim kaybolsa da kayıt durur.
- Liste okunamıyorsa **gerçek taşıma başlamaz**. Tarama, disk haritası ve prova uyarıyla sürer.
- Yer imi ve yeni izin gerekmez. Koruma yalnız taranan yerlerde uygulanır; orada erişim zaten vardır.

## 2. Bugün çalışan kısım

`ScanRequest.excluded` üç yerde uygulanıyor ve değişmeden kalır:

| Yer | Davranış |
| --- | --- |
| Tarama | Korunan yer ve altı listelenmez; içinde korunan yer bulunan klasör önceden seçilmez |
| Plan ve taşıma öncesi denetim | Öğe veya üst klasörü korunuyorsa `nowExcluded` |
| Aynı denetim, klasör içeriği | İçinde korunan yer varsa `containsProtectedContent` |

Eksikler:

1. Liste uygulama kapanınca kayboluyor.
2. Eşleşme yalnız yola bakıyor. Korunan klasör taşınır veya adı değişirse koruma düşüyor.
3. Denetim, tarama başındaki listeyi kullanıyor. Temizlik sürerken eklenen koruma kalan öğelere yansımıyor.

## 3. Ölçümler

Dosya numarasının (`st_ino`) kalıcı kimlik olup olamayacağı, sentetik disk görüntülerinde denendi (macOS 26.6): öğeler oluşturuldu, aynı diskte taşındı, disk çıkarılıp yeniden takıldı.

| Biçim | Klasör ve dolu dosya | Boş dosya | Birim UUID'si |
| --- | --- | --- | --- |
| APFS | Aynı kaldı | Aynı kaldı | Var |
| HFS+ | Aynı kaldı | Aynı kaldı | Var |
| ExFAT | Aynı kaldı | **Taşınınca ve yeniden takılınca değişti** | Var |
| FAT | Aynı kaldı | **Taşınınca ve yeniden takılınca değişti** | Var |

- ExFAT ve FAT'te boş dosyanın numarası geçicidir; kimlik olarak saklanmaz, yalnız yolu kullanılır.
- Ölçülmedi: ağ diskleri, gerçek USB bellekler, silinen dosyanın numarasının ne zaman yeniden kullanıldığı.
- Aynı durum geri alma kayıtlarını da ilgilendirir: bu disklerdeki boş bir dosyanın kimliği taşımadan sonra doğrulanamayabilir. #8 ve #23'e etkisi ayrıca denenmeli.

## 4. Kayıt

| Alan | İçerik |
| --- | --- |
| `id` | Rastgele UUID |
| `path` | Eklendiği andaki yol |
| `identity` | Birim UUID'si ve dosya numarası (`FileIdentity`); güvenilir değilse boş |
| `kind` | Dosya veya klasör |
| `addedAt` | Ekleme zamanı |

Yer imi, içerik, boyut veya kural bilgisi tutulmaz. Sembolik bağlantı eklenemez; asıl öğe seçilmelidir.

## 5. Eşleşme

Bir öğe aşağıdakilerden **biri** doğruysa korunur:

1. Yolu korunan yolun kendisi veya altıdır.
2. Kendisinin veya üst klasörlerinden birinin kimliği kayıttakiyle aynıdır.
3. İçinde 1 veya 2'ye uyan bir şey vardır.

| Durum | Sonuç |
| --- | --- |
| Klasör aynı diskte taşındı veya adı değişti | Kimlikle korunur; listede yeni yeri gösterilir |
| Klasör silinip aynı yolda yeniden oluşturuldu | Yolla korunur; "Aynı yerde yeni bir klasör var" denir |
| Taşındı **ve** eski yolda yenisi oluştu | İkisi de korunur |
| Kopyalandı | Kopya korunmaz; kimliği farklıdır |
| Başka diske taşındı | Korunmaz; kimliği değişir. Eski yol korunmaya devam eder |
| Dosyanın başka bir sabit bağlantısı var | Kimlikle o da korunur |
| Dosya numarası başka öğeye verildi | O öğe gereksiz yere korunur. Zararsızdır; kullanıcı kaydı kaldırabilir |

### 5.1 Diskler

| Durum | Yol eşleşmesi | Kimlik eşleşmesi |
| --- | --- | --- |
| UUID aynı | Geçerli | Geçerli |
| UUID okunamıyor | **Geçerli** | Geçersiz |
| UUID başka (aynı adla takılmış farklı disk) | Geçersiz | Geçersiz |
| Disk bağlı değil | Uygulanacak öğe yok; kayıt durur, "Disk bağlı değil" denir | |

Son satır dışında kural aynıdır: emin olunamıyorsa korunur. Yol eşleşmesi yalnız başka bir disk olduğu **kanıtlanınca** düşer.

### 5.2 Erişim kaybı

- Arın'ın erişemediği yerdeki öğe zaten taşınamaz. Koruma için ayrıca erişim istenmez.
- Kimlik okunamazsa "silinmiş" denmez; kayıt yoluyla geçerli kalır.
- Listeden Finder'da göstermek o anki tarama erişimini kullanır. Erişim yoksa düğme kapalıdır; kayıt etkilenmez.

## 6. Depo

```
Library/Application Support/Arin/Protection/   0700, yedeklemeye alınmaz
├── lock
└── places.list                                şifreli, tek dosya
```

Güvenli yazma, belirsiz yazma, tek yazar kilidi, dosya başlığı ve yedekleme ayarı #23 ile aynıdır ve aynı yardımcı kodu kullanır. Farklar:

| Konu | Geri alma kayıtları | Koruma listesi | Neden |
| --- | --- | --- | --- |
| Dosya | Kayıt başına bir dosya | Tek dosya | Eksik bir kayıt fark edilmelidir. Ayrı dosyalarda biri kaybolursa koruma sessizce düşer |
| Anahtar | Geçmişle birlikte silinir | Ayrı anahtar, ayrı `keyID` | "Geçmişi sil" korumaları açılamaz yapmamalıdır |
| Bozulma | Diğer kayıtlar sürer | Bütün liste okunamaz, taşıma durur | Hangi yerin korunduğu bilinmez |
| Silme | "Geçmişi sil" | Yalnız "Koruma listesini sıfırla" | Farklı kullanıcı kararları |

Anahtar ilk koruma eklenirken oluşturulur. Anahtar var ama dosya yoksa liste **boş sayılmaz**; `listMissing` olur. Son kayıt kaldırıldığında da boş liste yazılır, dosya silinmez.

Anahtar ve dosya birlikte silinirse kayıp fark edilemez. Bu, kullanıcının kendi oturumunda çalışan bir programın yapabileceği bir şeydir; #23'teki sınırla aynıdır.

### 6.1 Değişiklikler

| İşlem | Bellekte | Diske yazılamazsa |
| --- | --- | --- |
| Ekleme | Hemen geçerli | Arın kapanana kadar geçerli kalır; "Kaydedilemedi, yalnız bu oturumda korunuyor" denir |
| Kaldırma | Ancak kaydedilince | Koruma sürer |
| Belirsiz yazma | Eski ve yeni listenin birleşimi | Yeniden denenir; gerçek taşıma bekler |

### 6.2 Depo durumları

| Durum | Gerçek taşıma | Kullanıcıya sunulan |
| --- | --- | --- |
| `ready` | Açık | |
| `sessionOnly` (gerçek anahtar sağlayıcısı henüz yok) | Zaten kapalı | "Arın kapanana kadar korunur" |
| `keyUnavailable` | Kapalı | Kilidi açıp yeniden dene |
| `keyMissing`, `listMissing`, `damaged` | Kapalı | Listeyi sıfırla ve yeniden kur |
| `newerVersion` | Kapalı | Arın'ı güncelle |
| `writeUncertain` | Kapalı | Yeniden dene |
| `inUse` | Kapalı | "Arın zaten açık" |

Taşımanın kapalı olduğu durumlarda kullanıcıya denetimi geçme seçeneği sunulmaz. Listeyi sıfırlamak korumaların silineceğini açıkça söyleyen ayrı bir onaydır; bozuk dosya o onaya kadar yerinde kalır.

## 7. Temizlikle ilişkisi

- Denetim, tarama başındaki listeyi değil **o anki** listeyi kullanır: planlanırken ve her öğe taşınmadan hemen önce.
- Temizlik sürerken eklenen koruma kalan öğelere uygulanır. Taşınmış öğe geri getirilmez.
- Temizlik sürerken kaldırılan koruma o temizlikte geçerli kalır; yeni taramada düşer. Arayüzün bugünkü davranışı da böyledir.
- Yerleşik korumalar önceliklidir. Listeden bir şey kaldırmak onları gevşetmez.
- Geri alma koruma listesine takılmaz: hiçbir şey silmez ve üzerine yazmaz.

## 8. Gizlilik

- Yollar yalnız şifreli dosyada ve bellekte bulunur. Günlüğe, hata metnine, özetlere, makbuza ve Test Merkezi raporuna girmez.
- Liste yedeklenmez ve başka Mac'e taşınmaz; anahtar da taşınmaz. Yeni Mac'te koruma listesi boştur ve ekran bunu söylemelidir.
- "Geçmişi sil" onayı, koruma listesindeki yolların kaldığını belirtmelidir.

## 9. Kod sınırı

Taslak; adlar uygulama PR'ında kesinleşir.

```swift
struct ProtectedPlace: Codable, Identifiable { … }          // bölüm 4

struct ProtectionSnapshot: Sendable {                        // değişmez kopya
    func protects(_ item: ScanItem) -> Bool
}

actor ProtectionStore {
    func places() -> [ProtectedPlace]
    func add(_ item: ScanItem) async throws -> SaveResult    // kaydedildi / yalnız oturumda
    func remove(_ id: ProtectedPlace.ID) async throws
    func reset() async throws
    func snapshot() -> ProtectionSnapshot
    func state() -> ProtectionState
    func changes() -> AsyncStream<Void>
}
```

`ScanRequest.excluded` kalır; arayüzün oturum listesi depo gelene kadar çalışmaya devam eder. Tarama, plan ve taşıma öncesi denetim ek olarak `ProtectionSnapshot` alır. `CleanupSkipReason` için yeni durum gerekmez: `nowExcluded` ve `containsProtectedContent` yeterlidir.

## 10. Test senaryoları

Hepsi geçici klasör, sahte anahtar ve sahte disk kimliğiyle çalışır.

| No | Senaryo | Beklenen |
| --- | --- | --- |
| K1 | Ekle, uygulamayı yeniden aç | Koruma sürer |
| K2 | Korunan klasörün adı değişti veya aynı diskte taşındı | Klasör ve altı korunur |
| K3 | Silindi, aynı yolda yeniden oluşturuldu | Yenisi korunur, durum bildirilir |
| K4 | Korunan yeri içeren klasör seçildi | `containsProtectedContent`; korunan yer taşınmış olsa da |
| K5 | Aynı bağlama yolunda başka UUID | Eski kayıt uygulanmaz ve silinmez |
| K6 | UUID okunamıyor | Yol koruması sürer |
| K7 | Disk çıkarıldı, yeniden takıldı | Kayıt durur, koruma sürer |
| K8 | ExFAT ve FAT'te boş dosya | Kimlik saklanmaz, yol koruması çalışır |
| K9 | Klasör okunamıyor | Kayıt silinmez, "silinmiş" denmez |
| K10 | Dosyada bir bit değişti | `damaged`; dosya yerinde, gerçek taşıma başlamaz, prova çalışır |
| K11 | Anahtar var, dosya yok | `listMissing`; boş liste sayılmaz |
| K12 | Dosya var, anahtar yok veya okunamıyor | `keyMissing` / `keyUnavailable`; yeni anahtar üretilmez |
| K13 | Ekleme kaydedilemedi | Oturumda korunur, kaydedilmediği bildirilir |
| K14 | Kaldırma kaydedilemedi | Koruma sürer |
| K15 | Belirsiz yazma | İki listenin birleşimi korunur, taşıma bekler |
| K16 | Temizlik sürerken ekleme | Kalan öğeler atlanır |
| K17 | Temizlik sürerken kaldırma | O temizlikte koruma sürer |
| K18 | "Geçmişi sil" | Koruma listesi ve anahtarı yerinde |
| K19 | "Koruma listesini sıfırla" | Geçmiş ve geri alma kayıtları yerinde |
| K20 | Dosya, günlük, hata ve rapor metinleri | Yol veya ad geçmez |
| K21 | Yeni sürümün yazdığı liste | Dokunulmaz, gerçek taşıma başlamaz |
| K22 | Sembolik bağlantı ekleme | Reddedilir |

## 11. Ekip kararları

| No | Konu | Karar | Bölüm |
| --- | --- | --- | --- |
| 1 | "Geçmişi sil" | Koruma listesini silmez. Liste için ayrı "Koruma listesini sıfırla" vardır | 6, 8 |
| 2 | Liste okunamıyor | Gerçek taşıma başlamaz; tarama, disk haritası ve prova sürer | 6.2 |
| 3 | Klasör aynı diskte taşındı | Yeni yerinde de korunur | 5 |
| 4 | Aynı yolda yeniden oluşturulan klasör | Korunur ve kullanıcıya bildirilir | 5 |
| 5 | Kaydedilemeyen ekleme | Arın kapanana kadar uyarıyla geçerli kalır | 6.1 |

## 12. Önerilen PR'lar

1. **Eşleşme:** `ProtectedPlace`, `ProtectionSnapshot`; tarama ve denetime bağlama. Bellekte çalışır, dosya yazmaz.
2. **Depo:** şifreli dosya ve durumlar. #23'ün ilk uygulama PR'ındaki yazma ve şifreleme koduna dayanır; sahte anahtarla.
3. **Arayüz:** kalıcı liste, durum metinleri, sıfırlama (SwiftUI ekibi).

Gerçek anahtar sağlayıcısı #23'teki Keychain PR'ı ile gelir ve aynı ayrı onaya bağlıdır. O zamana kadar yayımlanan sürümde liste `sessionOnly` kalır.
