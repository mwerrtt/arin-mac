import AppKit

/// Developer check for what the disk map can read inside the sandbox, started only
/// with `--map-probe`. Start it with `open`, so that macOS asks for access in
/// Arın's name and not in Terminal's:
///
///     open -n -W --stdout /tmp/map-probe.txt "dist/Arın.app" --args --map-probe
///
/// Cancelling the folder picker ends the check at once. To see what is readable
/// without any selection, ask for it with `--map-probe --no-selection`.
///
/// Read-only: lists folders and reads metadata, never opens a file, and does not
/// make iCloud download anything. The output holds only the fixed labels below,
/// counts, sizes and error codes, never a path, file name or user name.
enum MapProbe {
    static var isRequested: Bool { CommandLine.arguments.contains("--map-probe") }

    /// What the user asked for.
    enum Choice: Equatable {
        /// The picker was cancelled: check nothing.
        case cancelled
        /// Asked for with `--no-selection`: only the standard places.
        case noSelection
        case folders([String])
    }

    @MainActor static func run() {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        let choice = CommandLine.arguments.contains("--no-selection") ? Choice.noSelection : pick(startingAt: home)
        Task {
            let succeeded = await Task.detached(priority: .userInitiated) {
                Prober(home: home, emit: emit).run(choice)
            }.value
            if !succeeded { exit(EXIT_FAILURE) }
            NSApp.terminate(nil)
        }
    }

