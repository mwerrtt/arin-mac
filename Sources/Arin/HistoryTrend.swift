import SwiftUI

enum HistoryPeriod: String, CaseIterable {
    case day = "Bugün", week = "7 gün", month = "30 gün"
    var count: Int { self == .day ? 1 : self == .week ? 7 : 30 }
}

struct HistoryPoint: Identifiable {
    let date: Date
    let value: Int64?
    var id: Date { date }

    static func series(_ period: HistoryPeriod, days: [VolumeDay], now: Date,
                       calendar: Calendar = .current) -> [HistoryPoint] {
        if period == .day {
            guard let day = days.last, calendar.isDate(day.first.takenAt, inSameDayAs: now) else { return [] }
            return [day.first, day.last].compactMap { $0 }.map { HistoryPoint(date: $0.takenAt, value: $0.available) }
        }
        let byDate = Dictionary(days.map { ($0.day, $0) }, uniquingKeysWith: { _, latest in latest })
        return (1-period.count...0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return nil }
            return HistoryPoint(date: date, value: byDate[key(date, calendar)]?.difference)
        }
    }

    static func key(_ date: Date, _ calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func demoDays(_ today: VolumeDay) -> [VolumeDay] {
        let calendar = Calendar.current
        let steps = [2.5, -1.2, 0.0, 1.7, 3.6, -2.2, 0.8, 1.1, -0.6, 2.3, 0.5]
        let previous: [VolumeDay] = (1..<30).reversed().compactMap { offset in
            guard offset % 11 != 0 else { return nil }
            func sample(_ base: VolumeSample, delta: Int64) -> VolumeSample {
                let date = calendar.date(byAdding: .day, value: -offset, to: base.takenAt)!
                return VolumeSample(takenAt: date, available: today.first.available + delta,
                                    availableForImportantUsage: today.first.availableForImportantUsage + delta,
                                    capacity: base.capacity)
            }
            let first = sample(today.first, delta: 0)
            let delta = Int64(steps[offset % steps.count] * 1e9)
            return VolumeDay(volumeID: today.volumeID, day: key(first.takenAt, calendar), first: first,
                             last: sample(today.last ?? today.first, delta: delta))
        }
        let current = VolumeDay(volumeID: today.volumeID, day: key(today.first.takenAt, calendar),
                            first: today.first, last: today.last)
        return previous + [current]
    }
}

struct HistoryTrend: View {
    let days: [VolumeDay]
    let disk: String
    @State private var period = HistoryPeriod.week
    @State private var selection: Date?
    @State private var expanded = false
    @State private var hovered: Date?
    @AppStorage("showBee") private var showBee = true
    @AppStorage("beeTalk") private var talk = BeeTalk.important
    static func measurement(in days: [VolumeDay], for date: Date) -> VolumeDay? {
        days.last { Calendar.current.isDate($0.first.takenAt, inSameDayAs: date) }
    }

