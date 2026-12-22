# Arın | Disk haritası ve kullanım analizi

**Durum** · Mimari ve ortak model onaylandı · Kod içermez

Bu belge interaktif petek haritasının veri kaynağını tanımlar: sandbox içinde neyin güvenilir biçimde ölçülebildiği, ölçülemeyenin nasıl gösterileceği ve arayüzle paylaşılan veri modeli.

## 1. Özet

- **Yeni izin olmadan başlanabilir.** Kapasite, boş alan, uygulamalar ve `/Library` izin istemeden ölçülür. Ev klasörü için kullanıcının klasör seçmesi gerekir.
- **Toplam her zaman tutar.** Ölçülemeyen alan tahmin edilmez ve başka kategoriye eklenmez; "Ölçülemeyen" diye ayrı bir dilim olur.
- **Temizlik tarayıcısından ayrı bir motor.** Temizlik tarayıcısı aday arar ve bazı yerlere bilerek girmez. Harita her şeyi ölçer, hiçbir şey önermez.
- **Yalnız okur.** Dosya açmaz, taşımaz, silmez, iCloud'dan indirme başlatmaz. Sonuç diske yazılmaz.

## 2. Sandbox içinde neye erişebiliyoruz

Aşağıdakiler, `scripts/Arin.entitlements` ile imzalanmış geçici bir deneme uygulamasıyla, klasör seçilmeden ölçüldü (macOS 26, Apple silicon, tek makine).

| Veri | Sonuç |
| --- | --- |
| Kapasite, boş alan, temizlenebilir alan, birim UUID'si | Okunuyor |
| Birim başına kullanılan alan (`ATTR_VOL_SPACEUSED`): sistem, veri, VM, Preboot, Update | Okunuyor |
| `/Applications` | Okunuyor. Yaklaşık 800 bin öğe 16 saniyede; 5 öğe reddedildi |
| `/Library` | Büyük ölçüde okunuyor; `/Library/Caches` gibi bazı alt klasörler reddedildi |
| `/System/Applications` | Okunuyor |
| `/Users`, ev klasörü, `~/Library`, `/Users/Shared` | Listelenemiyor |
| `/opt`, `/opt/homebrew`, `/usr/local`, `/private/var` | Listelenemiyor |

Listelenemeyen klasörün kendi metadata'sı (`lstat`) okunabiliyor, ama içindekilerin boyutu bilinemiyor.

**Henüz doğrulanmadı.** Kodlamadan önce test hesabında denenecek:

1. Ev klasörü seçildiğinde Masaüstü, Belgeler ve İndirilenler için macOS ayrıca izin soruyor mu, reddedilirse ne dönüyor?
2. `~/Library` içindeki Mail, Mesajlar, Safari, `Containers` ve Çöp Sepeti'nden hangileri kapalı kalıyor? (Çöp Sepeti sandbox'sız denemede de reddedildi.)
3. Kullanıcı `/` seçerse `/opt` ve `/private/var` okunabiliyor mu?

Sonuç ne olursa olsun model değişmez: reddedilen yer "erişilemedi" olarak işaretlenir.

## 3. İzin seçenekleri

| Seçenek | Kazanç | Bedel | Öneri |
| --- | --- | --- | --- |
| **A. Mevcut izinler** | Uygulamalar ve `/Library` otomatik; ev klasörü klasör seçimiyle | Klasör her açılışta yeniden seçilir | **İlk sürüm** |
| **B. `bookmarks.app-scope`** | Seçilen klasör hatırlanır | Yeni entitlement. Geri alma kayıtları için de gerekiyor (geçmiş mimarisi, 6.1) | Sonraki adım, birlikte karar |
| **C. Tam Disk Erişimi** | Korunan klasörlerin bir kısmı | Kullanıcı Sistem Ayarları'ndan verir. Sandbox sınırını ne kadar genişlettiği doğrulanmadı | Şimdilik istemeyelim |
| **D. Geçici istisna (`temporary-exception`, `/` salt okunur)** | Klasör seçmeden geniş okuma | "En az yetki" ilkesini bozar, App Store'da kabulü zor | Hayır |

Harita için `user-selected.read-only` yeterlidir. PR #8'deki `read-write` izninden yararlanmaz.

## 4. Diskin hesabı

Petekte gösterilen parçalar kapasiteyi tam doldurmalıdır:

```
kapasite = boş alan + sistem + ölçülen kategoriler + ölçülemeyen
```