    @MainActor private static func pick(startingAt home: String) -> Choice {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.showsHiddenFiles = true
        panel.message = "Disk haritası denemesi: önce ev klasörünü seç. Dosyalar açılmaz, değiştirilmez ve indirilmez. " +
            "macOS bazı klasörler için ayrıca izin sorabilir."
        panel.prompt = "Ölç"
        // Opens in the home folder, so confirming without another choice picks it.
        panel.directoryURL = URL(filePath: home, directoryHint: .isDirectory)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return .cancelled }
        return .folders(panel.urls.map { $0.path(percentEncoded: false) })
    }

    private static func emit(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    /// The checks themselves, without a window, so tests can run them on a temporary folder.
    struct Prober {
        /// Real home folder; `NSHomeDirectory()` is the container inside the sandbox.
        let home: String
        /// Stops measuring one selected folder after this time.
        var timeLimit: Duration = .seconds(120)
        /// Returns 0, or the error code when downloads could not be blocked.
        var blockDownloads: () -> Int32 = Prober.blockCloudDownloads
        let emit: (String) -> Void

        static let systemPlaces = [
            "/", "/Applications", "/Library", "/Library/Caches", "/System/Applications", "/Users", "/Users/Shared",
            "/opt", "/opt/homebrew", "/usr/local", "/private/var", "/private/var/db", "/private/var/folders"
        ]
        /// Standard macOS folder names, so printing them reveals nothing personal.
        static let homePlaces = [
            "", "/Desktop", "/Documents", "/Downloads", "/Movies", "/Music", "/Pictures", "/Public", "/Applications",
            "/.Trash", "/Library", "/Library/Accounts", "/Library/Application Support", "/Library/Caches",
            "/Library/Calendars", "/Library/CloudStorage", "/Library/Containers", "/Library/Cookies",
            "/Library/Developer", "/Library/Group Containers", "/Library/Mail", "/Library/Messages",
            "/Library/Mobile Documents", "/Library/Safari"
        ]

        private enum Listing {
            case names([String])
            case cloudOnly
            case failed(Int32)
        }

        /// Returns false when the check could not be done safely.
        func run(_ choice: Choice) -> Bool {
            let selected: [String]
            switch choice {
            case .cancelled:
                emit("map-probe: cancelled, nothing was checked")
                return true
            case .noSelection: selected = []
            case let .folders(paths): selected = paths
            }
            // Next to skipping cloud-only folders. Without this block nothing is read.
            let blocked = blockDownloads()
            guard blocked == 0 else {
                emit("map-probe: stopped, iCloud downloads could not be blocked (\(Self.code(blocked))), nothing was checked")
                return false
            }
            let version = ProcessInfo.processInfo.operatingSystemVersion
            emit("map-probe: macOS \(version.majorVersion).\(version.minorVersion), sandbox " +
                 (ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] == nil ? "no" : "yes") +
                 ", download block on")

            emit("places, selected folders are marked with *")
            let roots = selected.map(Self.clean)
            for place in Self.systemPlaces { check(place, label: place, roots: roots) }
            for place in Self.homePlaces { check(home + place, label: "~" + place, roots: roots) }

            if roots.isEmpty { emit("no folder selected, as asked") }
            for (index, root) in roots.enumerated() { measure(root, title: "selection \(index + 1), \(kind(root))") }
            emit("map-probe: done")
            return true
        }

        /// Makes the system refuse to download for this process, and reads the setting
        /// back to be sure.
        static func blockCloudDownloads() -> Int32 {
            guard setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                                 IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return errno }
            let setting = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS)
            if setting < 0 { return errno }
            return setting == IOPOL_MATERIALIZE_DATALESS_FILES_OFF ? 0 : ENOTSUP
        }

        // MARK: Places

        private func check(_ path: String, label: String, roots: [String]) {
            let marker = roots.contains { ScanRules.contains($0, path) } ? "*" : " "
            let clock = ContinuousClock()
            let start = clock.now
            let result: String
            switch Self.list(path) {
            case let .names(names): result = "ok, \(names.count) entries"
            case .cloudOnly: result = "cloud only, not entered"
            case let .failed(code): result = Self.code(code)
            }
            // A long time here means that macOS showed a question and waited.
            let waited = clock.now - start
            emit("\(marker) \(label): \(result)" + (waited > .seconds(1) ? ", took \(Self.seconds(waited))" : ""))
        }

        private func kind(_ root: String) -> String {
            if root == Self.clean(home) { return "home folder" }
            if root == "/" { return "startup disk" }
            return ScanRules.contains(Self.clean(home), root) ? "inside home" : "outside home"
        }

        // MARK: Measuring

        private struct Folder { let path: String; let label: String }

        private func measure(_ root: String, title: String) {
            let clock = ContinuousClock()
            let start = clock.now
            var top = stat()
            guard lstat(root, &top) == 0 else { return emit("\(title): \(Self.code(errno))") }
            guard top.st_mode & S_IFMT == S_IFDIR else { return emit("\(title): not a folder") }

            var known: [String: String] = [:]
            for place in Self.systemPlaces { known[place] = place }
            for place in Self.homePlaces { known[Self.clean(home + place)] = "~" + place }

            var seenFolders: Set<UInt64> = [top.st_ino], seenLinks = Set<UInt64>()
            var items = 0, folders = 0, repeated = 0, links = 0, cloud = 0, otherVolume = 0
            var logical: Int64 = 0, allocated: Int64 = 0
            var failures: [String: Int] = [:]
            var stack = [Folder(path: root, label: known[root] ?? "elsewhere")]
            var stopped = false

            while let folder = stack.popLast() {
                if clock.now - start > timeLimit { stopped = true; break }
                let names: [String]
                switch Self.list(folder.path) {
                case let .names(list): names = list
                case .cloudOnly: cloud += 1; continue
                case let .failed(code): failures["\(folder.label) \(Self.code(code))", default: 0] += 1; continue
                }
                folders += 1
                for name in names {
                    let path = folder.path == "/" ? "/" + name : folder.path + "/" + name
                    var info = stat()
                    guard lstat(path, &info) == 0 else {
                        failures["\(folder.label) \(Self.code(errno))", default: 0] += 1
                        continue
                    }
                    items += 1
                    // Both hold the same files again, or other disks.
                    if path == "/System/Volumes" || path == "/Volumes" { continue }
                    if info.st_dev != top.st_dev { otherVolume += 1; continue }
                    switch info.st_mode & S_IFMT {
                    case S_IFDIR:
                        guard seenFolders.insert(info.st_ino).inserted else { repeated += 1; continue }
                        stack.append(Folder(path: path, label: known[path] ?? folder.label))
                    case S_IFREG:
                        if info.st_nlink > 1, !seenLinks.insert(info.st_ino).inserted { links += 1; continue }
                        if info.st_flags & UInt32(SF_DATALESS) != 0 { cloud += 1 }
                        logical += Int64(info.st_size)
                        allocated += Int64(info.st_blocks) * 512
                    default: break
                    }
                }
            }
            emit("\(title): \(stopped ? "time limit reached" : "completed") in \(Self.seconds(clock.now - start))")
            emit("  items \(items), folders \(folders), on disk \(Volume.format(allocated)), contents \(Volume.format(logical))")
            emit("  cloud only \(cloud), other volume \(otherVolume), repeated links \(links), repeated folders \(repeated)")
            emit("  not readable: \(failures.isEmpty ? "none" : "")")
            for (reason, count) in failures.sorted(by: { $0.key < $1.key }) { emit("    \(reason): \(count)") }
        }

        // MARK: Reading

        /// Lists a folder without following a link and without entering a cloud-only one.
        private static func list(_ path: String) -> Listing {
            var info = stat()
            guard lstat(path, &info) == 0 else { return .failed(errno) }
            if info.st_flags & UInt32(SF_DATALESS) != 0 { return .cloudOnly }
            let file = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard file >= 0 else { return .failed(errno) }
            guard let folder = fdopendir(file) else {
                let code = errno
                close(file)
                return .failed(code)
            }
            defer { closedir(folder) }
            var names: [String] = []
            errno = 0
            while let entry = readdir(folder) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name != ".", name != ".." { names.append(name) }
                errno = 0
            }
            return errno == 0 ? .names(names) : .failed(errno)
        }

        /// Symbolic name only: a system message could contain a path.
        static func code(_ code: Int32) -> String {
            switch code {
            case EPERM: "EPERM"          // sandbox or privacy protection
            case EACCES: "EACCES"        // file permissions
            case ENOENT: "ENOENT"
            case ENOTDIR: "ENOTDIR"
            case ELOOP: "ELOOP"          // a link
            case EINVAL: "EINVAL"
            case ENOTSUP: "ENOTSUP"
            case EDEADLK: "EDEADLK"      // would have downloaded
            default: "errno \(code)"
            }
        }

        private static func clean(_ path: String) -> String {
            path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        }

        private static func seconds(_ duration: Duration) -> String {
            duration.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)).locale(Locale(identifier: "en_US")))
        }
    }
}
