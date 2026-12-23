import Foundation

/// Saves cleanup summaries and daily free-space measurements as one JSON file.
/// Every change is written atomically before it becomes visible, except for
/// repeated measurements, which reach the disk at most every 15 minutes.
actor HistoryStore {
    static let shared = HistoryStore(folder: .applicationSupportDirectory
        .appending(path: "Arin/History", directoryHint: .isDirectory))

    private struct Document: Codable {
        static let version = 1
        var schemaVersion = Document.version
        var runs: [HistoryRun] = []
        var days: [VolumeDay] = []
    }

    private struct Header: Decodable { let schemaVersion: Int }

    private static let fileName = "summary.json"
    private static let damagedPrefix = "summary.corrupt-"
    static let sampleInterval: TimeInterval = 15 * 60

    private let folder: URL
    private let retentionDays: @Sendable () -> Int
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone

    private var loaded = false
    private var document = Document()
    private var problem: HistoryIssue?
    private var samplesSavedAt = Date.distantPast
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(folder: URL,
         retentionDays: @escaping @Sendable () -> Int = { HistoryRetention.days() },
         now: @escaping @Sendable () -> Date = { Date() },
         timeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent }) {
        self.folder = folder
        self.retentionDays = retentionDays
        self.now = now
        self.timeZone = timeZone
    }

    // MARK: Reading

    /// Newest first.
    func runs(limit: Int = .max) -> [HistoryRun] {
        load()
        return Array(document.runs.reversed().prefix(max(0, limit)))
    }

    /// The last completed cleanup of exactly these disks, for a comparison. Stopped and
    /// interrupted ones are partial and left out, and so are cleanups that involved another
    /// disk as well: their figures cannot be split by disk.
    /// - Parameters:
    ///   - volumeIDs: Volume UUIDs, in any order. Nil when one of them is blank.
    ///   - run: The cleanup to compare with, which is never its own predecessor. Leave it
    ///     out for a dry run, which is not in the history.
    func previousCompleted(on volumeIDs: [String], before run: HistoryRun.ID? = nil) -> HistoryRun? {
        load()
        let wanted = Set(volumeIDs)
        guard !wanted.isEmpty, wanted.allSatisfy(FileIdentity.isUsable) else { return nil }
        var earlier = document.runs[...]
        if let run {
            guard let index = earlier.firstIndex(where: { $0.id == run }) else { return nil }
            earlier = earlier[..<index]
        }
        return earlier.last { $0.state == .completed && Set($0.volumes) == wanted }
    }

    /// Today's measurements of a volume, or nil when there are none yet.
    func today(on volumeID: String) -> VolumeDay? {
        load()
        let today = day(of: now())
        return document.days.last { $0.volumeID == volumeID && $0.day == today }
    }

    /// Measured days of one volume, oldest first, from the local day of `start` up to
    /// but not including the local day of `end`. Times of day are ignored: to include
    /// today, pass tomorrow. Days without a measurement are left out, not filled in.
    func days(on volumeID: String, from start: Date, to end: Date) -> [VolumeDay] {
        load()
        let first = day(of: start), limit = day(of: end)
        return document.days
            .filter { $0.volumeID == volumeID && $0.day >= first && $0.day < limit }
            .sorted { $0.day < $1.day }
    }

    func issue() -> HistoryIssue? {
        load()
        return problem
    }

    /// Yields after every change; read the values again then.
    func changes() -> AsyncStream<Void> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        return stream
    }

    // MARK: Cleanups

    /// Saves a new cleanup with every item pending. Call it before the first move,
    /// so a crash still leaves a trace.
    func begin(_ items: [ScanItem], volumes: [String],
               appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        throws -> HistoryRun {
        let run = HistoryRun(id: UUID(), startedAt: now(), finishedAt: nil, state: .running, appVersion: appVersion,
                             volumes: volumes, freeSpaceChange: nil, items: items.map(HistoryItem.init))
        try change { $0.runs.append(run) }
        return run
    }

    func record(_ status: HistoryStatus, for item: HistoryItem.ID, in run: HistoryRun.ID) throws {
        try change { document in
            let index = try Self.running(run, in: document)
            guard let position = document.runs[index].items.firstIndex(where: { $0.id == item }) else {
                throw HistoryError.notFound
            }
            document.runs[index].items[position].status = status
        }
    }

    func finish(_ run: HistoryRun.ID, stopped: Bool = false, freeSpaceChange: Int64? = nil) throws {
        let date = now()
        try change { document in
            let index = try Self.running(run, in: document)
            document.runs[index].close(stopped ? .stopped : .completed)
            document.runs[index].finishedAt = date
            document.runs[index].freeSpaceChange = freeSpaceChange
        }
    }

    // MARK: Measurements

    /// Measures the volume that holds `location` and returns its day so far.
    /// Nil when the volume cannot be measured or has no permanent identifier.
    @discardableResult
    func sample(at location: URL) throws -> VolumeDay? {
        guard let (volumeID, sample) = VolumeSample.measure(at: location, date: now()) else { return nil }
        return try add(sample, on: volumeID)
    }

    @discardableResult
    func add(_ sample: VolumeSample, on volumeID: String) throws -> VolumeDay {
        load()
        if let problem, problem != .damaged { throw HistoryError.unavailable(problem) }
        let key = day(of: sample.takenAt)
        var updated = document
        let result: VolumeDay
        let isFirst: Bool
        if let index = updated.days.lastIndex(where: { $0.volumeID == volumeID && $0.day == key }),
           updated.days[index].first.capacity == sample.capacity {
            isFirst = false
            updated.days[index].last = sample
            result = updated.days[index]
        } else {
            // A new day, or a resized volume, where a comparison would mean nothing.
            isFirst = true
            updated.days.removeAll { $0.volumeID == volumeID && $0.day == key }
            result = VolumeDay(volumeID: volumeID, day: key, first: sample, last: nil)
            updated.days.append(result)
        }
        let sinceSave = sample.takenAt.timeIntervalSince(samplesSavedAt)
        // A negative interval means the clock was set back.
        if isFirst || sinceSave < 0 || sinceSave >= Self.sampleInterval {
            prune(&updated)
            try save(updated)
            samplesSavedAt = sample.takenAt
        }
        document = updated
        notify()
        return result
    }

    // MARK: Deleting

    /// Call after the user changes the retention period.
    func applyRetention() throws { try change { _ in } }

    /// Deletes every summary and measurement, including files set aside as damaged.
    /// Items in the Trash are not touched.
    func deleteAll() throws {
        let files = FileManager.default
        let names: [String]
        do {
            names = try files.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        } catch CocoaError.fileReadNoSuchFile {
            names = []
        }
        for name in names where name == Self.fileName || name.hasPrefix(Self.damagedPrefix) {
            try files.removeItem(at: folder.appending(path: name))
        }
        loaded = true
        document = Document()
        problem = nil
        samplesSavedAt = .distantPast
        notify()
    }

    // MARK: File

    private var file: URL { folder.appending(path: Self.fileName) }

    private func load() {
        guard !loaded else { return }
        loaded = true
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return
        } catch {
            problem = .unreadable
            return
        }
        let decoder = JSONDecoder()
        if let header = try? decoder.decode(Header.self, from: data), header.schemaVersion > Document.version {
            problem = .newerVersion
            return
        }
        guard var saved = try? decoder.decode(Document.self, from: data), saved.schemaVersion == Document.version else {
            let aside = folder.appending(path: Self.damagedPrefix + UUID().uuidString + ".json")
            let moved: Void? = try? FileManager.default.moveItem(at: file, to: aside)
            problem = moved == nil ? .unreadable : .damaged
            return
        }
        // Nothing can be running yet: the app quit during these.
        let interrupted = saved.runs.indices.filter { saved.runs[$0].state == .running }
        for index in interrupted { saved.runs[index].close(.interrupted) }
        let pruned = prune(&saved)
        document = saved
        // If this fails, the next launch does it again.
        if pruned || !interrupted.isEmpty { try? save(saved) }
    }

    /// Applies a change to a copy, so a failed save leaves memory and disk in step.
    private func change(_ body: (inout Document) throws -> Void) throws {
        load()
        if let problem, problem != .damaged { throw HistoryError.unavailable(problem) }
        var updated = document
        try body(&updated)
        prune(&updated)
        try save(updated)
        document = updated
        notify()
    }

    private func save(_ document: Document) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(document).write(to: file, options: .atomic)
    }

    @discardableResult
    private func prune(_ document: inout Document) -> Bool {
        let before = document.runs.count + document.days.count
        let limit = now().addingTimeInterval(-Double(max(1, retentionDays())) * 86_400)
        let oldestDay = day(of: limit)
        document.runs.removeAll { $0.state != .running && $0.startedAt < limit }
        document.days.removeAll { $0.day < oldestDay }
        return document.runs.count + document.days.count != before
    }

    private static func running(_ run: HistoryRun.ID, in document: Document) throws -> Int {
        guard let index = document.runs.firstIndex(where: { $0.id == run }) else { throw HistoryError.notFound }
        guard document.runs[index].state == .running else { throw HistoryError.notRunning }
        return index
    }

    /// Gregorian whatever the user's calendar is, so stored days sort and compare.
    private func day(of date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone()
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func notify() { listeners.values.forEach { $0.yield() } }
    private func removeListener(_ id: UUID) { listeners[id] = nil }
}

private extension HistoryRun {
    /// Items without a saved outcome become `unknown`, never "moved" or "not moved".
    mutating func close(_ state: State) {
        self.state = state
        for index in items.indices where items[index].status == .pending { items[index].status = .unknown }
    }
}

extension VolumeSample {
    static func measure(at location: URL, date: Date = Date()) -> (volumeID: String, sample: VolumeSample)? {
        // A fresh URL: resource values are cached per URL.
        let url = URL(fileURLWithPath: location.path(percentEncoded: false))
        guard let info = try? url.resourceValues(forKeys: [
            .volumeUUIDStringKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey
        ]), let volumeID = info.volumeUUIDString,
            let capacity = info.volumeTotalCapacity, let available = info.volumeAvailableCapacity,
            // Reuses the plausibility checks of the home screen.
            let volume = Volume(name: "", capacity: Int64(capacity), available: Int64(available),
                                availableForImportantUsage: info.volumeAvailableCapacityForImportantUsage
                                    ?? Int64(available))
        else { return nil }
        return (volumeID, VolumeSample(takenAt: date, available: volume.available,
                                       availableForImportantUsage: volume.availableForImportantUsage,
                                       capacity: volume.capacity))
    }
}
