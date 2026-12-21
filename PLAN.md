# Arın | macOS disk temizliği ve depolama yönetimi

*Küçük bir arı, büyük bir temizlik.*

**arin-mac** · MIT · Ücretsiz, reklamsız ve gönüllü bağış destekli · Türkçe, İngilizce ve Almanca

**Ürün hedefi**
Kullanıcı, hangi dosyanın neden yer kapladığını ve kaldırırsa ne olacağını tek ekranda anlayabilsin. Seçimlerini inceleyip onayladıktan sonra desteklenen öğeleri Çöp Sepeti’ne taşıyabilsin.

**Bugünkü durum**
Arın’ın dokuz ekranı onaylandı. Arın’ın SwiftUI ana ekranı gerçek disk kapasitesini gösteriyor. Tema ve Bız ayarları çalışıyor. Tarama ve diğer araçlar bu aşamada görsel önizleme sunuyor. Sade önceki prototiptir. Intel ve Apple Silicon hedefleniyor. macOS 14 önerilen alt sınır. Sistem efektleri için uyumluluk ve cihaz testleri yapılacak.

### Tasarım değerlendirmesi

| Ekran | Tasarım kararı | Durum |
| --- | --- | --- |
| Ana ekran · [Koyu](docs/concepts/A2-dark.png) · [Açık](docs/concepts/A2.png) | Solda disk özeti ve tarama düğmesi, sağda büyüteçli Bız, altta yüzen menü | A2 onaylandı |
| [Akıllı Tarama](docs/concepts/scan-dark.png) | Kategori, ilerleme, taranan öğe sayısı, geçen süre, duraklatma ve durdurma | Onaylandı |
| [Tarama sonuçları](docs/concepts/results-dark.png) | İki düşük riskli önbellek önceden seçili. Gözden geçirme adımında kullanıcı karar verir. | Onaylandı |
| [Disk haritası](docs/concepts/map-dark.png) | Petek ve kategori listesi aynı seçimi gösterir. Seçilen kategori ayrıntılı incelemeye açılır. | Onaylandı |
| [Bız ayarları](docs/concepts/biz-settings-dark.png) | Hareket, görünürlük ve ses ayrı kontrol edilir. Varsayılan hareket düzeyi Canlı. | Onaylandı |
| [Koruma](docs/concepts/protection-dark.png) | Kişisel listeye klasör eklenebilir. Kilitli yerleşik korumalar ayrı gösterilir. | Onaylandı |
| [Geçmiş](docs/concepts/history-dark.png) | Bal kavanozlu Bız, ölçülen boş alan artışını gösterir. Çöp Sepeti’nde olduğu doğrulanan öğeler için geri alma sunulur. | Onaylandı |
| [Uzman modu](docs/concepts/expert-dark.png) | Arama, konum, boyut, yeniden kurulum uyarısı ve Finder kısayolu. Geliştirici klasörleri elle seçilir. | Onaylandı |
| [Menü çubuğu](docs/concepts/menu-dark.png) | Arı ve boş alan göstergesi, tarama, disk haritası ve ayarlara hızlı erişim. Taşıma onayı ana pencerede verilir. | Onaylandı |

**Geçmiş** günlük boş alan değişimini ve son işlemleri gösterir. Haftalık ve aylık grafikler kapsam dışında kalır.

**Proje keşfi** iki yöntemi birlikte destekler. Kullanıcı proje klasörünü elle ekleyebilir veya izin verdiği dizinlerde otomatik keşfi çalıştırabilir. Aynı proje yalnızca bir kez listelenir. Koruma listesi her iki yöntemde de geçerlidir. Bulunan projeler temizlik için otomatik seçilmez.

**Uzman modu metin notu** — Görseldeki “3 proje” ifadesi uygulamada “3 öğe” olacak. DerivedData birden fazla projeye ait dosyalar içerebilir. Bir satırı incelemek o öğeyi temizlik için seçmez.

**Petek renkleri** kategorilere göre sabittir. Uygulamalar mavi, Belgeler mor, Geliştirici turkuaz, Diğer turuncu ve Boş alan gri görünür. Sistem vurgu rengi değişse de kategori eşleşmeleri korunur. Seçim, petekte belirgin bir kontur ve listede vurgulu satırla da gösterilir.

Taslaklardaki veriler örnektir. Diskin 512 GB kapasitesinin 384 GB’ı kullanımda, 128 GB’ı boştur. Görseldeki petek sayıları temsilidir. Uygulamada hücreler kapasiteye göre orantılı dağıtılacak. Tarama yüzdesi yalnızca toplam iş miktarı biliniyorsa gösterilecek.

