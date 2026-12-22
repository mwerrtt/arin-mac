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
    @AppStorage("showBee") private var showBee = true
    private var today: VolumeDay? { days.last.flatMap { Calendar.current.isDateInToday($0.first.takenAt) ? $0 : nil } }

    var body: some View {
        let points = HistoryPoint.series(period, days: days, now: Date())
        let focus = points.first { $0.date == selection } ?? points.last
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
                    Text("Bugünkü değişim").foregroundStyle(.secondary)
                    Text(HistoryDisplay.delta(today?.difference)).font(.system(size: 30, weight: .bold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                    if let today {
                        Text(today.last == nil ? "İkinci ölçüm bekleniyor" : "\(Volume.format(today.first.available)) → \(Volume.format(today.last!.available))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("Ölçüm bekleniyor").font(.caption) }
                }.frame(width: 160, alignment: .leading)
                if showBee { HistoryJar(bytes: today?.difference) }
                VStack(spacing: 4) {
                    HStack {
                        Text(period == .day ? "Ölçülen boş alan" : "Günlük değişim")
                        Spacer()
                        if let focus { Text(description(focus)).bold().monospacedDigit() }
                    }.font(.caption)
                    if points.isEmpty {
                        Text("Ölçüm bekleniyor").foregroundStyle(.secondary).frame(height: 65)
                    } else {
                        bars(points, focus: focus)
                    }
                }
            }
            Text("Diğer uygulamalar da boş alanı etkiler.     —  Eksik ölçüm      •  Değişim yok")
                .foregroundStyle(.secondary).font(.caption)
        }.padding(.horizontal, 18).padding(.vertical, 12)
            .background(.orange.opacity(0.075), in: RoundedRectangle(cornerRadius: 18))
            .onChange(of: period) { _, _ in selection = nil }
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
                                    .fill((bytes > 0 ? Color.accentColor : Color.orange).gradient)
                                    .frame(maxWidth: daily ? 52 : 28).frame(height: height)
                                    .offset(y: (daily ? 23 : 0) + (bytes < 0 ? height/2 : -height/2))
                            }
                        }.padding(.horizontal, 1).frame(maxWidth: .infinity).frame(height: 48)
                            .background(focus?.date == point.date ? Color.primary.opacity(0.09) : .clear,
                                        in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help(description(point)).accessibilityLabel(description(point))
                        .onHover { if $0 { selection = point.date } }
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
    @AppStorage("motion") private var motion = Motion.lively
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var celebrating = false
    @State private var pulse = 0
    static func fill(_ bytes: Int64?) -> Double {
        let gain = Double(max(0, bytes ?? 0))
        return gain / (gain + 1_000_000_000)
    }
    var body: some View {
        let animated = !reduced && motion != .off
        let active = celebrating && animated
        let positive = (bytes ?? 0) > 0
        Button { pulse += 1 } label: {
            ZStack(alignment: .bottomLeading) {
                Image(nsImage: Artwork.load("HistoryBee") ?? Artwork.bee).resizable().scaledToFit()
                    .frame(width: 110, height: 110).offset(y: active ? -6 : 0)
                    .rotationEffect(.degrees(active ? -10 : 0))
                RoundedRectangle(cornerRadius: 8).fill(.thinMaterial)
                    .overlay(alignment: .bottom) {
                        Rectangle().fill(.orange.gradient).frame(height: 23 * Self.fill(bytes))
                    }.clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary))
                    .overlay(alignment: .top) { Capsule().fill(.brown).frame(width: 21,height: 5).offset(y: -3) }
                    .frame(width: 24,height: 25).offset(x: 36, y: active ? -25 : -16)
                if celebrating {
                    Image(systemName: "sparkles").foregroundStyle(.yellow).font(.title2).offset(x: 3,y: -52)
                }
            }.frame(width: 110, height: 96).animation(animated ? .spring(duration: 0.38) : nil, value: celebrating)
        }.buttonStyle(.plain).disabled(!positive)
        .help("Bal seviyesi bugünkü artışı gösterir. 1 GB artışta kavanoz yarı doludur.")
        .accessibilityLabel("Bız ile kutla").accessibilityValue(HistoryDisplay.delta(bytes))
        .task(id: pulse) {
            guard pulse > 0 else { return }
            celebrating = true
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            celebrating = false
        }
    }
}
