import Foundation
import os

/// Saves cleanup summaries and daily free-space measurements as one JSON file, and
/// restore tickets as encrypted files next to it. One actor owns both, because they are
/// locked and deleted together.
/// Every change is written permanently before it becomes visible, except for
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
    /// Present while the history is being deleted.
    private static let markerName = "deleting"
    static let sampleInterval: TimeInterval = 15 * 60

    private let folder: URL
    private let retentionDays: @Sendable () -> Int
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone
    private let keys: (any RestoreKeyProvider)?
    private let files: DurableFiles

    /// Changes when a deletion starts and again when it ends. A write takes the number
    /// along when it is called and is refused if it is another one when its turn comes.
    private let epoch = OSAllocatedUnfairLock(initialState: 0)

    private enum Block: Equatable { case inUse, deletionIncomplete(Set<HistoryRemainder>) }

    private var loaded = false
    /// Nil while there is no folder, or when the folder belongs to another Arın.
    private var lock: FolderLock?
    private var block: Block?
    private var document = Document()
    private var problem: HistoryIssue?
    /// Read on first use, so that measuring never asks for the key.
    private var archive: RestoreArchive?
    /// Cleanups deleted since launch. One of them may still be reporting.
    private var deletedRuns: Set<HistoryRun.ID> = []
    private var samplesSavedAt = Date.distantPast
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(folder: URL,
         retentionDays: @escaping @Sendable () -> Int = { HistoryRetention.days() },
         now: @escaping @Sendable () -> Date = { Date() },
         timeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent },
         keys: (any RestoreKeyProvider)? = nil,
         files: DurableFiles = DurableFiles()) {
        self.folder = folder
        self.retentionDays = retentionDays
        self.now = now
        self.timeZone = timeZone
        self.keys = keys
        self.files = files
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

    /// Problem with the summaries. `status()` tells more; a history that is in use or not
    /// completely deleted is only `unreadable` here.
    func issue() -> HistoryIssue? {
        load()
        return problem ?? (block == nil ? nil : .unreadable)
    }

    /// State of the summaries and the restore tickets. The first call reads the tickets
    /// and asks for their key.
    func status() -> HistoryStoreStatus {
        load()
        let state: RestoreStoreState
        var remaining: Set<HistoryRemainder> = []
        switch block {
        case .inUse: state = .inUse
        case let .deletionIncomplete(left): (state, remaining) = (.deletionIncomplete, left)
        // The folder cannot even be opened.
        case nil where problem == .unreadable && lock == nil: state = .storageFailed
        case nil: state = openArchive().state
        }
        return HistoryStoreStatus(state: state, summaries: problem, remaining: remaining,
                                  damagedTickets: archive?.damaged ?? 0, unopenedTickets: archive?.unopenedCount ?? 0,
                                  isExcludedFromBackup: archive?.isExcludedFromBackup)
    }

    /// Tries again what `status()` reports: finishes a deletion, writes uncertain tickets
    /// once more or asks for the key.
    @discardableResult
    func retry() -> HistoryStoreStatus {
        load()
        switch block {
        case .deletionIncomplete: try? deleteAll()
        case .inUse: loaded = false
        // Reading again would forget which tickets are uncertain.
        case nil where problem == .unreadable && archive?.state != .writeUncertain: loaded = false
        case nil:
            _ = openArchive()
            archive?.retry()
        }
        let status = status()
        notify()
        return status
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
    nonisolated func begin(_ items: [ScanItem], volumes: [String],
                           appVersion: String? = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        async throws -> HistoryRun {
        try await begin(items, volumes: volumes, appVersion: appVersion, epoch: currentEpoch)
    }

    func begin(_ items: [ScanItem], volumes: [String], appVersion: String?, epoch: Int) throws -> HistoryRun {
        let run = HistoryRun(id: UUID(), startedAt: now(), finishedAt: nil, state: .running, appVersion: appVersion,
                             volumes: volumes, freeSpaceChange: nil, items: items.map(HistoryItem.init))
        try change(epoch) { $0.runs.append(run) }
        archive?.verifyBackup()
        return run
    }

    func record(_ status: HistoryStatus, for item: HistoryItem.ID, in run: HistoryRun.ID) throws {
        try change { document in
            let index = try running(run, in: document)
            guard let position = document.runs[index].items.firstIndex(where: { $0.id == item }) else {
                throw HistoryError.notFound
            }
            document.runs[index].items[position].status = status
        }
    }

    func finish(_ run: HistoryRun.ID, stopped: Bool = false, freeSpaceChange: Int64? = nil) throws {
        let date = now()
        try change { document in
            let index = try running(run, in: document)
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
        return try add(sample, on: volumeID, epoch: currentEpoch)
    }

    @discardableResult
    nonisolated func add(_ sample: VolumeSample, on volumeID: String) async throws -> VolumeDay {
        try await add(sample, on: volumeID, epoch: currentEpoch)
    }

    /// - Parameter epoch: `currentEpoch` when the sample was taken.
    @discardableResult
    func add(_ sample: VolumeSample, on volumeID: String, epoch: Int) throws -> VolumeDay {
        try requireSummaries(epoch)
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

    /// Deletes every summary, measurement and restore ticket together with the key,
    /// including files set aside as damaged. Items in the Trash are not touched, but can
    /// no longer be restored from Arın.
    ///
    /// Throws `deletionNotStarted` when nothing was deleted, and `deletionIncomplete` when
    /// something is left. After that nothing is saved until the rest is gone as well;
    /// `retry()` and the next launch continue.
    func deleteAll() throws {
        load()
        do { try claimFolder() } catch HistoryError.deletionIncomplete { /* Continue it. */ }
        // From here on a crash is noticed at the next launch, which then finishes.
        let marked = files.write(Data(), to: marker)
        guard marked == .saved else {
            if case let .deletionIncomplete(remaining) = block { throw HistoryError.deletionIncomplete(remaining) }
            // A marker that turned up later would delete what is saved from now on.
            if marked == .uncertain, !removeMarker() {
                forget()
                block = .deletionIncomplete(Set(HistoryRemainder.allCases))
                notify()
                throw HistoryError.deletionIncomplete(Set(HistoryRemainder.allCases))
            }
            throw HistoryError.deletionNotStarted
        }
        epoch.withLock { $0 += 1 }
        defer {
            epoch.withLock { $0 += 1 }
            notify()
        }
        finishDeletion()
        if case let .deletionIncomplete(remaining) = block { throw HistoryError.deletionIncomplete(remaining) }
        if keys != nil || files.exists(tickets) { _ = openArchive() }
    }

    /// Removes everything the marker stands for, and the marker last. Goes on after a
    /// failure, to leave as little as possible.
    private func finishDeletion() {
        // Memory first: whatever fails below, nothing can be written back from it.
        forget()
        var remaining: Set<HistoryRemainder> = []
        // Without the key even copies in a backup cannot be opened any more.
        if let keys {
            do {
                try files.check(.deleteKey)
                try keys.delete()
            } catch { remaining.insert(.key) }
        }
        if !RestoreArchive.deleteFiles(in: tickets, files: files) { remaining.insert(.files) }
        if !deleteSummaries() { remaining.insert(.files) }
        if remaining.isEmpty, !removeMarker() { remaining.insert(.files) }
        block = remaining.isEmpty ? nil : .deletionIncomplete(remaining)
    }

    private func forget() {
        deletedRuns.formUnion(document.runs.map(\.id))
        deletedRuns.formUnion(archive?.tickets.values.map(\.runID) ?? [])
        document = Document()
        archive = nil
        problem = nil
        samplesSavedAt = .distantPast
    }

    private func deleteSummaries() -> Bool {
        do {
            for name in try files.names(in: folder) ?? []
            where name == Self.fileName || name.hasPrefix(Self.damagedPrefix) || DurableFiles.isTemporary(name) {
                try files.remove(folder.appending(path: name))
            }
            try files.sync(folder)
            return true
        } catch {
            return false
        }
    }

    private func removeMarker() -> Bool {
        do {
            try files.remove(marker)
            try files.sync(folder)
            return true
        } catch {
            return false
        }
    }

    // MARK: Restore tickets

    /// Every ticket that can be opened, oldest first. They hold real paths: never log them.
    func restoreTickets() -> [RestoreTicket] {
        load()
        guard block == nil, lock != nil else { return [] }
        return openArchive().tickets.values.sorted { $0.createdAt < $1.createdAt }
    }

    /// Saves a new ticket or a change to one. Nothing may be moved unless this succeeds.
    nonisolated func save(_ ticket: RestoreTicket) async throws { try await save(ticket, epoch: currentEpoch) }

    func save(_ ticket: RestoreTicket, epoch: Int) throws {
        try require(epoch)
        guard !deletedRuns.contains(ticket.runID) else { throw HistoryError.deleted }
        try changeArchive { try $0.save(ticket) }
    }

    /// Removes the ticket of an item that was not moved. Unknown ones are fine.
    func removeRestoreTicket(_ id: RestoreTicket.ID) throws {
        try require(currentEpoch)
        try changeArchive { try $0.remove(id) }
    }

    private func changeArchive(_ body: (inout RestoreArchive) throws -> Void) throws {
        var updated = openArchive()
        defer {
            archive = updated
            notify()
        }
        do { try body(&updated) } catch RestoreArchive.Failure.notSaved {
            throw HistoryError.notSaved
        } catch RestoreArchive.Failure.uncertain {
            throw HistoryError.uncertain
        } catch {
            throw HistoryError.restoreUnavailable(updated.state)
        }
    }

    /// Only while the folder is ours or does not exist yet.
    private func openArchive() -> RestoreArchive {
        if let archive { return archive }
        let opened = RestoreArchive(folder: tickets, keys: keys, files: files)
        archive = opened
        return opened
    }

    // MARK: Access

    nonisolated var currentEpoch: Int { epoch.withLock { $0 } }

    /// Everything that is saved passes here first.
    private func require(_ epoch: Int) throws {
        load()
        guard epoch == currentEpoch else { throw HistoryError.deleted }
        try claimFolder()
    }

    private func requireSummaries(_ epoch: Int) throws {
        try require(epoch)
        if let problem, problem != .damaged { throw HistoryError.unavailable(problem) }
    }

    /// Makes sure that the folder exists and is locked by this process.
    private func claimFolder() throws {
        if lock?.covers(folder) != true {
            do { try files.makeFolder(folder) } catch { throw HistoryError.notSaved }
            // Another Arın may have saved something, or the folder is a different one.
            loaded = false
            load()
        }
        switch block {
        case .inUse: throw HistoryError.inUse
        case let .deletionIncomplete(remaining): throw HistoryError.deletionIncomplete(remaining)
        case nil: break
        }
        guard lock != nil else { throw HistoryError.unavailable(problem ?? .unreadable) }
    }

    // MARK: File

    private var file: URL { folder.appending(path: Self.fileName, directoryHint: .notDirectory) }
    private var marker: URL { folder.appending(path: Self.markerName, directoryHint: .notDirectory) }
    private var tickets: URL { folder.appending(path: "Restore", directoryHint: .isDirectory) }

    private func load() {
        guard !loaded else { return }
        loaded = true
        lock = nil
        block = nil
        problem = nil
        archive = nil
        document = Document()
        samplesSavedAt = .distantPast
        do {
            lock = try FolderLock(folder)
        } catch FolderLock.Failure.missing {
            return
        } catch FolderLock.Failure.inUse {
            block = .inUse
            return
        } catch {
            problem = .unreadable
            return
        }
        if files.isRegularFile(marker) {
            // The old history is not even read.
            finishDeletion()
            if block != nil { return }
        } else if files.exists(marker) {
            // Not certain, so neither delete nor show nor save anything.
            lock = nil
            problem = .unreadable
            return
        }
        for name in (try? files.names(in: folder)) ?? [] where DurableFiles.isTemporary(name) {
            try? files.remove(folder.appending(path: name))
        }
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
    private func change(_ epoch: Int? = nil, _ body: (inout Document) throws -> Void) throws {
        try requireSummaries(epoch ?? currentEpoch)
        var updated = document
        try body(&updated)
        prune(&updated)
        try save(updated)
        document = updated
        notify()
    }

    private func save(_ document: Document) throws {
        switch files.write(try JSONEncoder().encode(document), to: file) {
        case .saved: break
        case .notSaved: throw HistoryError.notSaved
        // Memory keeps the old version; the next successful save settles it.
        case .uncertain: throw HistoryError.uncertain
        }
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

    private func running(_ run: HistoryRun.ID, in document: Document) throws -> Int {
        guard let index = document.runs.firstIndex(where: { $0.id == run }) else {
            throw deletedRuns.contains(run) ? HistoryError.deleted : .notFound
        }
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