Logo, arı kanatlarının oluşturduğu stilize bir A olacak. Sistem teması ve vurgu rengi izlenecek. Liquid Glass desteklenmeyen sürümlerde yerel macOS malzemeleri kullanılacak. Saydamlığı ve hareketi azaltma tercihleri gözetilecek.

**Standart mod** günlük kullanım için kısa önerileri ve tahmini boyutları gösterir. **Uzman modu** yol, eşleşen kural, proje işaretleri ve yeniden oluşturma maliyetini açar. İki mod aynı koruma kurallarına uyar.

**Bız** taramada büyüteç, temizlikte fırça, korumada kalkan taşır. Kişiliği seçilebilir, sessize alınabilir veya gizlenebilir. Uyarılar maskot gizlendiğinde de okunur. Özelleştirilebilir menü çubuğunda varsayılan olarak arı ve boş disk alanı görünür.

**Bal kavanozu** temizlik sonrası yeniden ölçümde boş alan arttığında görünür. Geçmiş ekranında aynı gün aynı birimdeki ilk ve son ölçüm karşılaştırılır. Örneğin 115,6 GB’tan 128 GB’a çıkıldığında Bız “Bugün boş alanın 12,4 GB arttı!” der. Çöp Sepeti’ne taşınan öğelerin boyutları bu sayıya eklenmez. Ölçüm eksikse veya artış yoksa kutlama yapılmaz. Hareket ve görünürlük tercihleri geçerlidir.

### Ayarlar → Bız → Hareket düzeyi

[Koyu tema ayarları](docs/concepts/biz-settings-dark.png) · Onaylandı

Varsayılan hareket düzeyi **Canlı**. Kullanıcı dört düzey arasından seçim yapabilir.

| Düzey | Davranış |
| --- | --- |
| Kapalı | Bız ekranda sabit kalır. İşlem değişince ilgili simge ve metin animasyonsuz güncellenir. |
| Sakin | İşlem başlangıcında ve bitişinde kısa tepkiler verir. Beklerken sabit kalır. |
| Canlı | Tararken büyüteci hareket ettirir, duraklatıldığında bekler, sonuçlar geldiğinde tepki verir. |
| Etkileşimli | Canlı düzeyine ek olarak işaretçi yaklaştığında ve Bız’a tıklandığında tepki verir. |

Hareket, ses ve görünürlük birbirinden bağımsızdır. Değişiklikler hemen önizlenir ve yerel olarak saklanır. macOS’ta Hareketi Azalt açıldığında ekrandaki hareketler durur. Ayar kapatıldığında kayıtlı düzey yeniden uygulanır.

### Kararlaştırılan özellikler ve önerilen öncelikler

| Özellik | Davranış | Önerilen aşama |
| --- | --- | --- |
| Etkileşimli petek haritası | Hücrelerin temsil ettiği kategori, boyut ve klasörler seçilerek incelenir. Aynı bilgi liste olarak da sunulur. | Analiz |
| Bız’ın önerileri | Her öneride neden, olası etki ve beklenen boyut yer alır. | Analiz |
| Koruma listesi | Kullanıcı dosya ve klasörleri hariç tutabilir. Yerleşik korumalar önceliklidir. | Analiz |
| Unutulan büyük dosyalar | Yaş ve boyut filtreleriyle yalnızca incelenir. Eski olmak silme gerekçesi sayılmaz. | Analiz |
| Temizlik geçmişi | Yerelde tarih, kategori, durum ve boyut tutulur. Geçmiş kullanıcı tarafından silinebilir. | Kontrollü taşıma |
| Çöp Kutusu üzerinden geri alma | Öğe hâlâ bulunabiliyorsa özgün konumuna dönmesi sağlanır. İsim çakışmasında üzerine yazılmaz. | Kontrollü taşıma |
| Proje temizliği | DerivedData, node_modules ve .build için proje ve bağımlılık işaretleri doğrulanır. Yeniden kurulum gerekçesi gösterilir. | Uzman araçları |
| Düşük alan bildirimi | İzin ve kullanıcı eşiğiyle çalışır. Bildirim kendiliğinden tarama başlatmaz. | Tercihler |
| Sessiz ve isteğe bağlı tarama | Kullanıcının açtığı kapsamda analiz yapılır. Arka planda taşıma yapılmaz. | Tercihler |
| Topluluk kuralları | Bildirimsel kural biçimi, örnek veri ve koruma testleri gerekir. Keyfî betik çalıştırılmaz. | Genişletme |

