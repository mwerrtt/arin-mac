<div align="center">

<img src="docs/readme/biz.webp" width="132" alt="Arın’ın maskotu Bız, elinde büyüteç tutan bir arı">

# Arın

**Küçük bir arı, büyük bir temizlik.**

macOS için açık kaynak disk temizliği projesi

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-1d1d1f?style=flat-square&logo=apple) ![Swift](https://img.shields.io/badge/Swift-SwiftUI-f5b301?style=flat-square&logo=swift&logoColor=white) [![MIT](https://img.shields.io/badge/lisans-MIT-1d1d1f?style=flat-square)](LICENSE)

[Tasarım turu](#tasarım-turu) · [Çalıştırma](#arını-çalıştırma) · [Ürün planı](PLAN.md) · [Katkı rehberi](CONTRIBUTING.md) · [Güvenlik](SECURITY.md)

</div>

![Arın'ın koyu temalı ana ekran tasarımı](docs/concepts/A2-dark.png)

> [!NOTE]
> Arın geliştiriliyor. Seçtiğin klasörleri salt okunur tarar, hiçbir dosyayı taşımaz veya silmez.

## Şu an ne yapıyor?

Arın’ın SwiftUI ana ekranı, kullanıcı klasörünün bulunduğu birimin kapasitesini ve boş alanını gösterir. Etkin pencerede bilgiler dakikada bir ve ⌘R ile yenilenir. ⌘, ile tema ve Bız ayarlarını açabilirsiniz. Akıllı Tarama ile seçtiğiniz klasörleri salt okunur tarayabilir veya örnek verilerle deneyebilirsiniz. Sonuçları arayabilir, ayrıntıları inceleyebilir ve seçimi gözden geçirebilirsiniz. Dosya taşıma veya silme yoktur. Disk haritası, Koruma ve Geçmiş hâlâ tasarım önizlemesidir.

**In English:** Arın is an open-source macOS disk cleanup project. This SwiftUI home preview reads the current volume capacity and offers theme and mascot settings. Smart Scan inspects selected folders in read-only mode. Cleanup is not enabled.

## Tasarım turu

Planlanan ekranlar. Büyütmek için görsele tıkla. Ana ekranın [açık teması](docs/concepts/A2.png) da var.

<table>
<tr>
<td width="50%" valign="top"><a href="docs/concepts/scan-dark.png"><img src="docs/readme/scan.webp" width="100%" alt="Akıllı Tarama ekranının koyu tema tasarımı"></a><br><b>Akıllı Tarama</b><br>İzin verilen konumları incele, taramayı duraklat veya durdur.</td>
<td width="50%" valign="top"><a href="docs/concepts/results-dark.png"><img src="docs/readme/results.webp" width="100%" alt="Sonuçlar ekranının koyu tema tasarımı"></a><br><b>Sonuçlar</b><br>Bız’ın önerilerini incele ve hangi dosyaların Çöp Sepeti’ne taşınacağını seç.</td>
</tr>
<tr>
<td width="50%" valign="top"><a href="docs/concepts/map-dark.png"><img src="docs/readme/map.webp" width="100%" alt="Disk haritası ekranının koyu tema tasarımı"></a><br><b>Disk haritası</b><br>Renkli peteklerden bir kategori seçip ayrıntılarını gör.</td>
<td width="50%" valign="top"><a href="docs/concepts/protection-dark.png"><img src="docs/readme/protection.webp" width="100%" alt="Koruma ekranının koyu tema tasarımı"></a><br><b>Koruma</b><br>Temizlik dışında tutmak istediğin klasörleri belirle.</td>
</tr>
<tr>
<td width="50%" valign="top"><a href="docs/concepts/history-dark.png"><img src="docs/readme/history.webp" width="100%" alt="Geçmiş ekranının koyu tema tasarımı"></a><br><b>Geçmiş</b><br>Ölçülen boş alan değişimini gör ve hâlâ Çöp Sepeti’nde olan öğeleri geri al.</td>
<td width="50%" valign="top"><a href="docs/concepts/expert-dark.png"><img src="docs/readme/expert.webp" width="100%" alt="Uzman modu ekranının koyu tema tasarımı"></a><br><b>Uzman modu</b><br>Projeleri elle ekle veya izin verdiğin dizinlerde otomatik keşfet.</td>
</tr>
<tr>
<td width="50%" valign="top"><a href="docs/concepts/menu-dark.png"><img src="docs/readme/menu.webp" width="100%" alt="Menü çubuğu ekranının koyu tema tasarımı"></a><br><b>Menü çubuğu</b><br>Boş alanı kontrol et ve tarama başlat.</td>
<td width="50%" valign="top"><a href="docs/concepts/biz-settings-dark.png"><img src="docs/readme/biz-settings.webp" width="100%" alt="Bız ayarları ekranının koyu tema tasarımı"></a><br><b>Bız ayarları</b><br>Arı maskotunun hareket, ses ve görünürlük ayarlarını değiştir.</td>
</tr>
</table>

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

<details>
<summary><b>Eski Sade demosu</b></summary>

Önceki Sade demosunu örnek verilerle çalıştırmak için `swift run Sade` kullanabilirsiniz. [Ekran görüntüsü](docs/preview.png)

</details>

## Lisans

[MIT](LICENSE)
