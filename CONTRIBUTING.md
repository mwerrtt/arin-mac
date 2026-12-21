# Katkı rehberi

Arın'a katkı vermek istediğiniz için teşekkürler. Uygulama kullanıcının dosyalarına dokunacağı için doğruluk ve güvenlik her zaman hızdan önce gelir. Ürün kararları ve güvenlik ilkeleri için [PLAN.md](PLAN.md) belgesine bakın.

## Geliştirme ortamı

macOS 14 veya üzeri ve Swift 5.9 veya üzerini içeren Xcode gerekir.

```sh
swift run Arin        # Uygulamayı kaynaktan çalıştır
swift test            # Testleri çalıştır
./scripts/build-app.sh  # Sandbox'lı yerel uygulama paketi üret
```

Her pull request için GitHub Actions testleri ve uygulama paketini otomatik olarak derler.

## Pull request kontrol listesi

- [ ] `swift test` yerelde geçiyor.
- [ ] Yeni davranış için test eklendi.
- [ ] Ekranda görünen metinler `rawValue` yerine `title` gibi ayrı bir alandan geliyor. `UserDefaults` anahtarları ve kayıtlı değerler dile bağlı değil.
- [ ] Yeni bir dosya erişimi ekleniyorsa sandbox yetkisi en dar haliyle tutuldu ve gerekçesi açıklandı.
- [ ] Ekran değiştiyse README'deki görseller güncellendi.

## Yeni temizlik kuralları

Her yeni kural şunları içermelidir:

1. **Örnek veri:** Testlerin geçici dizinde ürettiği sentetik bir klasör yapısı. Gerçek kullanıcı dizinleri veya gerçek Çöp Sepeti testlerde kullanılmaz.
2. **Risk açıklaması:** Öğe kaldırılırsa ne olur, yeniden indirme veya derleme gerekir mi, sahip uygulama açıkken ne yapılır?
3. **Ters durum testi:** Kuralın eşleşmemesi gereken benzer bir yolun (ör. proje kaynak kodu, `Archives`, bulut klasörü) korunduğunu kanıtlayan test.
4. **Koruma önceliği:** Koruma listesindeki bir yolun kural eşleşse bile seçilemediğini gösteren test.

Kurallar bildirimsel olmalıdır. Keyfî betik çalıştıran kurallar kabul edilmez.

## Hata bildirimleri

Issue açarken ham sistem günlüklerini, gerçek dosya yollarını veya kullanıcı adınızı paylaşmayın. Güvenlik açıkları için [SECURITY.md](SECURITY.md) belgesindeki özel bildirim yolunu kullanın.
