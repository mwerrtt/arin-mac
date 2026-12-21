import Foundation

struct Volume: Equatable {
    let name: String
    let capacity: Int64
    let free: Int64

    init?(name: String, capacity: Int64, free: Int64) {
        guard capacity > 0, free >= 0, free <= capacity else { return nil }
        self.name = name
        self.capacity = capacity
        self.free = free
    }

    static func home() throws -> Volume? {
        let url = FileManager.default.homeDirectoryForCurrentUser
        let info = try url.resourceValues(forKeys: [
            .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey
        ])
        guard let total = info.volumeTotalCapacity, let available = info.volumeAvailableCapacity else {
            return nil
        }
        return Volume(name: info.volumeName ?? "Yerel disk", capacity: Int64(total), free: Int64(available))
    }

    var used: Int64 { capacity - free }
    var fractionUsed: Double { Double(used) / Double(capacity) }

    static func format(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 GB" }
        let small = bytes < 1_000_000_000
        let value = Double(bytes) / (small ? 1_000_000 : 1_000_000_000)
        if value < 0.1 { return "<0,1 MB" }
        return value.formatted(.number.precision(.fractionLength(0...1))
            .locale(Locale(identifier: "tr_TR"))) + (small ? " MB" : " GB")
    }
}

enum Appearance: String, CaseIterable {
    case system = "Sistem", light = "Açık", dark = "Koyu"
}
enum Motion: String, CaseIterable {
    case off = "Kapalı", calm = "Sakin", lively = "Canlı", interactive = "Etkileşimli"
}
enum Mode: String, CaseIterable {
    case standard = "Standart", expert = "Uzman"
}

enum Design: String, Identifiable, CaseIterable {
    case scan, results, map, protection, history, expert
    var id: String { rawValue }
    var title: String {
        switch self {
        case .scan: "Akıllı Tarama"
        case .results: "Tarama sonuçları"
        case .map: "Disk haritası"
        case .protection: "Koruma"
        case .history: "Geçmiş"
        case .expert: "Geliştirici dosyaları"
        }
    }
}

extension Bundle {
    static var assets: Bundle {
        #if SWIFT_PACKAGE
        .module
        #else
        .main
        #endif
    }
}