**Çevrimdışı kullanım** tüm temel işlevler için korunur. Yapay zekâ başlangıçta kapalıdır. İsteyen kendi API anahtarını kullanabilir. Önerilen uygulama anahtarı Keychain’de tutar, gönderilecek alanları önce gösterir ve açık izin olmadan dosya bilgisi paylaşmaz.

## 1. Kullanıcı yolculuğu

| Ekran | Kullanıcının kararı | Uygulamanın davranışı |
| --- | --- | --- |
| Ana ekran | Hangi klasörleri inceleyeceğim? | Disk durumunu ve Bız’ı gösterir. “Akıllı Tarama” ilk kullanımda kapsam ve erişim seçimini açar. |
| Tarama | Bekleyecek miyim, durduracak mıyım? | İncelenen öğe sayısı, geçerli klasör ve “Durdur” görünür. Tamamlanmayan sonuçlardan işlem yapılamaz. |
| Sonuçlar | Hangi öğeler ilgimi çekiyor? | Yalnızca doğrulanmış düşük riskli adayları otomatik seçer. “Önerilen” etiketi ve “Tüm seçimleri kaldır” sunar. Diğer adaylar elle seçilir. |
| Ayrıntı | Bu öğeyi kaldırmanın etkisi ne? | Tam yol, boyut, son değişiklik, eşleşen kural, yeniden indirme veya yeniden derleme ihtiyacı gösterilir. |
| Korunanlar | Neden seçemiyorum? | Gerekçe ve varsa ilgili uygulamada yönetme yolu gösterilir. Seçim kutusu yoktur. |
| Gözden geçirme | Listeyi onaylıyor muyum? | Filtre dışında kalanlar dahil tüm seçimler, hedef birim ve tahmini toplam görünür. “Vazgeç” seçimi korur. Her taşıma için açık onay gerekir. |
| Sonuç | Ne değişti? | Başarılı, atlanan ve başarısız öğeleri ayrı gösterir. Boş alanı yeniden ölçer. “Çöp Sepeti’ni aç” ve “Yeniden ölç” sunar. |

**Örnek kullanım**
Kullanıcı bir derleme çıktısı ile bir disk kalıbı seçer. Kategori değiştirince alt çubuk iki öğenin toplamını korur. İncelemede disk kalıbının hâlâ gerekli olduğunu fark edip seçimden çıkarır. Derleme klasörü arada değiştiyse uygulama onu atlar, nedenini gösterir ve yeniden tarama önerir.

## 2. İlk sürümün sınırları

Önce salt okunur analiz yayımlanacak. Gerçek taşıma desteği, her kural kendi testlerini geçtikçe açılacak. Bir klasörün büyük olması tek başına seçim hakkı vermez.

| Veri | v0.1 analiz | v0.2 işlem sınırı |
| --- | --- | --- |
| İndirilenler | Kullanıcının seçtiği klasörün en üst düzeyindeki .dmg ve .pkg dosyalarını listele | Yalnızca tek tek seçilen normal dosyalar. Bağlı veya kullanım durumu belirsiz kalıpları atla. |
| Xcode | Bilinen DerivedData yapısındaki Build dizinlerini ölç | Xcode ve ilgili derleme süreçleri kapalıysa doğrulanmış Build içeriğini öner. Archives, kaynak kod ve proje dizinleri hariç. |
| Uygulama önbellekleri | İzin verilen konumları uygulamaya göre grupla | Yalnızca sürümle gelen, test edilmiş kurallardaki geçici alt dizinler. Sahip uygulama açıksa veya sahiplik belirsizse işlemi engelle. |
| Sanal makineler, posta, Docker, Git yedekleri | İzin kapsamındaysa paket veya üst klasör boyutunu göster | Korunanlar. İçerik temizliği yapılmaz. |
| Containers, Application Support, fotoğraf arşivleri, bulut klasörleri | Korunan kökleri işaretle, içerik taramasını durdur | Toplu işlem yok. Çevrimdışı dosyaları indirme. |
| Sistem dosyaları, APFS anlık görüntüleri, harici ve ağ diskleri | İlk sürümün kapsamı dışında | İşlem yok. |

Arka planda otomatik temizlik, Çöp Sepeti’ni boşaltma, RAM temizleme, uygulama kaldırma ve yinelenen dosya silme ilk sürüme girmeyecek. Geliştirici araçları için ilk genişletme adayları Homebrew ve paket yöneticilerinin salt okunur raporları.

