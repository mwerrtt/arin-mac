#if DEBUG || ARIN_TEST_CENTER
import Darwin
import Foundation

enum ResourceMetric: String, CaseIterable {
    case cpu = "CPU", memory = "RAM", read = "Okuma", write = "Yazma", power = "Güç"
    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .read: "arrow.down.circle"
        case .write: "arrow.up.circle"
        case .power: "bolt"
        }
    }

    func format(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        let number = value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "tr_TR")))
        switch self {
        case .cpu: return "%" + number
        case .memory: return number + " MB"
        case .read, .write: return number + " KB/sn"
        case .power: return number + " mW"
        }
    }
}

// Counters for this process only. CPU time uses timeval seconds on both architectures.
struct ProcessReading {
    let time: Double
    let cpuSeconds: Double
    let memory: UInt64
    let read: UInt64
    let written: UInt64
    let energy: UInt64?

    static func current() -> Self? {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return nil }
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        func load<T>(_ value: inout T, _ version: Int32) -> Bool {
            withUnsafeMutablePointer(to: &value) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(getpid(), version, $0) == 0
                }
            }
        }
        let now = ProcessInfo.processInfo.systemUptime
        let cpu = seconds(usage.ru_utime) + seconds(usage.ru_stime)
        var info = rusage_info_v6()
        if load(&info, RUSAGE_INFO_V6) {
            return Self(time: now, cpuSeconds: cpu, memory: info.ri_phys_footprint,
                        read: info.ri_diskio_bytesread, written: info.ri_diskio_byteswritten,
                        energy: info.ri_energy_nj == 0 ? nil : info.ri_energy_nj)
        }
        var older = rusage_info_v4()
        guard load(&older, RUSAGE_INFO_V4) else { return nil }
        return Self(time: now, cpuSeconds: cpu, memory: older.ri_phys_footprint,
                    read: older.ri_diskio_bytesread, written: older.ri_diskio_byteswritten, energy: nil)
    }

    func change(from start: Self) -> ResourcePoint? {
        let elapsed = time - start.time
        guard elapsed > 0, cpuSeconds >= start.cpuSeconds, read >= start.read, written >= start.written else { return nil }
        var power: Double?
        if let energy, let previous = start.energy, energy >= previous {
            power = Double(energy - previous) / 1e6 / elapsed
        }
        return ResourcePoint(time: time, cpu: (cpuSeconds - start.cpuSeconds) * 100 / elapsed,
                             memory: Double(memory) / 1e6, read: Double(read - start.read) / 1000 / elapsed,
                             write: Double(written - start.written) / 1000 / elapsed, power: power)
    }
}

struct ResourcePoint {
    let time, cpu, memory, read, write: Double
    let power: Double?

    subscript(_ metric: ResourceMetric) -> Double? {
        switch metric {
        case .cpu: cpu
        case .memory: memory
        case .read: read
        case .write: write
        case .power: power
        }
    }
}

struct ResourceHistory {
    private(set) var samples: [ResourcePoint] = []

    mutating func append(_ point: ResourcePoint) {
        samples.removeAll { $0.time <= point.time - 900 }
        samples.append(point)
    }

    func window(_ minutes: Int) -> [ResourcePoint] {
        guard let end = samples.last?.time else { return [] }
        return samples.filter { $0.time > end - Double(minutes * 60) }
    }

    func advice(active: Bool, bee: Bool) -> String? {
        let last = samples.suffix(5)
        guard last.count == 5, let first = last.first, let end = last.last, end.time - first.time < 7 else { return nil }
        let cpu = active ? 25.0 : (bee ? 2.0 : 0.5)
        let ram = active ? 250.0 : (bee ? 100.0 : 60.0)
        var issues: [String] = []
        if last.allSatisfy({ $0.cpu > cpu }) {
            issues.append("CPU hedefi (\(ResourceMetric.cpu.format(cpu))) aşıldı. " +
                          (active ? "Test bitince boşta kullanımı kontrol et." : "Hareketi azaltıp yeniden karşılaştır."))
        }
        if last.allSatisfy({ $0.memory > ram }) {
            issues.append("Bellek hedefi (\(Int(ram)) MB) aşıldı. Testten sonra belleğin düşüp düşmediğini izle.")
        }
        return issues.isEmpty ? nil : issues.joined(separator: " ")
    }
}

enum BeeProfile: String, CaseIterable {
    case hidden = "Bız kapalı", still = "Hareketsiz", calm = "Sakin", lively = "Canlı", interactive = "Etkileşimli"
    var motion: Motion {
        switch self {
        case .hidden, .still: .off
        case .calm: .calm
        case .lively: .lively
        case .interactive: .interactive
        }
    }
}

struct ProfileReading {
    let profile: BeeProfile
    let idle, scan: ResourcePoint
}
#endif
