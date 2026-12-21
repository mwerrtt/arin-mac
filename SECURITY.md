# Güvenlik politikası

Arın kullanıcının dosyalarıyla çalışan bir disk temizleme uygulamasıdır. Güvenlik bildirimlerini öncelikli ele alırız.

## Desteklenen sürümler

Proje henüz 1.0 öncesindedir. Yalnızca `main` dalındaki en güncel kod desteklenir.

## Açık bildirme

Güvenlik açıklarını **herkese açık issue olarak paylaşmayın**. Bunun yerine depo sayfasındaki **Security → Report a vulnerability** bağlantısıyla GitHub üzerinden özel bildirim gönderin.

Bildiriminizde şunlar yardımcı olur:

- Etkilenen sürüm veya commit
- Sorunu yeniden üretme adımları, mümkünse sentetik bir klasör yapısıyla
- Beklenen ve gerçekleşen davranış

Lütfen ham sistem günlükleri, gerçek dosya yolları, kullanıcı adınız veya kişisel dosyalarınızın içeriğini paylaşmayın. Yolları `~/Ornek/...` gibi maskeleyin.

İlk yanıtı birkaç gün içinde vermeye çalışırız. Düzeltme yayımlanana kadar ayrıntıları gizli tutmanızı rica ederiz.

## Kritik kabul edilen durumlar

- Korunan bir öğenin temizlik için seçilebilmesi veya taşınması
- Kullanıcının izin verdiği konumların dışına çıkılması (sembolik bağlantı, birim sınırı veya yol hileleriyle)
- Çöp Sepeti yerine beklenmeyen kalıcı silme
- Başarısız bir işlemin başarılı gösterilmesi
- Dosya bilgilerinin kullanıcının açık izni olmadan cihaz dışına gönderilmesi

## Dağıtım güvenliği

Resmî sürümler Developer ID ile imzalanır, Apple noter onayından geçer ve GitHub Releases sayfasında SHA-256 özetiyle yayımlanır. Bu koşulları sağlamayan paketleri çalıştırmayın.
