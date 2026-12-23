import SwiftUI

struct Home: View {
    @Binding var settings: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @AppStorage("mode") private var mode = Mode.standard
    @AppStorage("showBee") private var showBee = true
    @AppStorage("didWelcome") private var didWelcome = false
    @AppStorage("beeTalk") private var talk = BeeTalk.important
    @State private var welcome = false
    @State private var initialFolder: URL?
    @State private var volume: Volume?
    @State private var failed = false
    @ObservedObject var scan: Inspection
    @State private var privacy = false
    @State private var setup = false
    @State private var section: Design?
    @State private var design: Design?

    var body: some View {
        GeometryReader { proxy in
            let width = min(proxy.size.width, 1140)
            let scale = min(width / 980, proxy.size.height / 604)
            VStack(spacing: 0) {
                header
                if section == .map {
                    HoneycombPreview()
                } else if section == .protection {
                    SessionProtection(scan: scan)
                } else if section == .history {
                    CleanupHistoryView()
                } else if scan.session != nil {
                    InspectionProgress(scan: scan)
                } else if let report = scan.report {
                    if report.completion == .completed {
                        InspectionResults(scan: scan, report: report) { setup = true }
                    } else {
                        VStack(spacing: 18) {
                            Image(systemName: "stop.circle").font(.largeTitle)
                            Text(report.completion == .cancelled ? "Tarama durduruldu" : "Tarama tamamlanamadı")
                                .font(.title.bold())
                            Text("Dosyaların değişmedi.").foregroundStyle(.secondary)
                            Button("Yeni tarama") { setup = true }.controlSize(.large)
                        }.frame(maxHeight: .infinity)
                    }
                } else {
                    Spacer(minLength: 0)
                    HStack(spacing: 44 * scale) {
                        disk(scale)
                            .frame(width: 407 * scale, alignment: .leading)
                        if showBee {
                            VStack(spacing: 20 * scale) {
                                Mascot().frame(width: 368 * scale, height: 287 * scale)
                                Text(talk == .frequent ? "Disk haritasında ⌘F ile ara." : "Küçük bir arı, büyük bir temizlik.")
                                    .font(.system(size: 19 * scale, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                navigation
                    .padding(.bottom, 21)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(scheme == .dark ? Color(white: 0.105) : Color(red: 0.99, green: 0.98, blue: 0.965))
        .frame(minWidth: 790, minHeight: 520)
        .onAppear {
            welcome = !didWelcome && !ScanProbe.isRequested && !MapProbe.isRequested
        }
        .sheet(isPresented: $privacy) { PrivacyCenter(scan: scan) }
        .sheet(isPresented: $welcome) {
            BeeWelcome { url in
                initialFolder = url
                didWelcome = true
                welcome = false
            }
        }
        .sheet(isPresented: $setup, onDismiss: { initialFolder = nil }) {
            InspectionSetup(roots: initialFolder.map { [$0] } ?? [], expert: mode == .expert) { request, sample in
                initialFolder = nil
                setup = false
                scan.start(request, sample: sample)
            }
        }
        .onDisappear { scan.reset() }
        .sheet(item: $design) { design in Gallery(initial: design) }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                refresh()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private func refresh() {
        volume = try? Volume.home()
        failed = volume == nil
    }

    private var header: some View {
        HStack(spacing: 16) {
            WingMark().frame(width: 51, height: 32).accessibilityHidden(true)
            Text("Arın").font(.system(size: 29, weight: .bold))
            Spacer()
            Picker("Mod", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.title) }
            }.labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
            Button { privacy = true } label: {
                Image(systemName: "hand.raised").font(.system(size: 20, weight: .medium))
                    .frame(width: 36, height: 36)
            }.buttonStyle(.plain).help("Gizlilik Merkezi").accessibilityLabel("Gizlilik Merkezi")
            Button { settings = true } label: {
                Image(systemName: "gearshape").font(.system(size: 21, weight: .medium))
                    .frame(width: 36, height: 36)
            }.buttonStyle(.plain).help("Ayarlar (⌘,)").accessibilityLabel("Ayarlar")
        }.padding(.leading, 108).padding(.trailing, 26).padding(.top, 12)
    }

    private func disk(_ scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "internaldrive")
                Text(volume?.name ?? "Yerel disk").lineLimit(1).truncationMode(.middle)
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 15 * scale))
                }.buttonStyle(.plain).accessibilityLabel("Disk bilgisini yenile")
                    .help("Disk bilgisini yenile (⌘R)").keyboardShortcut("r", modifiers: .command)
            }.font(.system(size: 23 * scale, weight: .medium)).foregroundStyle(.secondary)

            if let volume {
                HStack(alignment: .firstTextBaseline, spacing: 10 * scale) {
                    Text(Volume.format(volume.available)).font(.system(size: 60 * scale, weight: .bold))
                    Text("boş").font(.system(size: 40 * scale, weight: .medium)).foregroundStyle(.secondary)
                }.lineLimit(1).minimumScaleFactor(0.6).padding(.top, 13 * scale)
                GeometryReader { g in
                    Capsule().fill(Color.secondary.opacity(0.24))
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color.accentColor).frame(width: g.size.width * (1 - Double(volume.available) / Double(volume.capacity)))
                        }.clipShape(Capsule())
                }.frame(height: 12 * scale).padding(.top, 17 * scale).accessibilityHidden(true)
                HStack {
                    Text("\(Volume.format(volume.capacity - volume.available)) kullanımda")
                    Spacer()
                    Text("\(Volume.format(volume.capacity)) toplam")
                }.lineLimit(1).minimumScaleFactor(0.7).font(.system(size: 18 * scale, weight: .medium))
                    .foregroundStyle(.secondary).padding(.top, 14 * scale)
                Text("Gerektiğinde kullanılabilir: \(Volume.format(volume.availableForImportantUsage))")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 8)
            } else if failed {
                Text("Disk bilgisi alınamadı. Yenile düğmesiyle tekrar dene.").padding(.top, 20)
            } else {
                ProgressView().controlSize(.small).padding(.top, 20)
            }

