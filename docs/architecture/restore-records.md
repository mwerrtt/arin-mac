# Arın | Geri alma kayıtları: veri modeli ve test senaryoları

**Durum** · Taslak, ekip incelemesi bekliyor · Geçmiş mimarisinin ([PR #9](https://github.com/mwerrtt/arin-mac/pull/9)) 3.2, 5 ve 6. bölümlerini ayrıntılandırır

Bu aşama yalnız **veri modeli ve karar kurallarıdır**. Diske yazma, şifreleme, yer imi ve gerçek taşıma içermez; yeni izin gerektirmez. Bunlar test hesabındaki `--trash-probe` sonucundan sonra eklenecek.

## 1. Model

`Sources/Arin/RestoreTicket.swift`:

| Tip | Görevi |
| --- | --- |
| `RestoreTicket` | Bir öğenin geri alma kaydı: kimlik, özgün yol, Çöp Sepeti'ndeki yeri, durum. Yol içerir; yalnız şifreli depoda tutulur |
| `RestoreEvidence` | Diske bakıldığında ne görüldüğü. Depo ve denetim kodu bunu üretir |
| `RestoreCheck.update` | Kayıt ile görüleni karşılaştırır, yeni durumu verir |
| `RestoreCheck.offer` | Arayüzün ne sunabileceği: geri al, Finder'a yönlendir ya da hiçbiri |
| `RestoreRetention` | 30 gün kuralı ve özetleri koruyan kayıtlar |

```
pending ──▶ inTrash ◀──▶ unknown
   │           │            │
   │           └─────┬──────┘
   ▼                 ▼
kayıt silinir   restored · restoredAsCopy · notInTrash   (kapalı, bir daha değişmez)
(taşınmamış)
```

`pending` doğrudan `unknown`, `notInTrash` durumuna da geçebilir.

## 2. İlk tasarıma göre üç düzeltme

1. **Parmak izi taşımadan sonra alınır.** Ölçüldü: taşıma dosya numarasını ve değişiklik tarihini korur ama öğenin durum değişikliği zamanını (`ctime`) yeniler. `ctime` parmak izinin parçasıdır. Taşımadan önceki değerle karşılaştırılsaydı her öğe "Çöp Sepeti'ndeyken değişti" görünürdü.
2. **"Bakamadım" ile "yok" ayrıdır.** Erişim yoksa veya disk bağlı değilse kayıt `unknown` olur ve açık kalır. Yalnız Çöp Sepeti'nin tamamı arandıysa ve öğe bulunmadıysa `notInTrash` denir.
3. **Finder'daki "Geri Koy" tanınır.** Öğe özgün yerinde aynı kimlikle bulunursa kayıt `restored` olarak kapanır.

## 3. Test senaryoları

**M:** modelde, bu PR'da otomatik test edildi. **D:** depo PR'ında, sahte servis ve geçici dizinle. **H:** yalnız test hesabında, elle.

| No | Durum | Beklenen | Nerede |
| --- | --- | --- | --- |
| G1 | Kayıt yazıldı, taşımadan önce uygulama kapandı | Kayıt silinir | M, D |
| G2 | Taşındı, sonucu yazılamadan kapandı | `inTrash`; Çöp Sepeti'ndeki yeni adıyla tamamlanır | M, D |
| G3 | Kapandı, Çöp Sepeti okunamıyor | `unknown`, Finder'a yönlendir | M, H |
| G4 | Kapandı, öğe iki yerde de yok | `notInTrash` | M, D |
| G5 | Öğe Çöp Sepeti'nde, değişmemiş | Geri al | M, D, H |
| G6 | Çöp Sepeti'ndeyken değişmiş veya karşılaştırılamıyor | Geri al, uyarıyla; uyarı sonraki denetimde kaybolmaz | M, D |
| G7 | Özgün yerde başka öğe var | Çakışma: "İkisini de sakla" ya da "Atla" | M, D, H |
| G8 | Özgün klasör silinmiş | Geri alma yok, kayıt açık kalır | M, D |
| G9 | Çöp Sepeti boşaltılmış | `notInTrash` | M, H |
| G10 | Kullanıcı Finder'da "Geri Koy" demiş | `restored` | M, H |
| G11 | Klasöre erişim yok ya da disk bağlı değil | `unknown`; asla "yok" denmez | M, D, H |
| G12 | Erişim geri geldi | Yeniden `inTrash`, geri al | M, H |
| G13 | Kapalı kayıt yeniden denetleniyor | Değişmez | M |
| G14 | 30 gün doldu | Yalnız kapalı kayıtlar silinir | M, D |
| G15 | Açık kaydı olan oturumun 90 günü doldu | Özet korunur | M, D |
| G16 | Kayıt günlüğe ya da hata metnine yazılırsa | Yol görünmez | M |
| G17 | Taşıma kimliği korur, `ctime` değerini değiştirir | Bölüm 2'deki varsayım | M |
| G18 | Depo dosyası şifresiz okunmaya çalışılıyor | Yol ve dosya adı bulunamaz | D |
| G19 | Keychain anahtarı yok, reddedilmiş veya değişmiş | Depo açılmaz, üzerine yazılmaz, arayüze bildirilir | D |
| G20 | Kayıt diske yazılamıyor | O öğe **taşınmaz** | D |
| G21 | Taşıma başarısız | Kayıt silinir, öğe yerinde, kalıcı silme yok | D |
| G22 | "Geçmişi sil" | Kayıtlar, anahtar ve yer imleri silinir; Çöp Sepeti'ne dokunulmaz | D, H |
| G23 | Klasör yer imi bayat | Yenilenir; çözülemezse `unknown` | D, H |
| G24 | Geri alma sırasında uygulama kapandı | Sonraki denetim: özgün yerdeyse `restored`, Çöp Sepeti'ndeyse `inTrash` | D |
| G25 | Aynı kayıt için iki geri alma isteği | İkincisi bir şey yapmaz | D |

D senaryolarında gerçek Çöp Sepeti ve Keychain kullanılmaz.

## 4. Birlikte karar verilecekler

1. **Uzun süre `unknown` kalan kayıtlar:** Arın Çöp Sepeti'ni hiç okuyamıyorsa kayıtlar sonsuza kadar açık kalır, özetleri de korur. *Öneri: `--trash-probe` sonucu "okunamıyor" çıkarsa, son denetimden 90 gün sonra kapatalım. Sonuç gelene kadar açık kalsınlar.*
2. **"İkisini de sakla" ile geri alınan öğenin kapandıktan sonra bilgisi:** Yeni adı kayıtta tutulmuyor. *Öneri: tutmayalım; daha az yol saklarız.*