| Parça | Kaynak |
| --- | --- |
| **Boş alan** | `volumeAvailableCapacity`. Ana ekran ve bal kavanozuyla aynı değer; temizlenebilir alan ayrıca verilir |
| **Kullanılan** | `kapasite − boş alan` |
| **Sistem** | Veri birimi dışındaki sistem, VM, Preboot ve Update birimlerinin kullandığı alan. Taranmaz, birim bilgisinden okunur |
| **Ölçülen kategoriler** | Taranan dosyaların diskte kapladığı alan |
| **Ölçülemeyen** | Geri kalan: seçilmemiş ya da reddedilmiş klasörler, yerel anlık görüntüler, dosya sistemi kayıtları |

- **"Ölçülemeyen" bir hatadır denmez.** Nedenleri tek tek ayıramayız. Bildiğimiz, hangi klasörlerin erişilemediği; boyutlarını bilmeyiz ve uydurmayız.
- **Ölçülen toplam kullanılanı aşabilir.** En olası neden APFS'te kopyalanan dosyalardır (clone): aynı blokları paylaşırlar ama her biri tam boyut bildirir. Tarama sırasında değişen dosyalar da buna yol açabilir ve neden kesin olarak belirlenemez. Bu durumda "ölçülemeyen" 0 olur, fazlalık `sharedExcess` alanında verilir. Arayüz kesin konuşmaz, yalnız "bazı dosyalar alan paylaşıyor olabilir" der.
- **Harici diskler:** İlk sürüm yalnız başlangıç diskini kapsar.

## 5. Çift sayımı önleme

| Durum | Kural |
| --- | --- |
| Sabit bağlantılar | `aygıt:inode` ile bir kez sayılır. İlk rastlanan klasöre yazılır, diğerlerinde `linkedElsewhere` işaretlenir. Kararlı olması için gezinme sırası ada göredir |
| İç içe seçilen klasörler | Üst klasör kalır, içteki ayrı kök olmaz |
| Aynı klasöre iki yol | `/Applications` ile `/System/Volumes/Data/Applications` aynı `aygıt:inode` değerini veriyor; klasör bir kez gezilir. `/System/Volumes` ve `/Volumes` altına hiç girilmez |
| Sistem birimi | `/` ve veri birimi aynı aygıt numarasını bildiriyor. Bu yüzden yalnız aygıt karşılaştırması yetmez: `/System`, `/usr`, `/bin` ve `/sbin` taranmaz, sistem payında sayılır (`/usr/local` veri birimindedir) |
| Sembolik bağlantılar | İzlenmez |
| Klasör boyutu | Kendi dosyaları ile alt klasörlerinin toplamıdır; kökten toplarken yalnız kökler toplanır |

Sistem payı ile sistem yollarının birbirini tam karşıladığı, uygulama aşamasında bir testle değil elle karşılaştırmayla doğrulanacak.

## 6. Boyutlar ve iCloud

- **`logicalSize`:** Dosyanın içeriğinin boyutu. **`allocatedSize`:** diskte kapladığı alan. Petek ve sıralama `allocatedSize` kullanır.
- **iCloud'da duran dosyalar:** Mantıksal boyutları büyük, diskte kapladıkları alan sıfıra yakındır. `cloudOnly` olarak işaretlenir.
- **İndirme başlatmama:** Henüz indirilmemiş (dataless) bir klasörü listelemek içeriğini getirtebilir. Bu bayrağı taşıyan klasörlere girilmez.

## 7. Kategoriler

Onaylı tasarımdaki dört kategori korunur. İki yeni dilim gerekir: **Sistem** ve **Ölçülemeyen**. Renkleri arayüz ekibi belirler.

| Kategori | Kural (ilk eşleşen geçerli) |
| --- | --- |
| `developer` | `~/Library/Developer`, `/Library/Developer`, `node_modules`, `.build`, `DerivedData`, `.git`; seçilmişse `/opt/homebrew`; elle eklenen projeler |
| `applications` | `/Applications`, `~/Applications`, herhangi bir yerdeki `.app` |
| `documents` | Masaüstü, Belgeler, İndirilenler, Resimler, Filmler, Müzik |
| `other` | Kalan her şey (`~/Library` ve `/Library` dahil) |

- Klasör, kendi kuralı yoksa üst klasörün kategorisini alır. Belgeler içindeki bir projenin `node_modules` klasörü geliştirici sayılır, projenin kalanı belge olarak kalır.
- Bu kategoriler `ScanCategory` ile aynı şey değildir. O enum temizlik adaylarını sınıflandırır; birleştirmek iki tarafı da bozar.
- Kategori, temizlik önerisi anlamına gelmez.

### Korunan klasörler

