import SwiftUI

struct HoneyCell: Identifiable {
    let id: Int
    let x: Double
    let y: Double
    let category: Int

    func neighbors(_ other: HoneyCell) -> Bool {
        let dx = x - other.x, dy = y - other.y
        return id != other.id && dx * dx + dy * dy < 1.01
    }

    static let grid: [HoneyCell] = {
        let counts = [7,10,11,12,13,14,13,12,11,10,9,6]
        var centers: [CGPoint] = []
        for (r,count) in counts.enumerated() {
            for col in 0..<count {
                centers.append(CGPoint(x: Double(col) - Double(count-1)/2, y:(Double(r)-5.5)*sqrt(0.75)))
            }
        }
        func angle(_ p: CGPoint) -> Double {
            (atan2(p.y,p.x) + Double.pi * 3).truncatingRemainder(dividingBy: 2 * .pi)
        }
        centers.sort { angle($0) < angle($1) }
        return centers.enumerated().map { HoneyCell(id: $0.offset, x: $0.element.x, y: $0.element.y, category: 0) }
    }()

    static let centered = grid.sorted {
        $0.x * $0.x + 1.45 * $0.y * $0.y < $1.x * $1.x + 1.45 * $1.y * $1.y
    }
}

private struct HexTile: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0..<6 {
            let a = Double(i) * .pi/3
            let point = CGPoint(x:rect.midX + sin(a)*rect.height/2, y:rect.midY + cos(a)*rect.height/2)
            if i == 0 { path.move(to:point) } else { path.addLine(to:point) }
        }
        path.closeSubpath()
        return path
    }
}


