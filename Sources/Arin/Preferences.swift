import SwiftUI

struct Preferences: View {
    @ObservedObject var scan: Inspection
    @State private var privacy = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance = Appearance.system
    @AppStorage("motion") private var motion = Motion.lively
    @AppStorage("showBee") private var showBee = true
    @AppStorage("sound") private var sound = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("beeTalk") private var talk = BeeTalk.important
    @AppStorage("didWelcome") private var didWelcome = false
    @State private var beePane = true

    private var explanation: String {
        if reduceMotion { return "macOS’ta Hareketi Azalt açık. Bız sabit kalır." }
        switch motion {
        case .off: return "Bız sabit kalır."
        case .calm: return "Bız yalnızca durum değiştiğinde kısa bir tepki verir."
        case .lively: return "Bız hafifçe süzülür ve işlemlere tepki verir."
        case .interactive: return "Bız işaretçiyi takip eder. Selam vermek için Bız’a tıkla."
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                WingMark().frame(width: 36, height: 24)
                Text("Arın Ayarları").font(.title3.bold())
                Spacer()
                Button("Bitti") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading) {
                    tab("Görünüm", "paintbrush", false)
                    tab("Bız", "sparkles", true)
                    Button { privacy = true } label: {
                        Label("Gizlilik ve güvenlik", systemImage: "hand.raised")
                            .font(.body.weight(.medium)).padding(10)
                    }.buttonStyle(.plain)
                    Spacer()
                }.padding(14).frame(width: 168).background(.thinMaterial)
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    Text(beePane ? "Bız" : "Görünüm").font(.title.bold())
                    if beePane {
                        if showBee {
                            Mascot(preview: true).frame(height: 110)
                        } else {
                            Text("Bız gizlendi").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).frame(height: 110)
                        }
                        Text("Hareket düzeyi").font(.headline)
                        Picker("Hareket düzeyi", selection: $motion) {
                            ForEach(Motion.allCases, id: \.self) { Text($0.title) }
                        }.labelsHidden().pickerStyle(.segmented)
                        Text(explanation).foregroundStyle(.secondary).frame(height: 34, alignment: .topLeading)
                        Divider()
                        Picker("Konuşma sıklığı", selection: $talk) {
                            ForEach(BeeTalk.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented).disabled(!showBee)
                        Toggle("Bız’ı göster", isOn: $showBee)
                        Toggle("Ses efektleri", isOn: $sound)
                    } else {
                        Button(didWelcome ? "Sonraki açılışta tanıtımı göster" : "Tanıtım gösterilecek · Vazgeç") {
                            didWelcome.toggle()
                        }
                        Text("Tema").font(.headline)
                        Picker("Tema", selection: $appearance) {
                            ForEach(Appearance.allCases, id: \.self) { Text($0.title) }
                        }.labelsHidden().pickerStyle(.segmented)
                        Text("Sistem seçildiğinde Arın, Mac’in açık veya koyu görünümünü izler.").foregroundStyle(.secondary)
                        Divider()
                        Label("Vurgu rengi macOS’tan alınır.", systemImage: "circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                    Spacer(minLength: 0)
                }.padding(24).toggleStyle(.switch).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.frame(width: 660, height: 528).preferredColorScheme(appearance.scheme)
        .sheet(isPresented: $privacy) { PrivacyCenter(scan: scan) }
    }

    private func tab(_ title: String, _ icon: String, _ bee: Bool) -> some View {
        Button { beePane = bee } label: {
            Label(title, systemImage: icon).font(.body.weight(.medium))
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(bee == beePane ? Color.white : Color.primary)
                .background(bee == beePane ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