- `isProtected`, kullanıcının koruma listesindeki klasörlerle yerleşik korumalarda (`.git`, sanal makineler, `.docker`, Mail arşivi) `true` olur.
- Boyutu ölçülür, toplamlara girer ve bütünüyle kendi kategorisine yazılır. İçindeki geliştirici klasörü ayrıca ayrıştırılmaz.
- Alt öğeleri modele hiç konmaz: `childCount` 0'dır, `children(of:)` boş döner. İçindeki erişim sorunları `issues` içinde korunan klasörün kendi konumuyla görünür; klasör `partial` olur.

## 8. Ortak veri modeli

```swift
enum DiskCategory: String, CaseIterable, Sendable {
    case applications, documents, developer, other
}

struct DiskSize: Hashable, Sendable {
    var logical: Int64
    var allocated: Int64
}

struct DiskMapRequest: Sendable {
    var folders: [URL] = []       // Kullanıcının seçtikleri. /Applications ve /Library her zaman eklenir.
    var projects: [URL] = []
    var excluded: [URL] = []      // Koruma listesi, bkz. karar 3
}

/// Kapasiteyi tam dolduran özet.
struct DiskSummary: Sendable {
    let volumeID: String?
    let volumeName: String
    let capacity: Int64
    let available: Int64          // boş alan
    let purgeable: Int64          // bilgi; `available` içinde değil
    let system: Int64
    let categories: [DiskCategory: DiskSize]
    let unmeasured: Int64         // hiçbir zaman negatif değil
    let sharedExcess: Int64       // > 0 ise alan paylaşımı olabilir, neden kesin değil
    var used: Int64 { capacity - available }
}

struct DiskNode: Identifiable, Hashable, Sendable {
    struct ID: Hashable, Sendable { let rawValue: Int }   // yalnız bu harita içinde geçerli

    enum Kind: Sendable {
        case folder
        case package              // .app, .photoslibrary: tek öğe olarak gösterilir
        case file
        case smallFiles           // ayrı satır olmayan küçük dosyaların toplamı
    }

    enum Access: Sendable {
        case complete
        case partial              // içinde erişilemeyen yer var; boyut en az bu kadar
        case denied               // listelenemedi; boyut bilinmiyor
    }

    let id: ID
    let parentID: ID?
    let name: String
    let location: URL?            // smallFiles için nil
    let kind: Kind
    let category: DiskCategory
    let size: DiskSize            // alt öğeler dahil
    let itemCount: Int
    let childCount: Int
    let access: Access
    let isProtected: Bool         // true ise alt öğeleri sunulmaz
    let cloudOnly: Bool
    let linkedElsewhere: Bool
}

/// Bir kategorinin en üst klasörlerinden biri.
struct DiskCategoryEntry: Identifiable, Hashable, Sendable {
    let node: DiskNode            // node.size: klasörün toplam boyutu
    let categorySize: DiskSize    // yalnız bu kategoriye ait kısmı
    var id: DiskNode.ID { node.id }
}

/// Biten ya da iptal edilen analizin değişmez sonucu.
struct DiskMap: Sendable {
    enum Completion: Sendable { case completed, cancelled, failed }

    let id: UUID
    let takenAt: Date
    let summary: DiskSummary
    let completion: Completion
    let issues: [ScanIssue]                                   // erişilemeyen yerler

    var roots: [DiskNode] { get }
    func node(_ id: DiskNode.ID) -> DiskNode?
    func path(to id: DiskNode.ID) -> [DiskNode]               // kökten öğeye, gezinme çubuğu için
    func children(of id: DiskNode.ID, limit: Int) -> [DiskNode]   // büyükten küçüğe
    func top(in category: DiskCategory, limit: Int) -> [DiskCategoryEntry] // `categorySize`a göre
}

struct DiskMapProgress: Sendable {
    let processedItems: Int
    let summary: DiskSummary      // o ana kadar ölçülen; petek canlı dolabilir
    let currentRoot: String?      // kök klasörün adı, tam yol değil
    let elapsed: Duration
}

enum DiskMapEvent: Sendable {
    case progress(DiskMapProgress)
    case finished(DiskMap)        // her zaman son olay
}

protocol DiskMapEngine: Sendable {
    func start(_ request: DiskMapRequest) -> DiskMapSession
}

final class DiskMapSession: Sendable {
    let events: AsyncStream<DiskMapEvent>     // tek dinleyici
    var map: DiskMap { get async }
    func cancel() async
}
```

Arayüzü ilgilendiren kurallar:

