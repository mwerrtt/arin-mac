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
            .volumeNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
        ])
        // Like Finder, count purgeable space that macOS frees on demand as available.
        guard let total = info.volumeTotalCapacity,
              let available = info.volumeAvailableCapacityForImportantUsage
                ?? info.volumeAvailableCapacity.map(Int64.init) else {
            return nil
        }
        return Volume(name: info.volumeName ?? "Yerel disk", capacity: Int64(total),
                      free: min(available, Int64(total)))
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

// Raw values are stored in UserDefaults and must stay stable across languages.
// Use `title` for anything shown on screen.
enum Appearance: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: "Sistem"
        case .light: "Açık"
        case .dark: "Koyu"
        }
    }
}
enum Motion: String, CaseIterable {
    case off, calm, lively, interactive
    var title: String {
        switch self {
        case .off: "Kapalı"
        case .calm: "Sakin"
        case .lively: "Canlı"
        case .interactive: "Etkileşimli"
        }
    }
}
enum Mode: String, CaseIterable {
    case standard, expert
    var title: String {
        switch self {
        case .standard: "Standart"
        case .expert: "Uzman"
        }
    }
}

enum StoredPreferences {
    /// Versions up to 0.0.2 stored the Turkish display names.
    static let legacy: [String: [String: String]] = [
        "appearance": ["Sistem": "system", "Açık": "light", "Koyu": "dark"],
        "motion": ["Kapalı": "off", "Sakin": "calm", "Canlı": "lively", "Etkileşimli": "interactive"],
        "mode": ["Standart": "standard", "Uzman": "expert"]
    ]

    static func migrate(_ defaults: UserDefaults = .standard) {
        for (key, values) in legacy {
            if let old = defaults.string(forKey: key), let new = values[old] {
                defaults.set(new, forKey: key)
            }
        }
    }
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