            Button { setup = true } label: {
                Label("Akıllı Tarama", systemImage: "magnifyingglass")
                    .font(.system(size: 23 * scale, weight: .semibold))
                    .padding(.horizontal, 30 * scale).frame(height: 61 * scale)
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .help("İncelenecek klasörleri seç veya örnek verilerle dene.")
            .padding(.top, 38 * scale)
            if initialFolder != nil {
                Text("Seçtiğin klasör tarama ekranında hazır.").font(.caption).padding(.top, 6)
            }
            if mode == .expert {
                Button { design = .expert } label: {
                    Label("Geliştirici dosyaları", systemImage: "chevron.left.forwardslash.chevron.right")
                }.buttonStyle(.link).font(.headline).padding(.top, 14)
            }
        }
    }

    private var navigation: some View {
        HStack(spacing: 4) {
            tab("Ana ekran", "house", nil)
            tab("Disk haritası", "chart.pie", .map)
            tab("Koruma", "checkmark.shield", .protection)
            tab("Geçmiş", "clock.arrow.circlepath", .history)
        }.padding(6).glassBackground()
    }

    private func tab(_ name: String, _ icon: String, _ target: Design?) -> some View {
        let active = section == target
        return Button {
            if target == .map || target == .history || target == .protection { section = target }
            else if let target { design = target }
            else if section != nil { section = nil; refresh() }
            else { scan.reset(); refresh() }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 23))
                Text(name).font(.system(size: 14, weight: .medium))
            }.frame(width: 137, height: 61)
                .foregroundStyle(active ? Color.accentColor : Color.primary.opacity(0.8))
                .background(active ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).disabled(scan.session != nil).help(target == .map ? "Disk haritası" : target == .history ? "Temizlik geçmişi" : target == nil ? "Ana ekrana dön" : "Koruma listesini aç")
    }
}

extension View {
    @ViewBuilder func glassBackground() -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            glassEffect(.regular, in: .capsule)
        } else {
            background(.regularMaterial, in: Capsule())
        }
        #else
        background(.regularMaterial, in: Capsule())
        #endif
    }
}

// The sheet makes the boundary between live controls and design artwork explicit.
struct Gallery: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scan = Inspection()
    @State private var setup = false
    @State private var design: Design

    init(initial: Design) { _design = State(initialValue: initial) }

    var body: some View {
        VStack(spacing: 15) {
            HStack {
                Label("Tasarım önizlemesi", systemImage: "photo").font(.headline)
                Spacer()
                Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let image = Artwork.load(design.rawValue + "-dark") {
                Image(nsImage: image)
                    .resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityLabel(design.title)
            } else {
                Text("Önizleme yüklenemedi.")
            }
            HStack {
                Text("Örnek görsel. Dosyaların taranmadı veya değiştirilmedi.").foregroundStyle(.secondary)
                Spacer()
                if design == .scan || design == .results {
                    Button(design == .scan ? "Sonuç ekranını gör" : "Taramaya dön") {
                        design = design == .scan ? .results : .scan
                    }
                }
            }
        }.padding(20).frame(width: 720)
    }
}