- **`denied` öğede boyut 0 gelir, ama "0 GB" yazılmaz.** "Erişilemedi" gösterilir.
- **`partial` öğede** boyut "en az" diye sunulur.
- **Kategori görünümü ile klasör görünümü farklı toplam verebilir.** `top(in:)` ikisini ayrı verir: `node.size` klasörün toplamı, `categorySize` yalnız o kategorinin payıdır. Belgeler'deki `node_modules` ilkine girer, ikincisine girmez. Bir kategorideki bütün `categorySize` değerlerinin toplamı `summary.categories` değerine eşittir.
- **Yüzde verilmez.** Toplam iş baştan bilinmiyor. İlerleme, ölçülen boyut ve öğe sayısıyla gösterilir.
- **Kimlikler kalıcı değildir.** Yeniden taramada seçimi korumak için `location` kullanılır.
- **Petek hücreleri** `summary` değerlerinden kapasiteye orantılı dağıtılır. `sharedExcess > 0` ise kategoriler `used − system` toplamına ölçeklenir; listede ölçülen boyut yazılır.

## 9. Çalışma biçimi

- **Gezinme:** Tek görev, `lstat` ile yalnız metadata. Temizlik tarayıcısı her öğede aktöre uğruyor; milyonlarca öğede pahalı olduğu için burada sayaçlar yerelde tutulur ve ilerleme en fazla 100 ms'de bir gönderilir.
- **Bellek:** Bütün klasörler tutulur. Dosyalardan yalnız her klasörün en büyükleri ve 10 MB üstü olanlar ayrı satır olur, kalanı `smallFiles` altında toplanır. Eşik ölçümle ayarlanacak.
- **İptal:** Her klasörde denetlenir. Sonuç `cancelled` olarak gelir, ölçülen kısım kullanılabilir, kalan alan `unmeasured` içinde kalır.
- **Tarama sırasında değişen dosyalar:** Kaybolan öğe atlanır. Boş alan taramanın sonunda yeniden okunur.
- **Gizlilik:** Harita yalnız bellektedir. Yollar günlüğe, geçmişe ya da hata raporuna yazılmaz.
- **Temizlikle ilişki:** Haritadan doğrudan temizlik başlatılmaz. Kullanıcı bir klasörü Akıllı Tarama'da açabilir; öneri ve koruma kuralları orada uygulanır.

## 10. Test planı

| Alan | Senaryo |
| --- | --- |
| Hesap | Parçalar her durumda kapasiteyi verir; kopyalar yüzünden fazla ölçüm; iptal edilmiş tarama |
| Çift sayım | Aynı ve farklı kökte sabit bağlantı; iç içe seçim; bir klasöre iki yoldan ulaşma; sembolik bağlantı döngüsü |
| Erişim | Okunamayan klasör `denied`, üstleri `partial`; hepsi `issues` içinde |
| Hiyerarşi | Klasör boyutu alt öğelerin toplamıdır; `smallFiles` ile toplam değişmez; sıralama |
| Kategori | İlk eşleşen kural, üstten devralma, belge içinde geliştirici klasörü |
| İptal ve ilerleme | Ortada iptal; ilerleme hiç geri gitmez; `finished` tek ve son olay |
| Salt okuma | Tarama öncesi ve sonrası ağacın metadata'sı aynı (erişim zamanı hariç) |

Testler yalnız geçici dizinde yapay dosyalarla çalışır.

## 11. Önerilen PR'lar

1. **Model ve örnek motor:** Tipler ve onaylı tasarımdaki 512 / 384 / 128 GB verisini üreten `SampleDiskMapEngine`. Senaryolar: normal, erişim reddedilmiş, korunan klasör, iptal edilmiş analiz, ölçülemeyen alan ve olası alan paylaşımı. Arayüz bununla başlayabilir.
2. **Gerçek motor:** Gezinme, hesap, kategoriler, testler. Öncesinde bölüm 2'deki test hesabı denemesi.
3. **Kalıcı klasör izni:** Seçenek B onaylanırsa, geri alma kayıtlarıyla ortak.

## 12. Kararlar

1. **İzin:** İlk sürüm mevcut izinlerle çıkar; klasör her açılışta seçilir.
2. **Dilimler:** Peteğe "Sistem" ve "Ölçülemeyen" eklenir.
3. **Korunan klasörler:** Ölçülür, içleri açılmaz (bölüm 7).
4. **İptal edilen analiz:** Kısmi sonuçlarla gösterilir.
5. **`/Library`:** "Diğer" kategorisinde kalır; `/Library/Developer` geliştirici sayılır.

Gerçek motor, bölüm 2'deki izin denemeleri test hesabında tamamlanınca başlar.
