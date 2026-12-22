import SwiftUI

enum BeeTalk: String, CaseIterable {
    case quiet, important, frequent
    var title: String {
        switch self {
        case .quiet: "Sessiz"
        case .important: "Önemli anlar"
        case .frequent: "Sık"
        }
    }
    func speaks(important: Bool) -> Bool {
        self == .frequent || (self == .important && important)
    }
}

struct BeeWelcome: View {
    let finish: (URL?) -> Void
    @State private var step = 0
    @State private var folder: URL?
    @AppStorage("showBee") private var showBee = true
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced
    private let pages = [
        ("Küçük bir arı, büyük bir temizlik.", "Arın ile diskinde nelerin yer kapladığını keşfet.",
         "Dosyaların Mac’inde kalır.", "Neleri inceleyeceğine sen karar verirsin."),
        ("Nereye bakalım?", "Akıllı Tarama için bir klasör seçebilirsin. Bu adım taramayı başlatmaz.",
         "Seçimin yalnızca bu oturumda tutulur.", "İstersen örnek verilerle başlayabilirsin."),
        ("Kontrol sende.", "Önerileri incele ve ihtiyacın olan dosyaları koru.",
         "Arın kalıcı silme yapmaz.", "Çöp Sepeti boşaltılırsa geri alma mümkün olmayabilir.")
    ]

    var body: some View {
        let page = pages[step]
        let fly = !reduced && motion != .off && motion != .calm
        VStack(spacing: 22) {
            HStack {
                WingMark().frame(width: 40, height: 26)
                Text("Arın").font(.title2.bold())
                Spacer()
                Text("\(step+1) / 3").foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 28) {
                ZStack {
                    ForEach(0..<6) { i in
                        Image(systemName: "hexagon").font(.system(size: 76, weight: .ultraLight))
                            .foregroundStyle(.orange.opacity(0.24))
                            .offset(x: cos(Double(i) * .pi/3)*75, y: sin(Double(i) * .pi/3)*75)
                    }
                    if showBee {
                        BeeSprite(pose: [.joy, .scan, .wait][step], playing: true)
                            .frame(width: 154, height: 154)
                            .offset(x: fly ? CGFloat(step-1)*32 : 0, y: fly && step == 1 ? -34 : 0)
                            .animation(fly ? .spring(duration: 0.68, bounce: 0.22) : nil, value: step)
                    } else { WingMark().frame(width: 100) }
                }.frame(width: 210).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 13) {
                    Text(page.0).font(.system(size: 30, weight: .bold)).fixedSize(horizontal: false, vertical: true)
                    Text(page.1).foregroundStyle(.secondary).font(.title3)
                    ForEach([page.2, page.3], id: \.self) { text in
                        Label { Text(text) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.orange) }
                    }
                    if step == 1 {
                        Button(folder == nil ? "Klasör seç…" : "Klasörü değiştir…", systemImage: "folder.badge.plus") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.prompt = "Seç"
                            if panel.runModal() == .OK { folder = panel.url }
                        }
                    }
                    if step > 0, let folder {
                        HStack {
                            Text(folder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Button("Kaldır") { self.folder = nil }.buttonStyle(.link)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(22).frame(maxHeight: .infinity)
                .background(.orange.opacity(0.065), in: RoundedRectangle(cornerRadius: 22))
            HStack {
                Button(step == 0 ? "Şimdilik atla" : "Geri") {
                    if step == 0 { finish(nil) } else { step -= 1 }
                }.buttonStyle(.plain)
                Spacer()
                Button(step == 2 ? "Arın’a başla" : step == 1 && folder == nil ? "Seçmeden devam et" : "Devam et") {
                    if step == 2 { finish(folder) } else { step += 1 }
                }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }.overlay {
                HStack { ForEach(0..<3) { i in Circle().fill(i == step ? Color.orange : .secondary.opacity(0.4)).frame(width: 8,height: 8) } }
            }
        }.padding(28).frame(width: 716, height: 462).interactiveDismissDisabled()
    }
}