    var body: some View {
        let points = HistoryPoint.series(period, days: days, now: Date())
        let focus = points.first { $0.date == selection } ?? points.last
        let date = focus?.date ?? Date()
        let measurement = Self.measurement(in: days, for: date)
        let change = measurement?.difference
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Boş alan · \(disk)", systemImage: "internaldrive").font(.headline).lineLimit(1)
                Spacer()
                Picker("Dönem", selection: $period) {
                    ForEach(HistoryPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(HistoryDisplay.groupTitle(date)).foregroundStyle(.secondary)
                    Text(HistoryDisplay.delta(change)).font(.system(size: 30, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let today = measurement {
                        Text(today.last == nil ? "İkinci ölçüm bekleniyor" : "\(Volume.format(today.first.available)) → \(Volume.format(today.last!.available))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("Ölçüm bekleniyor").font(.caption) }
                }.frame(width: 160, alignment: .leading)
                if showBee { HistoryJar(bytes: change, expand: { expanded = true }).id(HistoryPoint.key(date, .current)) }
                VStack(spacing: 4) {
                    HStack {
                        Text(period == .day ? "Ölçülen boş alan" : "Günlük değişim")
                        Spacer()
                        if let focus = points.first(where: { $0.date == hovered }) ?? focus { Text(description(focus)).bold().monospacedDigit() }
                    }.font(.caption)
                    if points.isEmpty {
                        Text("Ölçüm bekleniyor").foregroundStyle(.secondary).frame(height: 65)
                    } else {
                        bars(points, focus: focus)
                    }
                }
            }
            Text(showBee && talk.speaks(important: (change ?? 0) > 0) && (change ?? 0) > 0
                 ? "Bız · Boş alan arttı! Çöp Sepeti’ne taşınan boyut ayrıca eklenmez.     —  Eksik ölçüm      •  Değişim yok"
                 : "Diğer uygulamalar da boş alanı etkiler.     —  Eksik ölçüm      •  Değişim yok")
                .foregroundStyle(.secondary).font(.caption)
        }.padding(.horizontal, 18).padding(.vertical, 12)
            .background(.orange.opacity(0.075), in: RoundedRectangle(cornerRadius: 18))
            .onChange(of: period) { _, _ in selection = nil; hovered = nil }
            .sheet(isPresented: $expanded) {
                jarDetails(date: date, measurement: measurement, points: points, focus: focus)
            }
    }

    func jarDetails(date: Date, measurement: VolumeDay?, points: [HistoryPoint], focus: HistoryPoint?) -> some View {
        let change = measurement?.difference
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Bal kavanozu").font(.largeTitle.bold())
                Spacer()
                Text(disk).foregroundStyle(.secondary)
                Button("Kapat") { expanded = false }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 16) {
                HistoryJar(bytes: change).id(HistoryPoint.key(date, .current))
                    .scaleEffect(1.8).frame(width: 240, height: 198)
                VStack(alignment: .leading, spacing: 9) {
                    Text(HistoryDisplay.groupTitle(date) + " · Boş alan değişimi").font(.headline)
                    Text(HistoryDisplay.delta(change)).font(.system(size: 40, weight: .bold))
                        .foregroundStyle((change ?? 0) > 0 ? Color.orange : Color.primary)
                    if let measurement {
                        Text("İlk ölçüm  " + Volume.format(measurement.first.available))
                        if let last = measurement.last {
                            Text("Son ölçüm  " + Volume.format(last.available))
                        } else { Text("İkinci ölçüm bekleniyor") }
                    } else { Text("Bu gün için ölçüm yok.") }
                    if talk.speaks(important: true), let change, change > 0 {
                        Label("Boş alanın " + Volume.format(change) + " arttı!", systemImage: "bubble.left.fill")
                            .foregroundStyle(.orange)
                    }
                }
                Spacer()
            }.background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 20))
            HStack {
                Text(period == .day ? "Ölçülen boş alan" : "Günlük değişim").font(.headline)
                Spacer()
                if let point = points.first(where: { $0.date == hovered }) ?? focus {
                    Text(description(point)).foregroundStyle(.secondary)
                }
                Picker("Dönem", selection: $period) {
                    ForEach(HistoryPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if !points.isEmpty { bars(points, focus: focus) }
            Text("Aynı diskin ilk ve son ölçümü karşılaştırılır. Çöp Sepeti’ne taşınan boyut ayrıca eklenmez.")
                .foregroundStyle(.secondary).font(.callout)
        }.padding(24).frame(width: 704, height: 480)
    }

    private func label(_ point: HistoryPoint) -> String {
        let style = Date.FormatStyle().locale(Locale(identifier: "tr_TR"))
        return point.date.formatted(period == .day ? style.hour().minute() : style.day().month(.abbreviated))
    }
    private func description(_ point: HistoryPoint) -> String {
        let value = period == .day ? point.value.map(Volume.format) ?? "—" : HistoryDisplay.delta(point.value)
        return "\(label(point)) · \(point.value == nil ? "Eksik ölçüm" : value)"
    }
    private func bars(_ points: [HistoryPoint], focus: HistoryPoint?) -> some View {
        let maxValue = max(1, points.compactMap { $0.value?.magnitude }.max() ?? 0)
        let daily = period == .day
        return VStack(spacing: 1) {
            HStack(spacing: 0) {
                ForEach(points) { point in
                    let bytes = point.value ?? 0
                    let height = max(2, Double(bytes.magnitude) / Double(maxValue) * (daily ? 46 : 23))
                    Button { selection = point.date } label: {
                        ZStack {
                            Rectangle().fill(.secondary.opacity(0.24)).frame(height: 1).offset(y: daily ? 23 : 0)
                            if point.value == nil {
                                Text("–").foregroundStyle(.secondary)
                            } else if bytes == 0 {
                                Circle().fill(Color.secondary).frame(width: 5, height: 5)
                            } else {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill((bytes > 0 ? Color.orange : Color.purple).gradient)
                                    .frame(maxWidth: daily ? 52 : 28).frame(height: height)
                                    .offset(y: (daily ? 23 : 0) + (bytes < 0 ? height/2 : -height/2))
                            }
                        }.padding(.horizontal, 1).frame(maxWidth: .infinity).frame(height: 48)
                            .background(focus?.date == point.date ? Color.primary.opacity(0.09) : .clear,
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hovered = point.date } else if hovered == point.date { hovered = nil }
                        }
                        .help(description(point)).accessibilityLabel(description(point))

                }
            }
            HStack {
                if let first = points.first { Text(label(first)) }
                Spacer()
                if points.count > 1, let last = points.last { Text(label(last)) }
            }.font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct HistoryJar: View {
    let bytes: Int64?
    var expand: (() -> Void)? = nil
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var pulse = 0
    @State private var frame = 0
    @State private var dropping = false
    @State private var celebrating = false

    static func fill(_ bytes: Int64?) -> Double {
        let gain = Double(max(0, bytes ?? 0))
        return gain / (gain + 1_000_000_000)
    }

    static func level(_ bytes: Int64?) -> Int {
        guard let bytes, bytes > 0 else { return 0 }
        return max(1, Int((fill(bytes) * 12).rounded()))
    }

    private static let images: [NSImage?] = (0...12).map { i in
        Bundle.assets.url(forResource: "level\(i)", withExtension: "png", subdirectory: "Honey")
            .flatMap { NSImage(contentsOf: $0) }
    }

    var body: some View {
        let target = Self.level(bytes)
        let animated = !reduced && motion != .off && phase == .active && target > 0
        let level = animated && celebrating ? min(target,frame) : target
        Button { if let expand { expand() } else if animated { pulse += 1 } } label: {
            ZStack {
                if let image = Self.images[level] {
                    Image(nsImage: image).resizable().scaledToFit().frame(width: 113,height: 113)
                        .offset(x: -12, y: -3)
                }
                if animated && celebrating {
                    Image(systemName: "drop.fill").foregroundStyle(.orange.gradient)
                        .offset(x: -12, y: dropping ? -7 : -47)
                        .opacity(dropping ? 0 : 1)
                        .animation(.easeIn(duration: 0.38), value: dropping)
                }
                BeeSprite(pose: target > 0 ? .joy : .wait, playing: animated && celebrating)
                    .frame(width: 64, height: 64)
                    .offset(x: 36, y: animated && celebrating ? -27 : -17)
                    .animation(animated ? .spring(duration: 0.4) : nil, value: celebrating)
            }.frame(width: 136,height: 96)
        }.buttonStyle(.plain).allowsHitTesting(expand != nil || animated)
        .help("Bal seviyesi seçilen günün boş alan artışını gösterir. 1 GB artışta kavanoz yarı doludur.")
        .accessibilityLabel("Bal kavanozu").accessibilityValue(HistoryDisplay.delta(bytes))
        .task(id: [target, pulse, animated ? 1 : 0]) {
            celebrating = false
            dropping = false
            guard animated else { return }
            do {
                try await Task.sleep(for: .milliseconds(120))
                frame = motion == .calm ? target : 0
                celebrating = true
                try await Task.sleep(for: .milliseconds(70))
                dropping = true
                try await Task.sleep(for: .milliseconds(250))
                while frame < target {
                    try await Task.sleep(for: .milliseconds(44))
                    frame += 1
                }
                try await Task.sleep(for: .milliseconds(420))
                celebrating = false
            } catch { return }
        }
    }
}
