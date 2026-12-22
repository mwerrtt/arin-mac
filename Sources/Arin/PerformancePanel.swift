#if DEBUG || ARIN_TEST_CENTER
import SwiftUI

@MainActor @Observable final class PerformancePanelModel {
    var details = false
    var measuring = true
    var minutes = 1
    var selected = ResourceMetric.cpu
    var history = ResourceHistory()
    var unavailable = false
    var profile: BeeProfile?
    var comparing = false
    var scanning = false
    var message = ""
    var comparisons: [ProfileReading] = []
    var points: [ResourcePoint] { history.window(minutes) }

    func monitor() async {
        var previous = ProcessReading.current()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1), tolerance: .milliseconds(100)) }
            catch { return }
            let next = ProcessReading.current()
            unavailable = next == nil
            if let previous, let next, let point = next.change(from: previous) { history.append(point) }
            previous = next
        }
    }

    func compare(using engine: any SelfTestEngine) async {
        defer { profile = nil; scanning = false; comparing = false }
        comparisons = []
        message = ""
        let checks = Set(SelfTestID.allCases.filter { $0.area == .scan })
        do {
            for mode in BeeProfile.allCases {
                try Task.checkCancellation()
                profile = mode
                try await Task.sleep(for: .milliseconds(500))
                guard let start = ProcessReading.current() else { throw ReadingError.unavailable }
                try await Task.sleep(for: .seconds(4))
                guard let idle = ProcessReading.current()?.change(from: start) else { throw ReadingError.unavailable }
                scanning = true
                // Same synthetic scan checks in the same order for every profile.
                try await Task.sleep(for: .milliseconds(250))
                guard let before = ProcessReading.current() else { throw ReadingError.unavailable }
                let run = engine.start(checks)
                let result = await withTaskCancellationHandler {
                    await run.report
                } onCancel: { run.cancel() }
                try Task.checkCancellation()
                guard result.allPassed, result.cleanedUp else {
                    message = result.cleanedUp ? "Tarama denetimleri tamamlanamadı." : "Geçici test klasörü kaldırılamadı."
                    return
                }
                guard let scan = ProcessReading.current()?.change(from: before) else { throw ReadingError.unavailable }
                comparisons.append(.init(profile: mode, idle: idle, scan: scan))
                scanning = false
            }
            message = "Karşılaştırma tamamlandı."
        } catch is CancellationError { message = "Karşılaştırma durduruldu." }
        catch { message = "Süreç sayaçları okunamadı." }
    }

    private enum ReadingError: Error { case unavailable }

    var report: String {
        var lines = ["Arın · Son \(minutes) dk · \(points.count) örnek", "Anlık / ortalama / en yüksek"]
        let window = points
        for metric in ResourceMetric.allCases {
            let values = window.compactMap { $0[metric] }
            let stats = [window.last?[metric], values.isEmpty ? nil : values.reduce(0,+) / Double(values.count), values.max()]
            lines.append(metric.rawValue + " · " + stats.map(metric.format).joined(separator: " / "))
        }
        if !comparisons.isEmpty {
            lines.append("Bız · Boşta 4 sn / yapay tarama · RAM dönem sonu")
            for row in comparisons {
                lines.append(row.profile.rawValue)
                for metric in ResourceMetric.allCases {
                    lines.append(metric.rawValue + " · " + metric.format(row.idle[metric]) + " / " + metric.format(row.scan[metric]))
                }
            }
        }
        lines.append("CPU %100 bir çekirdektir. Güç, süreç enerji sayacından hesaplanan tahmindir. — veri yok.")
        return lines.joined(separator: "\n")
    }
}

private extension ResourceMetric {
    var tint: Color {
        switch self {
        case .cpu: .blue
        case .memory: .mint
        case .read: .cyan
        case .write: .purple
        case .power: .orange
        }
    }
}

private struct ResourceCard: View {
    let metric: ResourceMetric
    let samples: [ResourcePoint]
    let large: Bool

    var body: some View {
        let values = samples.compactMap { $0[metric] }
        let average = values.isEmpty ? nil : values.reduce(0,+) / Double(values.count)
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label(metric.rawValue, systemImage: metric.symbol).foregroundStyle(metric.tint).bold()
                Text(metric.format(samples.last?[metric])).font(.system(size: large ? 28 : 22, weight: .semibold, design: .rounded))
                Spacer()
                if !large { graph.frame(height: 34); Image(systemName: "chevron.right").foregroundStyle(.secondary) }
            }
            if large {
                graph.frame(height: 86)
                HStack {
                    Text("\(Int((samples.last?.time ?? 0) - (samples.first?.time ?? 0))) sn önce")
                    Spacer()
                    Text("Son örnek")
                }.font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Ort.  " + metric.format(average))
                Spacer()
                Text("En yüksek  " + metric.format(values.max()))
            }.foregroundStyle(.secondary).font(.callout)
        }.monospacedDigit().padding(14).background(
            LinearGradient(colors: [metric.tint.opacity(0.15), metric.tint.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 15)
        ).overlay(RoundedRectangle(cornerRadius: 15).stroke(metric.tint.opacity(0.18)))
        .accessibilityElement(children: .combine)
    }

    private var graph: some View {
        Canvas { context, size in
            let maximum = max(samples.compactMap { $0[metric] }.max() ?? 0, 0.01)
            guard let begin = samples.first?.time, let end = samples.last?.time else { return }
            for i in 0...3 {
                let y = 4 + (size.height - 8) * CGFloat(i) / 3
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(grid, with: .color(.secondary.opacity(0.2)), style: StrokeStyle(lineWidth: 1, dash: [3,4]))
            }
            var path = Path()
            var previous: Double?
            for sample in samples {
                guard let value = sample[metric] else { previous = nil; continue }
                let x = 3 + (size.width - 6) * (sample.time - begin) / max(end - begin, 1)
                let p = CGPoint(x: x, y: size.height - 4 - (size.height - 8) * value / maximum)
                if let previous, sample.time - previous < 2.2 { path.addLine(to: p) } else { path.move(to: p) }
                if sample.time == end {
                    context.fill(Path(ellipseIn: CGRect(x: x-3, y: p.y-3, width: 6, height: 6)), with: .color(metric.tint))
                }
                previous = sample.time
            }
            context.stroke(path, with: .color(metric.tint), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        }
    }
}

