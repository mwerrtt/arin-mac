# Arın 🐝

*Küçük bir arı, büyük bir temizlik.*

Arın is an open-source macOS disk cleanup project. This design checkpoint includes nine approved screen designs and an early SwiftUI prototype called Sade. The prototype uses sample data only and cannot scan, move or delete your files.

**Proje durumu** · Arın’ın dokuz ekranı tasarlandı. Aşağıdaki görsel onaylanan ana ekran tasarımıdır. Depoda çalıştırılabilen ilk SwiftUI demosu Sade adını taşıyor ve yalnızca örnek veriler kullanıyor.

![Arın'ın koyu temalı ana ekran tasarımı](docs/concepts/A2-dark.png)

[Açık tema](docs/concepts/A2.png) · [Ürün planı](PLAN.md) · [Çalışan demonun görünümü](docs/preview.png) · [MIT lisansı](LICENSE)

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

## SwiftUI demosunu çalıştırma

macOS 14 veya üzeri ve Swift 5.9 veya üzerini içeren Xcode ile proje klasöründe çalıştırın.

```sh
swift run Sade
```

Bir satıra tıklayarak örnek yolu ve olası etkileri inceleyin. Kutucuklarla seçim yapın, ardından **Seçimi gözden geçir** ve **Taşımayı simüle et** düğmelerini kullanın. **Demoyu sıfırla** başlangıç durumuna döner.

## Test ve yerel uygulama paketi

```sh
swift test
./scripts/build-app.sh
open dist/Sade.app
```

Derleme betiği Intel ve Apple Silicon için yerel bir uygulama paketi üretir. Demo Apple Silicon üzerinde denendi. Intel cihaz testi, dağıtım imzası ve Apple noter onayı henüz tamamlanmadı.
