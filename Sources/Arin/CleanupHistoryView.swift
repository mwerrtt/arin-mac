import SwiftUI

extension HistoryRun.State {
    var title: String {
        switch self {
        case .running: "Sürüyor"
        case .completed: "Tamamlandı"
        case .interrupted: "Kesintiye uğradı"
        case .stopped: "Durduruldu"
        }
    }
}

enum HistoryDisplay {
    static func delta(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        let prefix = bytes > 0 ? "+" : bytes < 0 ? "−" : ""
        return prefix + Volume.format(Int64(clamping: bytes.magnitude))
    }

    static func groups(_ runs: [HistoryRun], calendar: Calendar = .current) -> [(date: Date, runs: [HistoryRun])] {
        Dictionary(grouping: runs) { calendar.startOfDay(for: $0.startedAt) }
            .map { (date: $0.key, runs: $0.value.sorted { $0.startedAt > $1.startedAt }) }
            .sorted { $0.date > $1.date }
    }

    static func groupTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Bugün" }
        if Calendar.current.isDateInYesterday(date) { return "Dün" }
        return date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "tr_TR")))
    }

    static func example(at now: Date) -> (day: VolumeDay, runs: [HistoryRun]) {
        let start = Calendar.current.startOfDay(for: now)
        func time(_ hour: Double) -> Date { start.addingTimeInterval(hour * 3600) }
        func sample(_ hour: Double, _ free: Int64) -> VolumeSample {
            VolumeSample(takenAt: time(hour), available: free,
                         availableForImportantUsage: free + 8_000_000_000, capacity: 512_000_000_000)
        }
        let day = VolumeDay(volumeID: "demo", day: "demo", first: sample(8, 128_000_000_000),
                            last: sample(18, 132_200_000_000))
        func run(_ hour: Double, _ ids: [Int], _ stopped: Bool) -> HistoryRun {
            var items = ids.map { HistoryItem(ScanSample.items[$0]) }
            for i in items.indices { items[i].status = stopped && i > 0 ? .skipped(.cancelled) : .movedToTrash }
            return HistoryRun(id: UUID(), startedAt: time(hour), finishedAt: time(hour + 0.01),
                              state: stopped ? .stopped : .completed, appVersion: nil, volumes: ["demo"],
                              freeSpaceChange: 0, items: items)
        }
        return (day, [run(16.5, [0,1], false), run(11.25, [3,2], true), run(-4, [2], false)])
    }
}

struct CleanupHistoryView: View {
    @State private var runs: [HistoryRun] = []
    @State private var day: VolumeDay?
    @State private var issue: String?
    @State private var selected: HistoryRun?
    @State private var sample = HistoryDisplay.example(at: Date())
    @State private var demo = false
    @State private var volumeName = "Yerel disk"
    @State private var measurements: [VolumeDay] = []
    @Environment(\.scenePhase) private var phase

    init(example: Bool = false) { _demo = State(initialValue: example) }

