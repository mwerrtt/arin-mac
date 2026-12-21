import Foundation

/// Decides what a path is, from its name and location only. Protection rules are
/// checked before any candidate rule. Anything no rule recognises is never
/// recommended: at most it is reported for review as a large file.
struct ScanRules: Sendable {
    enum Directory: Equatable {
        /// Not recognised: look inside.
        case descend
        /// Measured and listed as protected. Never selectable.
        case protect(ScanReason)
        /// Personal or app data the first release does not look into.
        case unsupported
        /// Application bundles: neither entered nor listed.
        case skip
        /// Measured as one unit and listed.
        case candidate(ScanCategory, ScanRisk, ScanReason)
    }

    struct File: Equatable {
        let category: ScanCategory
        let risk: ScanRisk
        let reason: ScanReason
    }

    let request: ScanRequest
    private let excluded: [String]
    private let projects: [String]

    static let versionControl: Set<String> = [".git", ".svn", ".hg"]
    static let virtualMachines: Set<String> = ["utm", "vmwarevm", "pvm", "vbox", "vmcx"]
    static let virtualMachineFolders: Set<String> = ["VirtualBox VMs", "Parallels", "Virtual Machines.localized"]
    static let dataLibraries: Set<String> = ["photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "fcpbundle"]
    /// `~/Library` folders holding app or personal data that only its owner should manage.
    static let unsupportedLibrary: Set<String> = [
        "Containers", "Group Containers", "Application Support", "Mobile Documents",
        "CloudStorage", "Messages", "Keychains", "Accounts", "Safari", "Cookies"
    ]
    static let installers: Set<String> = ["dmg", "pkg", "mpkg"]
    /// `~/Library/Caches` folders known to hold only re-downloadable data.
    /// Every other cache stays `review`. Extend only together with a test.
    static let knownRegenerableCaches: Set<String> = [
        "Homebrew", "pip", "Yarn", "CocoaPods", "go-build", "org.swift.swiftpm"
    ]

    init(request: ScanRequest) {
        self.request = request
        excluded = request.excluded.map(Self.path)
        projects = request.projects.map(Self.path)
    }

    static func path(_ url: URL) -> String {
        url.standardizedFileURL.path(percentEncoded: false)
    }

    static func contains(_ ancestor: String, _ path: String) -> Bool {
        path == ancestor || path.hasPrefix(ancestor.hasSuffix("/") ? ancestor : ancestor + "/")
    }

    func isExcluded(_ url: URL) -> Bool {
        let path = Self.path(url)
        return excluded.contains { Self.contains($0, path) }
    }

    func isInProject(_ url: URL) -> Bool {
        if request.discoverProjects { return true }
        let path = Self.path(url)
        return projects.contains { Self.contains($0, path) }
    }

    /// The rule of the first ancestor that protects its contents (`protect` or
    /// `unsupported`; application bundles count as unsupported), or nil.
    func ancestorRule(of url: URL) -> Directory? {
        var ancestor = URL(fileURLWithPath: "/", isDirectory: true)
        for part in url.standardizedFileURL.pathComponents.dropFirst().dropLast() {
            ancestor.append(path: part, directoryHint: .isDirectory)
            switch directory(ancestor, hasSibling: { _ in false }) {
            case let .protect(reason): return .protect(reason)
            case .unsupported, .skip: return .unsupported
            case .descend, .candidate: continue
            }
        }
        return nil
    }

    /// Looks up names next to `url` on disk, for project markers such as `package.json`.
    static func siblingExists(of url: URL) -> (String) -> Bool {
        let parent = url.deletingLastPathComponent()
        return { name in
            if case .success = ScanEntry.read(parent.appending(path: name, directoryHint: .notDirectory)) {
                return true
            }
            return false
        }
    }

    /// - Parameter hasSibling: Whether the directory's parent contains a file with this name.
    func directory(_ url: URL, hasSibling: (String) -> Bool) -> Directory {
        let parts = url.standardizedFileURL.pathComponents
        let name = parts.last ?? ""
        let ext = url.pathExtension.lowercased()
        let parent = parts.count >= 2 ? parts[parts.count - 2] : ""
        let grandparent = parts.count >= 3 ? parts[parts.count - 3] : ""

        // Protection first.
        if Self.versionControl.contains(name) { return .protect(.versionControl) }
        if Self.virtualMachines.contains(ext) || Self.virtualMachineFolders.contains(name) {
            return .protect(.virtualMachine)
        }
        if name == ".docker" { return .protect(.containerData) }
        if parent == "Library", name == "Mail" || name == "Thunderbird" { return .protect(.mailArchive) }
        if parent == "Library", Self.unsupportedLibrary.contains(name) { return .unsupported }
        if Self.dataLibraries.contains(ext) { return .unsupported }
        if ext == "app" { return .skip }

        // Candidates.
        if parent == "Caches", grandparent == "Library" {
            // Unknown caches stay with the user's judgement.
            return .candidate(.cache, Self.knownRegenerableCaches.contains(name) ? .low : .review,
                              .regenerableCache)
        }
        if name == "Build", parts.count >= 4, parts[parts.count - 3] == "DerivedData" {
            return .candidate(.developer, .review, .buildOutput)
        }
        if name == "node_modules", isInProject(url), hasSibling("package.json") {
            return .candidate(.developer, .review, .dependencyFolder)
        }
        if name == ".build", isInProject(url), hasSibling("Package.swift") {
            return .candidate(.developer, .review, .buildOutput)
        }
        return .descend
    }

    /// - Parameter atTopLevel: The file sits directly in a scanned root or a Downloads folder.
    func file(_ url: URL, size: Int64, atTopLevel: Bool) -> File? {
        if atTopLevel, Self.installers.contains(url.pathExtension.lowercased()) {
            return File(category: .installer, risk: .review, reason: .installerImage)
        }
        if size >= request.largeFileThreshold {
            return File(category: .largeFile, risk: .review, reason: .largeFile)
        }
        return nil
    }
}
