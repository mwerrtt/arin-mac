# Arın 🐝

*Küçük bir arı, büyük bir temizlik.*

Arın is an open-source macOS disk cleanup project. This SwiftUI home preview reads the current volume capacity and offers theme and mascot settings. Smart Scan inspects selected folders in read-only mode. Cleanup is not enabled.

**Proje durumu** · Arın’ın SwiftUI ana ekranı, kullanıcı klasörünün bulunduğu birimin kapasitesini ve boş alanını gösterir. Etkin pencerede bilgiler dakikada bir ve ⌘R ile yenilenir. ⌘, ile tema ve Bız ayarlarını açabilirsiniz. Akıllı Tarama ile seçtiğiniz klasörleri salt okunur tarayabilir veya örnek verilerle deneyebilirsiniz. Sonuçları arayabilir, ayrıntıları inceleyebilir ve seçimi gözden geçirebilirsiniz. Dosya taşıma veya silme yoktur. Disk haritası, Koruma ve Geçmiş hâlâ tasarım önizlemesidir.

![Arın'ın koyu temalı ana ekran tasarımı](docs/concepts/A2-dark.png)

[Açık tema](docs/concepts/A2.png) · [Ürün planı](PLAN.md) · [Katkı rehberi](CONTRIBUTING.md) · [Güvenlik](SECURITY.md) · [Eski Sade demosu](docs/preview.png) · [MIT lisansı](LICENSE)

## Tasarım turu

| Ekran | Planlanan işlev |
| --- | --- |
| [Akıllı Tarama](docs/concepts/scan-dark.png) | İzin verilen konumları incele, taramayı duraklat veya durdur. |
| [Sonuçlar](docs/concepts/results-dark.png) | Bız’ın önerilerini incele ve hangi dosyaların Çöp Sepeti’ne taşınacağını seç. |
| [Disk haritası](docs/concepts/map-dark.png) | Renkli peteklerden bir kategori seçip ayrıntılarını gör. |
| [Koruma](docs/concepts/protection-dark.png) | Temizlik dışında tutmak istediğin klasörleri belirle. |
| [Geçmiş](docs/concepts/history-dark.png) | Ölçülen boş alan değişimini gör ve hâlâ Çöp Sepeti’nde olan öğeleri geri al. |
| [Uzman modu](docs/concepts/expert-dark.png) | Projeleri elle ekle veya izin verdiğin dizinlerde otomatik keşfet. |
| [Menü çubuğu](docs/concepts/menu-dark.png) | Boş alanı kontrol et ve tarama başlat. |
| [Bız ayarları](docs/concepts/biz-settings-dark.png) | Arı maskotunun hareket, ses ve görünürlük ayarlarını değiştir. |

## Arın’ı çalıştırma

macOS 14 veya üzeri ve Swift 5.9 veya üzerini içeren Xcode ile proje klasöründe çalıştırın. Liquid Glass görünümü için macOS 26 veya üzeri ve Xcode 26 veya üzeri gerekir.

```sh
swift run Arin
```

## Test ve yerel uygulama paketi

```sh
swift test
./scripts/build-app.sh
open "dist/Arın.app"
```

Derleme betiği Intel ve Apple Silicon için App Sandbox ve Hardened Runtime açık bir uygulama paketi, `dist/Arin.zip` arşivi ve SHA-256 özeti üretir. Varsayılan imza yalnızca bu Mac'te çalışan geçici (ad-hoc) imzadır. Arın Apple Silicon üzerinde denendi. Intel cihaz testi henüz tamamlanmadı.

Dağıtım için Developer ID imzası ve Apple noter onayı aynı betikle alınır. Noter profilini bir kez `xcrun notarytool store-credentials arin-notary` ile kaydedin:

```sh
ARIN_SIGN_IDENTITY="Developer ID Application: Ad Soyad (TEAMID)" \
ARIN_NOTARY_PROFILE=arin-notary ./scripts/build-app.sh
```

Önceki Sade demosunu örnek verilerle çalıştırmak için `swift run Sade` kullanabilirsiniz.
