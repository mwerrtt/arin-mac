import SwiftUI

enum RestorePersonality: String, CaseIterable {
    case guide = "Rehber", cheerful = "Neşeli", concise = "Kısa ve öz"

    /// - Parameter example: Whether it is about the example with its two sessions and pictures.
    func line(_ stage: RestoreStage, success: Bool, example: Bool = true) -> String {
        switch (self, stage) {
        case (.guide, .select) where !example: "Aynı adda bir dosya varsa üzerine yazmam, sana sorarım."
        case (.guide, .conflict) where !example: "Karar vermeden önce yerindeki öğeye de bir bak."
        case (.guide, .select): "İki oturumdan da seçim yapmak için Tüm oturumlar’ı aç."
        case (.guide, .progress): "Arka planda sürdürürsen menü çubuğunda beni bulabilirsin."
        case (.guide, .conflict): "Karar vermeden önce iki örnek görsele de bakabilirsin."
        case (.guide, .result): success ? "Tüm dosyalar yerinde." : "Sorunlu satırı seçerek yalnızca o öğeyi yeniden dene."
        case (.cheerful, .select): "Hangilerini eve götürüyoruz?"
        case (.cheerful, .progress): "Paketler yola çıktı!"
        case (.cheerful, .conflict): "İki adaş buldum. İkisini de saklayabiliriz!"
        case (.cheerful, .result): success ? "Hepsi evine döndü!" : "Kalanlara birlikte bakalım mı?"
        case (.concise, .select): "Öğeleri seç."
        case (.concise, .progress): "Kontrol sürüyor."
        case (.concise, .conflict): "Bir seçenek belirle."
        case (.concise, .result): success ? "Tamamlandı." : "Ayrıntıları incele."
        }
    }
}

struct RestoreBee: View {
    let stage: RestoreStage
    let personality: RestorePersonality
    let success: Bool
    let offline: Bool
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var low = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var reacting = false

    private var pose: BeePose {
        switch stage {
        case .select: .scan
        case .progress: .wait
        case .conflict: .scan
        case .result: success ? .joy : .wait
        }
    }
    private var symbol: String {
        switch stage {
        case .select: "magnifyingglass"
        case .progress: "shippingbox.fill"
        case .conflict: "questionmark"
        case .result: offline ? "hourglass" : success ? "sparkles" : "lightbulb.fill"
        }
    }
    private var canPlay: Bool { !low && !reduced && motion != .off && phase == .active }
    var body: some View {
        let amount = personality == .cheerful ? 1.5 : personality == .concise ? 0.5 : 1
        let active = reacting && canPlay
        ZStack {
            BeeSprite(pose: pose, playing: active)
                .rotationEffect(.degrees(active && stage == .conflict ? -11 * amount : 0))
                .offset(y: active ? -5 * amount : 0)
            Image(systemName: symbol).font(.title3.bold()).foregroundStyle(.orange)
                .frame(width: 35, height: 35).background(.regularMaterial, in: Circle())
                .offset(x: stage == .progress ? 0 : 32, y: active ? 24 : 30)
        }.accessibilityHidden(true)
        .animation(canPlay ? .easeInOut(duration: 0.38) : nil, value: active)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            low = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .task(id: stage) {
            reacting = false
            guard canPlay else { return }
            reacting = true
            do { try await Task.sleep(for: .milliseconds(motion == .calm ? 600 : 1350)) }
            catch { return }
            reacting = false
        }
    }
}
