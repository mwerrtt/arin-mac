import SwiftUI

struct ContentView: View {
    @State private var demo = Demo()
    @State private var section = SectionID.overview
    @State private var detail: Entry?
    @State private var reviewing = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    if section == .overview { disk }
                    items
                    Spacer(minLength: 0)
                }.padding(.horizontal, 32).padding(.top, 28)
                footer
            }.background(Color.mist)
        }
        .frame(minWidth: 940, minHeight: 740)
        .foregroundStyle(Color.ink)
        .buttonStyle(.plain)
        .environment(\.colorScheme, .light)
        .sheet(item: $detail) { item in
            VStack(alignment: .leading, spacing: 16) {
                Text(item.name).font(.title2.bold())
                Text(item.path).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                Text(item.note).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Text(sizeLabel(item.tenthsGB)).bold()
                    Spacer()
                    Button("Kapat") { detail = nil }.keyboardShortcut(.cancelAction)
                    if !item.locked {
                        Button(demo.selected.contains(item.id) ? "Seçimden çıkar" : "Seçime ekle") {
                            demo.toggle(item.id)
                            detail = nil
                        }.keyboardShortcut(.defaultAction)
                    }
                }
            }.padding(28).frame(width: 480).tint(.pine)
        }
        .sheet(isPresented: $reviewing) { review }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: "leaf.fill").font(.system(size: 22))
                    .foregroundStyle(Color(hex: 0x123B38)).frame(width: 38, height: 38)
                    .background(Color(hex: 0x92E6BC), in: RoundedRectangle(cornerRadius: 12))
                Text("Sade").font(.system(size: 26, weight: .bold, design: .rounded))
            }.padding(.leading, 10).padding(.bottom, 35)
            ForEach(SectionID.allCases) { tab in
                if tab == .cache || tab == .protected {
                    Text(tab == .cache ? "KATEGORİLER" : "GÜVENLİK")
                        .font(.system(size: 10, weight: .semibold)).tracking(1.4)
                        .foregroundStyle(Color(hex: 0xA2BFB9)).padding(.leading, 13).padding(.top, 26).padding(.bottom, 6)
                }
                Button { section = tab } label: {
                    HStack(spacing: 11) {
                        Image(systemName: tab.icon).frame(width: 20)
                        Text(tab.rawValue)
                        Spacer()
                    }.font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 12).frame(height: 41)
                    .foregroundStyle(section == tab ? Color(hex: 0xABF2D3) : .white.opacity(0.88))
                    .background(section == tab ? Color(hex: 0x23534E) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }
            }
            Spacer()
            Divider().overlay(.white.opacity(0.18))
            Button {
                demo = Demo()
                section = .overview
            } label: {
                Label("Demoyu sıfırla", systemImage: "arrow.counterclockwise")
                    .padding(.leading, 12).padding(.top, 15)
            }.foregroundStyle(.white.opacity(0.85))
        }.padding(.horizontal, 16).padding(.vertical, 30)
        .frame(width: 211).frame(maxHeight: .infinity)
        .foregroundStyle(.white).background(Color(hex: 0x102F30))
    }

    private var header: some View {
        HStack {
            Text(section.rawValue).font(.system(size: 27, weight: .bold))
            Spacer()
            Label("Örnek veriler", systemImage: "flask")
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color(hex: 0x86511F))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color(hex: 0xFCEED7), in: Capsule())
        }
    }

    private var disk: some View {
        ZStack(alignment: .leading) {
            Landscape()
            VStack(alignment: .leading, spacing: 11) {
                Label("Macintosh HD", systemImage: "internaldrive.fill").font(.system(size: 14, weight: .medium))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("128 GB").font(.system(size: 40, weight: .bold, design: .rounded))
                    Text("boş").font(.system(size: 19, weight: .medium))
                }
                HStack(spacing: 4) {
                    Capsule().fill(Color.pine).frame(width: 200)
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: 67)
                }.frame(height: 9)
                Text("384 GB kullanımda  ·  512 GB toplam").foregroundStyle(Color.muted)
            }.padding(.leading, 28)
        }.frame(height: 184).clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private var items: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(section == .protected ? "Yalnızca görüntüleme" : "İncelenecek öğeler")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                let sum = demo.visible(in: section).map(\.tenthsGB).reduce(0, +)
                Text(sizeLabel(sum)).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.muted)
            }.padding(.top, 5)
            if section == .protected {
                Text("Kalıcı veri içerebilecek bu öğeler temizlik listesine eklenemez.").foregroundStyle(Color.muted)
            }
            VStack(spacing: 0) {
                let entries = demo.visible(in: section)
                if entries.isEmpty {
                    Text("Bu bölümde incelenecek öğe kalmadı.").padding(32).frame(maxWidth: .infinity)
                }
                ForEach(entries) { entry in
                    if entry.id != entries.first?.id { Divider().padding(.horizontal, 18) }
                    row(entry)
                }
            }.background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.ink.opacity(0.09)))
            if demo.inTrash > 0 {
                Label("Simülasyonda Çöp Sepeti’ne taşınan miktar \(sizeLabel(demo.inTrash)). Boş alan değişmedi.",
                      systemImage: "info.circle").foregroundStyle(Color.pine)
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        let selected = demo.selected.contains(entry.id)
        let tint: Color = switch entry.section {
        case .developer: Color(hex: 0x7055B2)
        case .downloads: Color(hex: 0xA65B22)
        case .cache: entry.icon == "globe" ? Color.pine : Color(hex: 0x356CBC)
        default: Color.muted
        }
        return HStack(spacing: 15) {
            if entry.locked {
                Image(systemName: "lock.fill").foregroundStyle(Color.muted).frame(width: 18)
            } else {
                Button { demo.toggle(entry.id) } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5).stroke(selected ? Color.pine : Color(hex: 0xB4C4C2), lineWidth: 1.4)
                        if selected {
                            RoundedRectangle(cornerRadius: 5).fill(Color.pine)
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                        }
                    }.frame(width: 17, height: 17).contentShape(Rectangle())
                }.accessibilityLabel(entry.name).accessibilityValue(selected ? "Seçili" : "Seçili değil")
            }
            Button { detail = entry } label: {
                HStack(spacing: 13) {
                    Image(systemName: entry.icon).font(.system(size: 17)).foregroundStyle(tint)
                        .frame(width: 36, height: 36).background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.name).font(.system(size: 14, weight: .semibold))
                        Text(entry.section.rawValue).font(.system(size: 12)).foregroundStyle(Color.muted)
                    }
                    Spacer()
                    Text(sizeLabel(entry.tenthsGB)).font(.system(size: 14, weight: .medium)).monospacedDigit()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
                }.contentShape(Rectangle())
            }.help("Yolu ve olası etkileri gör")
        }.padding(.horizontal, 19).frame(height: 65)
    }

    private var footer: some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(demo.selected.count) öğe seçildi  ·  \(sizeLabel(demo.total))").font(.system(size: 15, weight: .semibold))
                Text("Demo modunda dosyaların değişmez.").font(.system(size: 12)).foregroundStyle(Color.muted)
            }
            Spacer()
            Button { reviewing = true } label: {
                HStack(spacing: 10) {
                    Text("Seçimi gözden geçir")
                    Image(systemName: "arrow.right")
                }.font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .padding(.horizontal, 19).frame(height: 43)
                .background(demo.selected.isEmpty ? Color.muted : Color.pine, in: RoundedRectangle(cornerRadius: 12))
            }.disabled(demo.selected.isEmpty)
        }.padding(.horizontal, 32).frame(height: 83).background(.white).overlay(alignment: .top) { Divider() }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Seçimi gözden geçir").font(.title2.bold())
            ForEach(demo.review) { item in
                Divider()
                HStack { Text(item.name).bold(); Spacer(); Text(sizeLabel(item.tenthsGB)) }
                Text(item.path).font(.system(.caption, design: .monospaced))
                Text(item.note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Text("Toplam \(sizeLabel(demo.total)). Bu işlem yalnızca örnek listeyi değiştirir. Çöp Sepeti boşaltılana kadar alan açılmaz.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Vazgeç") { reviewing = false }.keyboardShortcut(.cancelAction)
                Button("Taşımayı simüle et") {
                    demo.simulateMove()
                    reviewing = false
                }.buttonStyle(.borderedProminent).tint(.pine)
            }
        }.padding(24).frame(width: 530)
    }
}
