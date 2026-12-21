import Foundation

struct Volume: Equatable {
    let name: String
    let capacity: Int64
    /// Free right now, without purgeable data (`volumeAvailableCapacity`).
    let available: Int64
    /// What macOS can make available for important use, purgeable data included.
    /// Finder shows this value (`volumeAvailableCapacityForImportantUsage`).
    let availableForImportantUsage: Int64

    init?(name: String, capacity: Int64, available: Int64, availableForImportantUsage: Int64) {
        guard capacity > 0, available >= 0, available <= capacity,
              availableForImportantUsage >= 0 else { return nil }
        self.name = name
        self.capacity = capacity
        self.available = available
        // Never report less than is free right now, or more than the volume holds.
        self.availableForImportantUsage = min(max(availableForImportantUsage, available), capacity)
    }

    init?(name: String, capacity: Int64, free: Int64) {
        self.init(name: name, capacity: capacity, available: free, availableForImportantUsage: free)
    }

    static func home() throws -> Volume? {
        let url = FileManager.default.homeDirectoryForCurrentUser
        let info = try url.resourceValues(forKeys: [
            .volumeNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey
        ])
        guard let total = info.volumeTotalCapacity, let available = info.volumeAvailableCapacity else {
            return nil
        }
        return Volume(name: info.volumeName ?? "Yerel disk", capacity: Int64(total),
                      available: Int64(available),
                      availableForImportantUsage: info.volumeAvailableCapacityForImportantUsage ?? Int64(available))
    }

    /// The value the home screen shows today. Which one to show is the interface's decision.
    var free: Int64 { availableForImportantUsage }
    /// Space macOS can free on demand, such as caches and local snapshots.
    var purgeable: Int64 { availableForImportantUsage - available }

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
