# Bız

`Biz.blend` Blender 5.3 için düzenlenebilir sahnedir. Baş, kanatlar, antenler, gözler ve aksesuarlar ayrı nesnelerdir. Zaman çizelgesindeki dört bölümün her biri 16 karedir.

| Kare | Durum | Boyut |
| --- | --- | --- |
| 1–16 | scan · büyüteç | 384 × 384 |
| 17–32 | sweep · süpürge | 192 × 192 |
| 33–48 | wait · bekleme | 192 × 192 |
| 49–64 | joy · bal kavanozu | 192 × 192 |

Uygulama yalnızca `Resources/Bee` altındaki şeffaf PNG karelerini paketler. Core Animation görünür durumdaki klibi oynatır. Hareket kapatılınca veya pencere gizlenince oynatma durur.

## Yeniden üretme

Proje kökünde aşağıdaki komut sahneyi sıfırdan oluşturur ve hem Blender dosyasını hem kareleri günceller. Blender üzerinden elle yaptığın değişiklikleri önce farklı adla kaydet.

```sh
blender -b -t 6 --python-exit-code 1 -P scripts/bee/model.py -- render
swift test --filter BeeFlightTests
```

## Kadife sürümü

Uygulamada kullanılan kareler için önce yukarıdaki temel sahneyi oluştur. Ardından proje kökünde şu komutları çalıştır.

```sh
blender -b scripts/bee/Biz.blend -t 6 --python-exit-code 1 -P scripts/bee/velvet.py -- clips
cp dist/Biz-B/frames/*.png Resources/Bee/
cp dist/Biz-B/Biz-Velvet.blend scripts/bee/
swift test --filter BeeFlightTests
```

Her iki Blender dosyası da yalnızca geliştirme içindir. Uygulama paketine animasyon kareleri girer.
