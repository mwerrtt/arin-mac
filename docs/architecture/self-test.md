# Test Merkezi: otomatik denetim servisi

Uygulamanın kendi servislerini uydurma dosyalar üzerinde çalıştırır ve doğru yanıt verip vermediklerini bildirir. Bu belge servisi anlatır; ekran bu PR'da yoktur.

## Sınırlar

- Her denetim, geçici klasörde yeni açılan kendi klasöründe çalışır. Adı alınmış bir klasör hiç kullanılmaz.
- Kullanıcının dosyalarına, temizlik geçmişine ve Çöp Sepeti'ne dokunulmaz. Klasör izni istenmez.
- Temizlik denetimleri yalnızca plan ve prova yapar. Hiçbir şey Çöp Sepeti'ne taşınmaz.
- Denetim bitince yalnızca açılan klasör silinir; önce aynı klasör olduğu dosya numarasıyla doğrulanır. Silinemezse `cleanedUp` `false` olur.
- Sonuçlar yalnızca kodlar ve kaynak koddaki sabit metinleri içerir. Yol, dosya adı veya sistemin hata metni içermez.

Uygulamanın Çöp Sepeti'ne gerçekten erişip erişemediğini bu denetimler **göstermez**. Onun için test hesabındaki `--trash-probe` gerekir.

## Denetimler

| Alan | Kod | Neyi doğrular |
|---|---|---|
| Tarama | `scanFindsCandidates` | Bilinen adaylar doğru boyut ve riskle bulunur; yalnız bilinen önbellek önerilir |
| Tarama | `scanProtectsItems` | Korunan, kapsam dışı ve kullanıcının koruduğu yerler seçilemez |
| Tarama | `scanIgnoresLinks` | Sembolik bağlantılar izlenmez |
| Tarama | `scanStopsOnCancel` | İptal edilen tarama tamamlanmış sayılmaz |
| Temizlik | `dryRunChangesNothing` | Tarama, plan ve prova hiçbir dosyayı değiştirmez |
| Temizlik | `planSkipsChangedItems` | Taramadan sonra değişen, yerine başkası konan veya silinen öğe atlanır |
| Temizlik | `planHonoursNewProtection` | Taramadan sonra korumaya alınan öğe atlanır |
| Temizlik | `planRefusesPartialScan` | Yarım kalan taramadan plan yapılmaz |
| Temizlik | `runSkipsLateChanges` | Plandan sonraki değişiklik, boyut ve tarih aynı olsa da fark edilir |
| Temizlik | `cleanupSkipsUnverifiedDisk` | Diski doğrulanamayan veya değişen öğe seçilemez, planda ve son denetimde atlanır; diğerleri sürer |
| Geçmiş | `historySurvivesRelaunch` | Kayıtlar yeniden açılışta aynen okunur |
| Geçmiş | `historyMarksInterruptedRun` | Yarıda kesilen temizlik "bilinmiyor" olarak işaretlenir |
| Geçmiş | `historySetsDamagedFileAside` | Bozuk dosya silinmez, kenara alınır |
| Geçmiş | `historyHoldsNoNames` | Kayıtta dosya adı ve yol bulunmaz |
| Disk haritası | `mapFillsCapacity` | Parçalar toplam kapasiteyi verir |
| Disk haritası | `mapHidesProtectedContents` | Korunan klasörün içi haritada görünmez |

## Arayüz için

```swift
let session = LocalSelfTestEngine().start()          // hepsi
// LocalSelfTestEngine().start([.scanFindsCandidates]) // seçilenler
for await event in session.events {
    switch event {
    case .started(let checks): …        // sıradaki denetimler
    case .checkStarted(let id): …
    case .checkFinished(let result): …  // passed, failed(SelfTestFailure), cancelled
    case .finished(let report): …       // allPassed, failed, isCancelled, cleanedUp
    }
}
session.cancel()                                     // sürmekte olan denetim biter, kalanlar cancelled olur
```

- Oturumu çalışırken saklayın; bırakılırsa durur. `events` tek dinleyici içindir.
- Arayüzü denemek için: `SampleSelfTestEngine(failing: [.planSkipsChangedItems])`. Hiçbir dosyaya dokunmaz.
- `unexpectedResult` uygulamada bir hata demektir. `workspaceUnavailable` ve `systemError` ise denetimin yapılamadığını bildirir; "Arın bozuk" denmemeli.
- `detail` hata bildirimi içindir ve İngilizcedir. Türkçe başlık ve açıklamalar arayüze aittir.

Komut satırından, imzalı uygulamada:

```bash
"dist/Arın.app/Contents/MacOS/Arin" --self-test
```

## Geçici klasör ve koruma kuralları

İmzalı uygulamada geçici klasör `~/Library/Containers` altındadır ve tarama kuralları orayı kapsam dışı sayar. Kurallara bunun için istisna eklenmedi. Denetim klasörüne dosya numarasıyla (`/.vol/<disk>/<numara>`) erişilir; bu yolda korunan bir klasör adı geçmez. Bu yol kullanılamazsa denetim `workspaceUnavailable` ile biter.

## Sonraki PR'lar

- PR #8 birleşince: sahte Çöp Sepeti klasörüyle taşıma, geri alma, isim çakışması, iptal ve disk bağlantısının kesilmesi.
- Gerçek disk haritası motoru gelince: uydurma klasör ağacıyla ölçüm.