    var body: some View {
        let visible = demo ? sample.runs : runs
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Temizlik geçmişi").font(.system(size: 29, weight: .bold))
                Spacer()
                RestoreLauncher()
                Picker("Veri", selection: $demo) {
                    Text("Geçmişim").tag(false)
                    Text("Örnek veriler").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            HistoryTrend(days: demo ? HistoryPoint.demoDays(sample.day) : measurements,
                         disk: demo ? "Örnek disk" : volumeName).id(demo)
            if let issue, !demo { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            if visible.isEmpty {
                ContentUnavailableView("Henüz temizlik kaydı yok", systemImage: "clock.arrow.circlepath",
                    description: Text("Provalar geçmişe eklenmez. Örnek verilerle bir oturumu inceleyebilirsin."))
            } else {
                HStack {
                    Text(demo ? "Örnek oturumlar" : "Oturumlar")
                    Spacer()
                    Text("Durum").frame(width: 145, alignment: .leading)
                    Text("Çöp Sepeti’ne taşınan").frame(width: 175, alignment: .trailing)
                    Color.clear.frame(width: 16, height: 1)
                }.font(.subheadline.bold()).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(HistoryDisplay.groups(visible), id: \.date) { group in
                            Text(HistoryDisplay.groupTitle(group.date)).font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                            ForEach(group.runs) { run in
                            Divider()
                            Button { selected = run } label: {
                                HStack {
                                    Image(systemName: "clock").foregroundStyle(Color.accentColor)
                                    Text(run.startedAt.formatted(date: .omitted, time: .shortened))
                                    Spacer()
                                    Label(run.state.title, systemImage: run.state == .completed ? "checkmark.circle" : "clock")
                                        .foregroundStyle(run.state == .completed ? Color.green : .orange)
                                        .frame(width: 145, alignment: .leading)
                                    Text("\(run.moved.count) öğe · \(Volume.format(run.moved.logicalSize))")
                                        .monospacedDigit().frame(width: 175, alignment: .trailing)
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary).frame(width: 16)
                                }.frame(height: 43).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            }
                        }
                    }.padding(.trailing, 2)
                }
            }
        }.padding(.horizontal, 44).padding(.vertical, 16)
        .environment(\.locale, Locale(identifier: "tr_TR"))
        .sheet(item: $selected) { run in HistoryDetails(run: run) }
        .task(id: demo || phase != .active) {
            guard !demo, phase == .active else { return }
            let store = HistoryStore.shared
            let changes = await store.changes()
            for await _ in changes {
                guard !Task.isCancelled else { break }
                runs = await store.runs()
                await reloadDays(store)
            }
        }
        .task(id: demo || phase != .active) {
            guard !demo, phase == .active else { return }
            let store = HistoryStore.shared
            while !Task.isCancelled {
                runs = await store.runs()
                volumeName = (try? Volume.home())?.name ?? "Yerel disk"
                do {
                    day = try await store.sample(at: FileManager.default.homeDirectoryForCurrentUser)
                    await reloadDays(store)
                    issue = day == nil ? "Bu diskte ölçüm alınamadı." : nil
                } catch { day = nil; measurements = []; issue = "Ölçüm kaydedilemedi." }
                switch await store.issue() {
                case .damaged: issue = "Hasarlı kayıt ayrıldı. Yeni geçmiş başlatıldı."
                case .unreadable: issue = "Geçmiş okunamadı. Kayıt durduruldu."
                case .newerVersion: issue = "Geçmiş için Arın’ın daha yeni bir sürümü gerekiyor."
                case nil: break
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    private func reloadDays(_ store: HistoryStore) async {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: Date())
        guard let id = day?.volumeID,
              let from = calendar.date(byAdding: .day, value: -29, to: start),
              let end = calendar.date(byAdding: .day, value: 1, to: start) else {
            measurements = []
            return
        }
        let values = await store.days(on: id, from: from, to: end)
        guard !Task.isCancelled, day?.volumeID == id else { return }
        measurements = values
    }
}

private struct HistoryDetails: View {
    let run: HistoryRun
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Oturum özeti").font(.title.bold())
                Spacer()
                Button("Kapat") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(run.state.title).foregroundStyle(.secondary)
            LabeledContent("Seçilen", value: Volume.format(run.selected.logicalSize))
            LabeledContent("Çöp Sepeti’ne taşınan", value: Volume.format(run.moved.logicalSize))
            LabeledContent("İşlem sırasında boş alan değişimi", value: HistoryDisplay.delta(run.freeSpaceChange))
            List(run.items) { item in
                HStack {
                    Label(item.category.label, systemImage: item.category.icon)
                    Spacer()
                    Text(status(item.status)).foregroundStyle(.secondary)
                    Text(Volume.format(item.logicalSize)).frame(width: 88, alignment: .trailing)
                }
            }
            Text("Özette dosya adı ve konum tutulmaz.").foregroundStyle(.secondary)
        }.padding(24).frame(width: 580, height: 400)
    }
    private func status(_ status: HistoryStatus) -> String {
        switch status.kind {
        case .pending: "Bekliyor"
        case .movedToTrash: "Taşındı"
        case .skipped: status.code.flatMap(CleanupSkipReason.init(rawValue:))?.message ?? "Atlandı"
        case .failed: "Başarısız"
        case .unknown: "Sonuç bilinmiyor"
        }
    }
}