## 3. Güvenlik ve doğruluk

- **İzinler** — İlk denemede App Sandbox ve sistem klasör seçicisiyle kullanıcı tarafından verilen erişimi doğrula. Gereken klasör okunamıyorsa kapsamı ve nedeni açıkla. Yönetici yetkisi, yardımcı servis ve varsayılan Tam Disk Erişimi talebi yok. Başlangıçta izinleri yalnız oturum süresince tut.
- **Öncelik** — Koruma kuralları her zaman izin kurallarından önce gelir. Seçilen kökün atalarını da denetle. Bilinmeyen yollar, uygulama paketleri, sembolik bağlantılar ve birim sınırları otomatik olarak atlanır.
- **Tekil ölçüm** — Üst klasör ve alt öğelerini iki kez toplama. Aynı birim ve dosya kimliğine sahip sabit bağlantıları tek say. Mantıksal boyutu ve ayrılan alanı ayır. APFS paylaşımları nedeniyle tahmini toplamı garanti edilmiş kazanç olarak sunma.
- **Onay** — Her işlem için dosya kimliği, birim, kapsam, tür, boyut ve değişiklik bilgisi içeren sabit bir seçim listesi oluştur. İşlem anında yol bileşenlerini, izinleri ve kuralları tekrar doğrula. Dizin içeriği değiştiyse veya doğrulama tamamlanmadıysa atla. Dizin doğrulaması güvenilir olana kadar yalnız tekil dosyalara izin ver.
- **Taşıma** — Foundation üzerinden Çöp Sepeti’ne taşı. API başarısızsa kalıcı silmeye geçme. İptalde kalan işleri durdur, tamamlananları raporla. Aynı adlı öğeler için dönen gerçek hedefi kullan. Çöp Sepeti boşaltılmışsa geri alma sözü verme.
- **Ölçüm** — “Seçilen boyut”, “Çöp Sepeti’ne taşınan” ve “Boş alan değişimi” ayrı değerlerdir. Aynı birimde aynı kapasite ölçümünü işlemden önce ve sonra kullan. Sonucu sıfır veya negatifse olduğu gibi göster. Ölçüm alınamazsa “Ölçülemedi” yaz.
- **Gizlilik** — Analiz için metaveri kullan. Telemetri toplama. Yerel geçmişte geri alma için gerekli konum bilgilerini özetlerden ayrı ve korumalı tut. Geçmiş silindiğinde ilişkili kayıtları kaldır. Hata raporlarında yolları ve kullanıcı adını maskele. Depoda yalnız sentetik test verisi ve örnek ekranlar kullan.

## 4. Teknik yapı

Swift ve SwiftUI ile tek macOS uygulaması. Swift Package Manager ile başla. İzin ve dağıtım denemesi için Xcode uygulama hedefi ekle. İlk aşamada dış bağımlılık gerekmiyor.

| Bileşen | Sorumluluk |
| --- | --- |
| App / SwiftUI | Görünüm, seçili kimlikler ve durum geçişleri. Demo ve gerçek veri kaynaklarını ayrı tutar. |
| ScanEngine | Dosya sistemi metaverisini ana iş parçacığı dışında, sınırlı eşzamanlılıkla okur. İptal ve kısmi hata bildirir. |
| RuleEngine | Her öğe için korunan, yalnız inceleme veya taşınabilir kararı ve gerekçe döndürür. |
| SelectionPlan | Kimlikleri tekilleştirir, çakışan alt yolları çıkarır ve onaylanan seçimlerin anlık kopyasını tutar. |
| TrashService | Kuralları yeniden uygular, taşıma sonucunu öğe bazında döndürür. Testlerde sahte servis kullanır. |
| VolumeMetrics | Birim kapasitesi ve kullanılabilir alanı bayt cinsinden alır. Arayüzde birimleri tutarlı biçimde gösterir. |

## 5. GitHub kilometre taşları

Aşağıdaki sürüm dağılımı öneridir. İlk sürüm kapsamı birlikte netleştirilecek. Süreler temel akışlar için ilk tahminlerdir. Uzman araçları, topluluk kuralları ve isteğe bağlı yapay zekâ ayrı değerlendirilecek.