struct PerformancePanel: View {
    @Bindable var model: PerformancePanelModel
    let busy: Bool
    let bee: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let samples = model.points
        VStack(spacing: 10) {
            HStack {
                Circle().fill(model.measuring && !model.unavailable ? Color.mint : Color.secondary).frame(width: 8, height: 8)
                Text(model.unavailable ? "Sayaçlar okunamadı" : model.measuring ? "Arın · 1 sn aralıkla" : "Ölçüm durdu").fontWeight(.medium)
                Spacer()
                if model.details {
                    Picker("Aralık", selection: $model.minutes) {
                        ForEach([1,5,15], id: \.self) { Text("\($0) dk").tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 185)
                } else { Text("Son \(model.minutes) dk").foregroundStyle(.secondary) }
                Button(model.measuring ? "Ölçümü durdur" : "Ölçümü başlat") { model.measuring.toggle() }
                    .disabled(model.comparing)
            }
            HStack(spacing: 12) {
                ForEach([ResourceMetric.cpu, .memory], id: \.self) { metric in
                    Button {
                        model.selected = metric
                        model.details = true
                    } label: { ResourceCard(metric: metric, samples: samples, large: model.details) }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: 20) {
                ForEach([ResourceMetric.read, .write, .power], id: \.self) { metric in
                    Button {
                        model.selected = metric
                        model.details = true
                    } label: {
                        Label(metric.rawValue + "  " + (metric == .power && samples.last?.power == nil && !samples.isEmpty
                            ? "Ölçülemedi" : metric.format(samples.last?[metric])), systemImage: metric.symbol)
                            .monospacedDigit().foregroundStyle(metric.tint)
                    }.buttonStyle(.plain)
                }
                Spacer()
            }
            if !model.comparing, model.measuring, !model.unavailable,
               let tip = model.history.advice(active: busy, bee: bee) {
                Label((bee ? "Bız öneriyor · " : "") + tip, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.details {
                if model.selected != .cpu && model.selected != .memory {
                    ResourceCard(metric: model.selected, samples: samples, large: true)
                }
                comparison
                Text("CPU %100 bir çekirdeğe karşılık gelir. RAM, Arın’ın fiziksel bellek kullanımıdır. Güç tahmini yalnızca Arın’a aittir. — veri yok.")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Bız’ın etkisi").font(.headline)
                Picker("Gösterge", selection: $model.selected) {
                    ForEach(ResourceMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 110)
                Spacer()
                Button(model.comparing ? "Karşılaştırmayı durdur" : "Karşılaştır") { model.comparing.toggle() }
                    .disabled(busy || !model.measuring)
            }
            Text("Her düzeyde 4 sn boşta beklenir, ardından aynı yapay tarama kontrolleri çalışır. RAM son değeri, diğer sütunlar dönem ortalamasını gösterir.")
                .foregroundStyle(.secondary).font(.callout)
            if reduced { Text("Sistem hareketi azalttığı için animasyonlar oynatılmıyor.").foregroundStyle(.orange) }
            if let profile = model.profile {
                ProgressView("\(profile.rawValue) · " + (model.scanning ? "Yapay tarama" : "Boşta"), value: Double(model.comparisons.count), total: Double(BeeProfile.allCases.count))
            } else if !model.message.isEmpty { Text(model.message).foregroundStyle(.secondary) }
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 7) {
                GridRow {
                    Text("Görünüm").bold()
                    Text("Boşta").bold()
                    Text("Yapay tarama").bold()
                }
                ForEach(BeeProfile.allCases, id: \.self) { mode in
                    let row = model.comparisons.first { $0.profile == mode }
                    GridRow {
                        Text(mode.rawValue).frame(width: 112, alignment: .leading)
                        bar(row?.idle[model.selected])
                        bar(row?.scan[model.selected])
                    }
                }
            }
        }.padding(15).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
    }

    private func bar(_ value: Double?) -> some View {
        let maxValue = model.comparisons.flatMap { [$0.idle[model.selected], $0.scan[model.selected]] }.compactMap { $0 }.max() ?? 0
        return HStack {
            ProgressView(value: (value ?? 0) / max(0.001, maxValue)).tint(model.selected.tint).opacity(value == nil ? 0 : 1)
            Text(model.selected.format(value)).monospacedDigit().frame(minWidth: 84, alignment: .trailing)
        }
    }
}
#endif