private struct GlassCell: View {
    let group: HoneyGroup
    var tint: Color { group.role == .free ? .gray.opacity(0.29) : group.color }
    let selected: Bool
    let hot: Bool
    var body: some View {
        HexTile().fill(tint.gradient)
            .overlay {
                HexTile().fill(LinearGradient(stops: [
                    .init(color: .white.opacity(0.42), location: 0),
                    .init(color: .white.opacity(0.08), location: 0.42),
                    .init(color: .clear, location: 0.47),
                    .init(color: .black.opacity(0.18), location: 0.93)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay {
                if group.role == .unknown {
                    Canvas { context, size in
                        var lines = Path()
                        for x in stride(from: -size.height, to: size.width, by: 6) {
                            lines.move(to: CGPoint(x: x, y: size.height))
                            lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                        }
                        context.stroke(lines, with: .color(.primary.opacity(0.55)), lineWidth: 1.5)
                    }.clipShape(HexTile())
                } else if group.role == .protected {
                    Image(systemName: "lock.fill").font(.caption).foregroundStyle(.white)
                }
            }
            .overlay {
                HexTile().stroke(LinearGradient(colors: [.white.opacity(hot || selected ? 1 : 0.65),
                                                         .white.opacity(selected ? 0.55 : 0.09)],
                                                 startPoint: .top, endPoint: .bottom),
                                 style: StrokeStyle(lineWidth: hot ? 2.5 : selected ? 1.7 : 1, lineJoin: .round))
            }.opacity(selected || hot ? 1 : 0.72)
    }
}

struct HoneycombPreview: View {
    @State private var panel: MapPanel?
    @AppStorage("beeTalk") private var talk = BeeTalk.important
    @State private var listMode = false
    @State private var scenario = SampleDiskMapEngine.Scenario.unmeasured
    @State private var session: DiskMapSession?
    @State private var result: DiskMap?
    @State private var progress: DiskMapProgress?
    @State private var activeGroup = 0
    private var running: Bool { session != nil }
    private var incomplete: Bool { result?.completion == .cancelled }
    private var summary: DiskSummary {
        result?.summary ?? progress?.summary ?? DiskSummary(volume: SampleDiskMapEngine.volume, categories: [:])
    }
    @State private var selected = 0
    @State private var hover: Int?
    @State private var path: [Int] = []
    @State private var after = false
    @State private var landing: Int?
    @State private var collecting = false
    @State private var zoomingOut = false
    @State private var zoomAnchor = UnitPoint.center
    @AppStorage("showBee") private var showBee = true
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var animate: Bool { !reduced && motion != .off }
    private func start(_ next: SampleDiskMapEngine.Scenario, instant: Bool = false) {
        path = []
        selected = 6
        landing = nil
        hover = nil
        after = false
        collecting = false
        progress = nil
        result = nil
        activeGroup = 0
        scenario = next
        session = SampleDiskMapEngine(scenario: next, stepDelay: instant ? .zero : .milliseconds(120)).start(DiskMapRequest())
    }

    @MainActor private func listen() async {
        guard let current = session else { return }
        for await event in current.events {
            guard !Task.isCancelled, session?.id == current.id else { return }
            switch event {
            case .progress(let snapshot):
                for (i, category) in DiskCategory.allCases.enumerated() {
                    if snapshot.summary.categories[category] != summary.categories[category] { activeGroup = i }
                }
                progress = snapshot
            case .finished(let map):
                result = map
                session = nil
                switch scenario {
                case .normal, .sharedExcess: selected = 0
                case .protectedFolder: selected = 1
                default: selected = 6
                }
                if map.completion != .completed { selected = 6 }
                return
            }
        }
    }

    private var controls: some View {
        HStack {
            Text("Disk haritası").font(.system(size: 26, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
            Spacer()
            Button("Ara", systemImage: "magnifyingglass") { panel = .search }
                .keyboardShortcut("f", modifiers: .command).help("Haritada ara (⌘F)")
                .disabled(result == nil || collecting)
            Button("Öneriler", systemImage: "lightbulb") { panel = .tips }
                .help("Önerileri incele").disabled(result == nil || collecting)
            if path.isEmpty {
                Menu {
                    ForEach(SampleDiskMapEngine.Scenario.allCases, id: \.self) { value in
                        Button(value.title) { start(value) }
                    }
                } label: {
                    Label("Örnek · \(scenario.title)", systemImage: "eye")
                }.fixedSize().disabled(running || collecting)
                if let current = session {
                    Button("Durdur", systemImage: "stop.fill") { Task { await current.cancel() } }
                } else if scenario != .unmeasured || incomplete {
                    Button("Tekrarla", systemImage: "arrow.clockwise") { start(scenario) }.disabled(collecting)
                    if scenario == .normal && !incomplete { gainButton }
                }
            } else {
                Label("Örnek · \(scenario.title)", systemImage: "eye").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if running || incomplete {
            HStack {
                Label(running ? "Analiz sürüyor" : "Eksik analiz", systemImage: running ? "waveform" : "pause.circle")
                    .foregroundStyle(running ? Color.accentColor : .orange)
                Text("\(HoneyGroup.size(summary.categories.values.reduce(0) { $0 + $1.allocated })) GB ölçüldü · \(progress?.processedItems ?? 0) öğe")
                    .monospacedDigit()
                if running, let root = progress?.currentRoot { Text(root).foregroundStyle(.secondary) }
                Spacer()
                if incomplete { Button("Tam analiz örneği") { start(.normal) } }
            }
        } else if scenario == .unmeasured {
            HStack {
                Label("Ev klasörü seçilmedi. Örneği denemek için izin gerekmez.", systemImage: "house")
                Spacer()
                Button("Tam analizi dene") { start(.normal) }.buttonStyle(.borderedProminent)
            }
        } else if summary.sharedExcess > 0 {
            Label("Bazı dosyalar alan paylaşıyor olabilir. Petekler orantılı, listedeki boyutlar ölçülen değerler.", systemImage: "square.on.square")
        } else if scenario == .protectedFolder {
            Label("Belgeler → Documents → Aile Arşivi koruma listesinde.", systemImage: "lock.fill")
        } else if let issue = result?.issues.first {
            Label("\(issue.location.lastPathComponent) klasörüne erişilemedi. Boyutu bilinmiyor.", systemImage: "hand.raised")
        }
    }

    var body: some View {
        let layout = HoneyLayout(summary: summary, map: result, path: path, after: after)
        let names = layout.names
        VStack(alignment: .leading, spacing: 10) {
            controls
            if path.isEmpty { status.font(.callout) }
            HStack(spacing: 7) {
                Image(systemName: "internaldrive")
                ForEach(names.indices, id: \.self) { i in
                    if i != 0 { Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }
                    Button(names[i]) { back(to: i) }.buttonStyle(.plain)
                        .foregroundStyle(i == path.count ? Color.primary : Color.accentColor)
                        .disabled(i == path.count).lineLimit(1)
                }
                Text("·  \(layout.total) GB").foregroundStyle(.secondary)
                Spacer()
                if !listMode && layout.total > 0 {
                    Label("1 petek \(layout.approximate ? "≈" : "=") \(layout.unit) GB", systemImage: "hexagon").foregroundStyle(.secondary)
                }
                Picker("Görünüm", selection: $listMode) {
                    Text("Petek").tag(false)
                    Text("Liste").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 135)
                    .disabled(collecting)
                    .onChange(of: listMode) { hover = nil }
            }
            HStack(spacing: 24) {
                if listMode || layout.cells.isEmpty {
                    rows(layout)
                } else {
                    map(layout)
                }
                sidebar(layout).frame(width: 290)
            }
        }.padding(.horizontal, 42).padding(.vertical, 14)
        .sheet(item: $panel) { mode in
            if let result {
                MapExplorer(map: result, panel: mode) { hit in
                    after = false
                    landing = nil
                    hover = nil
                    path = hit.path
                    selected = hit.index
                    panel = nil
                }
            }
        }
        .onAppear { if session == nil && result == nil { start(scenario, instant: true) } }
        .task(id: session?.id) { await listen() }
        .onDisappear {
            if let current = session { Task { await current.cancel() } }
            session = nil
        }
        .task(id: collecting) {
            guard collecting else { return }
            do { try await Task.sleep(for: .milliseconds(1450)) } catch { return }
            collecting = false
        }
    }

    private var gainButton: some View {
        Button(after ? "Örneği sıfırla" : "8 GB artışı canlandır", systemImage: after ? "arrow.counterclockwise" : "sparkles") {
            landing = nil
            after.toggle()
            selected = after ? 4 : 0
            collecting = after && animate && showBee
        }.disabled(collecting)
    }

    private func back(to depth: Int) {
        guard depth < path.count else { return }
        let parent = HoneyLayout(summary: summary, map: result, path: Array(path.prefix(depth)), after: after)
        zoomingOut = true
        focus(path[depth], in: parent)
        selected = path[depth]
        path = Array(path.prefix(depth))
        landing = nil
        hover = nil
    }

    private func open(_ i: Int, in layout: HoneyLayout) {
        guard !running else { return }
        guard layout.groups[i].canOpen else { selected = i; return }
        zoomingOut = false
        focus(i, in: layout)
        path.append(i)
        selected = 0
        landing = nil
        hover = nil
    }

    private func focus(_ index: Int, in layout: HoneyLayout) {
        let cell = layout.center(index)
        zoomAnchor = UnitPoint(x: 0.5 + cell.x/layout.width, y: 0.5 + cell.y/layout.height)
    }

    private func rows(_ layout: HoneyLayout) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(layout.groups.indices, id: \.self) { i in
                    let group = layout.groups[i]
                    HStack(spacing: 8) {
                        Button {
                            selected = i
                            landing = nil
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: group.symbol).foregroundStyle(group.color).frame(width: 20)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(group.id).truncationMode(.middle).fontWeight(.medium).lineLimit(1)
                                        Spacer()
                                        Text(group.amount).monospacedDigit()
                                    }
                                    ProgressView(value: Double(group.gb), total: Double(max(1, layout.total)))
                                        .tint(group.color).progressViewStyle(.linear)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(group.pending && group.gb == 0)
                            .accessibilityAddTraits(i == selected ? .isSelected : [])
                        if !running && group.canOpen {
                            Button { open(i, in: layout) } label: {
                                Image(systemName: "chevron.right").frame(width: 20, height: 30)
                            }.buttonStyle(.borderless).accessibilityLabel("\(group.id) dağılımını aç")
                        } else {
                            Color.clear.frame(width: 20, height: 30)
                        }
                    }.padding(.horizontal, 12).padding(.vertical, 2)
                        .background(i == selected ? group.color.opacity(0.19) : Color.primary.opacity(0.04),
                                    in: RoundedRectangle(cornerRadius: 12))
                }
            }.padding(.vertical, 6)
        }.id(path).disabled(collecting)
    }

    private func beeCell(_ layout: HoneyLayout) -> HoneyCell {
        if running { return animate ? layout.center(activeGroup) : layout.center(4) }
        return layout.cells.first { $0.id == landing && $0.category == selected } ?? layout.center(selected)
    }

    private struct TileKey: Hashable {
        let path: [Int]
        let cell: Int
    }

    private func cameraTransition(for cell: HoneyCell) -> AnyTransition {
        guard animate, motion != .calm else { return .identity }
        let near = AnyTransition.scale(scale: 0.16, anchor: zoomAnchor).combined(with: .opacity)
        let far = AnyTransition.scale(scale: 1.55, anchor: zoomAnchor).combined(with: .opacity)
        let delay = min(0.09, hypot(cell.x, cell.y) * 0.014)
        return .asymmetric(
            insertion: (zoomingOut ? far : near).animation(.easeOut(duration: 0.38).delay(delay)),
            removal: (zoomingOut ? near : far).animation(.easeInOut(duration: 0.26))
        )
    }

    private func map(_ layout: HoneyLayout) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let pitch = min(size.width/layout.width, size.height/layout.height)
            let landingCell = beeCell(layout)
            let hovered = layout.cells.first { $0.id == hover }
            let target = CGPoint(x: min(size.width-42, max(42, size.width/2 + landingCell.x*pitch+20)),
                                 y: min(size.height-40, max(40, size.height/2 + landingCell.y*pitch-24)))
            ZStack {
                ZStack {
                    ForEach(layout.cells) { cell in
                        let group = layout.groups[cell.category]
                        GlassCell(group: group, selected: cell.category == selected, hot: hover == cell.id)
                            .animation(animate ? .easeInOut(duration: 0.42) : nil, value: after)
                            .animation(animate ? .easeOut(duration: 0.12) : nil, value: group.id)
                            .frame(width: pitch-3, height: (pitch-3)/sqrt(0.75))
                            .overlay {
                                if hovered?.neighbors(cell) == true {
                                    HexTile().fill(.white.opacity(0.16))
                                        .overlay(HexTile().stroke(.white.opacity(0.66), lineWidth: 1))
                                        .shadow(color: group.color.opacity(0.55), radius: 4)
                                        .allowsHitTesting(false)
                                }
                            }
                            .contentShape(HexTile())
                            .scaleEffect(hover == cell.id && animate ? 1.12 : 1)
                            .onHover { inside in
                                if inside { hover = cell.id } else if hover == cell.id { hover = nil }
                            }
                            .onTapGesture(count: 2) { open(cell.category, in: layout) }
                            .onTapGesture { selected = cell.category; landing = cell.id }
                            .zIndex(hover == cell.id ? 1 : 0)
                            .position(x: size.width/2 + cell.x*pitch, y: size.height/2 + cell.y*pitch)
                            .accessibilityHidden(true)
                            .id(TileKey(path: path, cell: cell.id))
                            .transition(cameraTransition(for: cell))
                    }
                }
                if showBee && !layout.cells.isEmpty {
                    // The scan frames already include the magnifying glass.
                    BeeSprite(pose: after && selected == 4 && path.isEmpty ? .joy : .scan, playing: true)
                        .frame(width: 86, height: 86)
                        .shadow(color: .black.opacity(0.42), radius: 4, y: 3)
                        .position(target)
                        .animation(animate ? .spring(duration: 0.57, bounce: 0.22) : nil, value: target)
                        .allowsHitTesting(false)
                    if collecting && animate && path.isEmpty {
                        let originalFree = Set(HoneyLayout(summary: summary, map: result).cells.filter { $0.category == 4 }.map(\.id))
                        ForEach(layout.cells.filter { $0.category == 4 && !originalFree.contains($0.id) }) { c in
                            HoneyDust(start: CGPoint(x: size.width/2+c.x*pitch,y: size.height/2+c.y*pitch),
                                      end: CGPoint(x: target.x-6, y: target.y+15))
                        }
                    }
                }
                if let hovered, !collecting {
                    let x = size.width/2 + hovered.x*pitch
                    let y = size.height/2 + hovered.y*pitch
                    let group = layout.groups[hovered.category]
                    VStack(alignment: .leading, spacing: 4) {
                        Label(group.id, systemImage: group.symbol).font(.headline)
                        Text("\(group.amount) · \(layout.share(hovered.category))").monospacedDigit()
                        if group.role == .protected {
                            Text("İçerik korumalı").font(.caption)
                        } else if !running && group.canOpen {
                            Text("Açmak için çift tıkla").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(11).frame(width: 182, alignment: .leading)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
                        .overlay(RoundedRectangle(cornerRadius: 15).stroke(group.color.opacity(0.55)))
                        .shadow(color: .black.opacity(0.18), radius: 7, y: 3)
                        .position(x: min(size.width-94, max(94, x)), y: y < 100 ? y+62 : y-62)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }.frame(width: size.width, height: size.height).clipped()
                .animation(animate ? .easeInOut(duration: 0.36) : nil, value: path)
                .allowsHitTesting(!collecting)
        }
    }

    private func categoryButtons(_ layout: HoneyLayout) -> some View {
        ForEach(layout.groups.indices, id: \.self) { index in
            let item = layout.groups[index]
            Button { selected = index; landing = nil } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.symbol).foregroundStyle(item.color).frame(width: 22)
                    Text(item.id).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    Spacer()
                    Text(item.amount).monospacedDigit()
                }.padding(.horizontal, 12).frame(height: 30)
                    .background(selected == index ? item.color.opacity(0.21) : .clear,
                                in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(item.pending && item.gb == 0).accessibilityAddTraits(selected == index ? .isSelected : [])
        }
    }

    private func sidebar(_ layout: HoneyLayout) -> some View {
        let group = layout.groups[selected]
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if listMode || layout.cells.isEmpty {
                    if showBee {
                        BeeSprite(pose: running ? .scan : .wait, playing: running)
                            .frame(width: 76, height: 76)
                    }
                    Label(group.id, systemImage: group.symbol).font(.title2.bold())
                    Text(group.amount).font(.title.bold()).monospacedDigit()
                } else {
                    categoryButtons(layout)
                }
                Divider().padding(.vertical, 6)
                Text(group.notMeasured ? "Ölçülmedi" : group.node?.access == .denied ? "Boyut bilinmiyor" : listMode ? "Alan payı · \(layout.share(selected))" : "\(layout.cells.filter { $0.category == selected }.count) petek  ·  \(layout.share(selected))")
                    .font(.headline).monospacedDigit()
                if showBee && talk.speaks(important: group.role == .protected || group.node?.access == .denied || (after && selected == 4)) {
                    Button { panel = .tips } label: {
                        Label(group.role == .protected ? "İçerik korumalı" : "Bız’ın önerilerine bak", systemImage: "bubble.left.fill")
                            .padding(8).background(.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 11))
                    }.buttonStyle(.plain).disabled(running)
                }
                Text(after && path.isEmpty && selected == 4 ? "Örnek ölçümde boş alan 128 GB’tan 136 GB’a çıktı." : group.suggestion)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if group.role == .unknown && incomplete {
                    Label("Ölçümü bitmeyen alanlar da burada.", systemImage: "hourglass")
                }
                if !running && group.canOpen {
                    Button("Dağılımı incele", systemImage: "arrow.right") { open(selected, in: layout) }.buttonStyle(.link)
                }
                if !path.isEmpty {
                    Button("Bir üst klasöre dön", systemImage: "arrow.left") { back(to: path.count-1) }
                        .buttonStyle(.plain).padding(.top, 6)
                }
            }.padding(.top, 10)
        }.disabled(collecting)
    }
}

private struct HoneyDust: View {
    let start: CGPoint
    let end: CGPoint
    @State private var fly = false
    var body: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { i in
                let dx = sin(Double(i)*2.4)*17
                Image(systemName: i.isMultiple(of: 2) ? "sparkle" : "circle.fill")
                    .font(.system(size: i.isMultiple(of: 2) ? 11 : 5))
                    .foregroundStyle(.yellow).shadow(color: .orange, radius: 3)
                    .position(fly ? end : CGPoint(x: start.x+dx, y: start.y-Double(i)*2))
                    .opacity(fly ? 0 : 1)
                    .animation(.easeIn(duration: 0.68).delay(0.23+Double(i)*0.06), value: fly)
            }
        }.onAppear { fly = true }.allowsHitTesting(false)
    }
}