| Sürüm | İş paketleri | Tamamlanma ölçütü | Tahmin |
| --- | --- | --- | --- |
| Tasarım | Dokuz ekran ve Bız’ın davranışları | Geçmiş görünümü, elle proje ekleme ve izinli dizinlerde otomatik keşif kararlaştırıldı. | Onaylandı |
| v0.1 · Analiz | 01 İzin deneyi, 02 tarayıcı, 03 tekil sayım, 04 filtreleme ve Finder | Seçilen test ağacı doğru ölçülür. Yetki reddi ve iptal görünür. Yazma işlemi yoktur. | 5–7 gün |
| v0.2 · Kontrollü taşıma | 05 kural motoru, 06 seçim doğrulama, 07 Çöp Sepeti, 08 sonuç raporu | Sadece onaylanmış ve değişmemiş test öğeleri taşınır. Kısmi hatalar raporlanır. | 5–8 gün |
| v0.3 · Kullanılabilirlik | 09 Türkçe, İngilizce ve Almanca metinler, 10 koyu görünüm, klavye ve VoiceOver, 11 büyük klasörler | Üç dilde, küçük ekranda ve klavye ile akış tamamlanır. | Yeniden tahmin edilecek |
| v1.0 · Dağıtım | 12 cihaz matrisi, 13 imzalama, 14 belgeler ve sürüm paketi | Temiz bir Mac’te kurulum, ilk açılış, izin reddi ve örnek taşıma sınanır. | 3–5 gün |

**Sıradaki geliştirme işi** salt okunur tarama için izin deneyi. Geçici bir deneme klasöründe ve hedeflenen gerçek konumlarda hangi metaveriye erişildiğini salt okunur biçimde doğrula. Her konum için izin verildi, reddedildi ve sonradan kaldırıldı durumlarını kaydet. İzin modeliyle güvenilir biçimde erişilemeyen kategorileri yalnızca yönlendirme ekranına dönüştür.

## 6. Yayın öncesi testler

- Birim testlerinde kural önceliği, boş seçim, yol sınırı, alt klasör çakışması, kimlik değişimi, aynı adlı dosyalar ve kısmi hata kontrol edilir.
- Entegrasyon testleri geçici dizinde üretilmiş verilerle çalışır. Kullanıcının kişisel dizinleri ve gerçek Çöp Sepeti otomatik testlerde kullanılmaz. Gerçek taşıma testi ayrı bir deneme hesabında yapılır.
- 100 bin öğeli örnek ağaçta tarama süresi ve bellek ölçülür. Pencere yanıt vermeye devam etmeli ve durdurma isteğinden sonra yeni tarama işi başlamamalı.
- Intel ve Apple Silicon için ikili mimarileri doğrula. Desteklenen en eski sürümde ve güncel macOS’ta kurulum ve kullanım testi yap. Cihazda denenmeyen kombinasyonları açıkça işaretle.
- Kritik yayın engelleri arasında korunan öğenin seçilebilmesi, izin dışına çıkma, beklenmeyen kalıcı silme ve başarısız işlemi başarılı gösterme yer alır.

## 7. Açık kaynak yayını

1. İlk tasarım ve prototip kaydını [arin-mac](https://github.com/mwerrtt/arin-mac) deposunda [MIT lisansıyla](LICENSE) paylaş. Uygulama dağıtımından önce benzersiz paket kimliğini belirle.
2. README’deki destek bilgilerini ve ekran görüntülerini her sürümde güncelle. CONTRIBUTING.md içinde yeni temizlik kuralları için örnek veri, risk açıklaması ve ters durum testi iste.
3. SECURITY.md içinde özel bildirim kanalını tanımla. Hata şablonunda ham sistem günlükleri veya kişisel dosya yolları isteme.
4. GitHub Actions üzerinde her pull request için macOS derlemesi ve testleri çalıştır. İmza anahtarlarına yalnızca korunan sürüm iş akışı erişsin.
5. İlk aşamada kaynaktan çalıştırmayı destekle. Genel kullanıma hazır uygulama için Universal 2 paketi oluştur, Developer ID ile imzala, Apple noter onayını tamamla, temiz cihazda doğrula. GitHub Releases sayfasına sürüm notları, paket ve SHA-256 özeti ekle.

### Teknik başvuru

Apple’ın [App Sandbox dosya erişimi](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox), [Çöp Sepeti API’si](https://developer.apple.com/documentation/foundation/filemanager/trashitem%28at%3Aresultingitemurl%3A%29) ve [kullanılabilir kapasite](https://developer.apple.com/documentation/foundation/urlresourcevalues/volumeavailablecapacity) belgeleri izin ve dosya işlemleri için temel alınacak. Dağıtımda [Universal uygulama derleme](https://developer.apple.com/documentation/apple-silicon/building-a-universal-macos-binary) ve [noter onayı](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) yönergeleri izlenecek.
