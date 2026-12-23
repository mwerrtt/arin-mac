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
    /// The same for a part of it. Holds the `HistoryDeletionScope`.
    private static let scopeName = "deleting-scope"
    static let sampleInterval: TimeInterval = 15 * 60

    private let folder: URL
    private let retentionDays: @Sendable () -> Int
    private let closedDays: @Sendable () -> Int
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
    private var deletedTickets: Set<RestoreTicket.ID> = []
    /// Cleanups that ended, but are still saved as running.
    private var endings: [HistoryRun.ID: Ending] = [:]
    /// Restores that are under way.
    private var restoring: Set<UUID> = []
    /// The part that `deletionIncomplete` is about; nil when it is about everything.
    private var unfinished: HistoryDeletionScope?
    private var samplesSavedAt = Date.distantPast
    private var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]

    init(folder: URL,
         retentionDays: @escaping @Sendable () -> Int = { HistoryRetention.days() },
         closedDays: @escaping @Sendable () -> Int = { RestoreRetention.days() },
         now: @escaping @Sendable () -> Date = { Date() },
         timeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent },
         keys: (any RestoreKeyProvider)? = nil,
         files: DurableFiles = DurableFiles()) {
        self.folder = folder
        self.retentionDays = retentionDays
        self.closedDays = closedDays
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
        case .deletionIncomplete:
            if let unfinished { _ = try? carryOut(unfinished) } else { try? deleteAll() }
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
        let end = Ending(state: stopped ? .stopped : .completed, date: now(), freeSpaceChange: freeSpaceChange)
        do { try close(run, end) } catch let error as HistoryError where error == .notSaved || error == .uncertain {
            // It did end. Otherwise it would count as running until the next launch.
            endings[run] = end
            throw error
        }
    }

    private struct Ending { let state: HistoryRun.State, date: Date, freeSpaceChange: Int64? }

    private func close(_ run: HistoryRun.ID, _ end: Ending) throws {
        try change { document in
            let index = try running(run, in: document)
            document.runs[index].close(end.state)
            document.runs[index].finishedAt = end.date
            document.runs[index].freeSpaceChange = end.freeSpaceChange
        }
        endings[run] = nil
    }

    /// Saves the ends that could not be saved before.
    private func closeEnded() {
        for (run, end) in endings where (try? close(run, end)) == nil {
            if !document.runs.contains(where: { $0.id == run && $0.state == .running }) { endings[run] = nil }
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
        try mark(marker, with: Data()) {
            forget()
            return .deletionIncomplete(Set(HistoryRemainder.allCases))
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

    /// Records the start of a deletion. From then on a crash is noticed at the next
    /// launch, which finishes it.
    /// - Parameter uncertain: The state to stay in when nobody knows whether the marker
    ///   is there. One that turned up later would delete what is saved from now on.
    private func mark(_ marker: URL, with data: Data, uncertain: () -> Block) throws {
        let marked = files.write(data, to: marker)
        guard marked != .saved else { return }
        if case let .deletionIncomplete(remaining) = block { throw HistoryError.deletionIncomplete(remaining) }
        if marked == .uncertain, !removeMarker(marker), case let .deletionIncomplete(remaining) = uncertain() {
            block = .deletionIncomplete(remaining)
            notify()
            throw HistoryError.deletionIncomplete(remaining)
        }
        throw HistoryError.deletionNotStarted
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
        if remaining.isEmpty, !removeMarker(marker) { remaining.insert(.files) }
        block = remaining.isEmpty ? nil : .deletionIncomplete(remaining)
    }

    private func forget() {
        unfinished = nil
        deletedTickets.formUnion(archive?.tickets.keys.map { $0 } ?? [])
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
            where name == Self.fileName || name.hasPrefix(Self.damagedPrefix) || name == Self.scopeName
                || DurableFiles.isTemporary(name) {
                try files.remove(folder.appending(path: name))
            }
            try files.sync(folder)
            return true
        } catch {
            return false
        }
    }

    private func removeMarker(_ marker: URL) -> Bool {
        do {
            try files.remove(marker)
            try files.sync(folder)
            return true
        } catch {
            return false
        }
    }

    // MARK: Deleting a period

    /// Counts what deleting `period` would remove. Changes nothing.
    func previewDeletion(of period: DeletionPeriod) throws -> HistoryDeletionPreview {
        load()
        try requireNoBlock()
        if let problem, problem != .damaged { throw HistoryError.unavailable(problem) }
        try requireNothingRunning()
        let date = now()
        let archive = openArchive()
        // Not being able to look is not the same as nothing there.
        guard archive.state != .storageFailed else { throw HistoryError.restoreUnavailable(.storageFailed) }

        var scope = HistoryDeletionScope()
        scope.runs = Set(document.runs.filter { period.contains($0.startedAt, now: date) }.map(\.id))
        for day in document.days {
            for sample in [day.first, day.last].compactMap({ $0 }) where period.contains(sample.takenAt, now: date) {
                scope.measurements.insert(.init(volumeID: day.volumeID, day: day.day, sample: sample))
            }
        }
        let known = Set(document.runs.map(\.id))
        let tickets = archive.tickets.values.filter { ticket in
            known.contains(ticket.runID) ? scope.runs.contains(ticket.runID) : period.contains(ticket.createdAt, now: date)
        }
        scope.ticketFiles = Set(tickets.map { RestoreArchive.fileName($0.id) })
        let unreadable = archive.unreadableFiles
        if period == .all {
            scope.ticketFiles.formUnion(unreadable)
            scope.setAside = Set(((try? files.names(in: folder)) ?? [])?.filter { $0.hasPrefix(Self.damagedPrefix) } ?? [])
            scope.includesKey = keys != nil
        }
        let active = tickets.filter { !$0.state.isClosed }.count
        return HistoryDeletionPreview(period: period, madeAt: date, summaries: scope.runs.count,
                                      measurements: scope.measurements.count, activeTickets: active,
                                      closedTickets: tickets.count - active,
                                      unreadableTickets: period == .all ? unreadable.count : 0,
                                      keptUnreadableTickets: period == .all ? 0 : unreadable.count, scope: scope)
    }

    /// Deletes exactly what the preview listed. Everything saved since then stays. Items in
    /// the Trash are not touched.
    ///
    /// Throws the same errors as `deleteAll()`, and `retry()` and the next launch finish
    /// this deletion as well.
    /// - Parameter givesUpRestoring: The user's separate consent. Without it a preview with
    ///   `needsTicketConsent` is refused and nothing is deleted.
    @discardableResult
    func delete(_ preview: HistoryDeletionPreview, givesUpRestoring: Bool) throws -> HistoryDeletionResult {
        guard givesUpRestoring || !preview.needsTicketConsent else { throw HistoryError.ticketConsentRequired }
        try requireSummaries(currentEpoch)
        try requireNothingRunning()
        guard !preview.isEmpty || preview.scope.includesKey else { return HistoryDeletionResult(summaries: 0, measurements: 0, tickets: 0) }
        return try carryOut(preview.scope)
    }

    private func requireNothingRunning() throws {
        closeEnded()
        guard !document.runs.contains(where: { $0.state == .running }) else { throw HistoryError.cleanupRunning }
        guard restoring.isEmpty else { throw HistoryError.restoreRunning }
    }

    private func carryOut(_ scope: HistoryDeletionScope) throws -> HistoryDeletionResult {
        load()
        do { try claimFolder() } catch HistoryError.deletionIncomplete { /* Continue it. */ }
        try mark(scopeMarker, with: JSONEncoder().encode(scope)) {
            unfinished = scope
            return .deletionIncomplete([.files])
        }
        defer { notify() }
        let result = finish(scope)
        if case let .deletionIncomplete(remaining) = block { throw HistoryError.deletionIncomplete(remaining) }
        return result
    }

    /// Like `finishDeletion()`, for the listed records only.
    @discardableResult
    private func finish(_ scope: HistoryDeletionScope) -> HistoryDeletionResult {
        var updated = document
        updated.runs.removeAll { scope.runs.contains($0.id) }
        var measurements = 0
        updated.days = updated.days.compactMap { day in
            let samples = [day.first, day.last].compactMap { $0 }
            let left = samples.filter { !scope.measurements.contains(.init(volumeID: day.volumeID, day: day.day, sample: $0)) }
            measurements += samples.count - left.count
            guard let first = left.first else { return nil }
            return VolumeDay(volumeID: day.volumeID, day: day.day, first: first, last: left.count > 1 ? left[1] : nil)
        }
        let summaries = document.runs.count - updated.runs.count
        // Memory first, as when everything is deleted.
        deletedRuns.formUnion(scope.runs)
        deletedTickets.formUnion(scope.ticketFiles.compactMap(TicketFile.id))
        document = updated

        var remaining: Set<HistoryRemainder> = []
        // Summaries that cannot be read are not replaced by a list without them.
        if let problem, problem != .damaged { remaining.insert(.files) } else if (try? save(updated)) == nil { remaining.insert(.files) }
        for name in scope.setAside where name.hasPrefix(Self.damagedPrefix) && !name.contains("/") {
            if (try? files.remove(folder.appending(path: name))) == nil { remaining.insert(.files) }
        }
        var archive = openArchive()
        let before = archive.fileCount
        if !archive.delete(scope.ticketFiles) { remaining.insert(.files) }
        let tickets = before - archive.fileCount
        self.archive = archive
        // A ticket saved since then still needs it.
        if scope.includesKey, let keys, archive.isEmpty, remaining.isEmpty {
            do {
                try files.check(.deleteKey)
                try keys.delete()
                self.archive = nil
            } catch { remaining.insert(.key) }
        }
        if remaining.isEmpty, !removeMarker(scopeMarker) { remaining.insert(.files) }
        block = remaining.isEmpty ? nil : .deletionIncomplete(remaining)
        unfinished = remaining.isEmpty ? nil : scope
        return HistoryDeletionResult(summaries: summaries, measurements: measurements, tickets: tickets)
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
        // A ticket saved after the preview outlives its cleanup and can still change.
        guard !deletedTickets.contains(ticket.id),
              !deletedRuns.contains(ticket.runID) || openArchive().tickets[ticket.id] != nil else { throw HistoryError.deleted }
        try changeArchive { try $0.save(ticket) }
    }

    /// Removes the ticket of an item that was not moved. Unknown ones are fine.
    func removeRestoreTicket(_ id: RestoreTicket.ID) throws {
        try require(currentEpoch)
        try changeArchive { try $0.remove(id) }
    }

    // MARK: Restoring

    /// Keeps the history from being deleted until `restoreEnded`.
    func restoreBegan(_ session: UUID) { restoring.insert(session) }
    func restoreEnded(_ session: UUID) { restoring.remove(session) }

    /// Records that an item is about to be moved back. Nothing may be moved unless this
    /// returns true.
    func startRestore(_ id: RestoreTicket.ID) -> Bool {
        load()
        guard block == nil, lock != nil, var ticket = openArchive().tickets[id], ticket.startRestore(at: now()) else { return false }
        return (try? save(ticket, epoch: currentEpoch)) != nil
    }

    /// Records how it ended. If that cannot be saved, the next check finds it out.
    func endRestore(_ id: RestoreTicket.ID, _ status: RestoreOutcome.Status) {
        load()
        guard block == nil, lock != nil, var ticket = openArchive().tickets[id], !ticket.state.isClosed else { return }
        switch status {
        case .restored: ticket.change(to: .restored, at: now())
        case .restoredAsCopy: ticket.change(to: .restoredAsCopy, at: now())
        // Not where it was, or not to be told: the next check looks further.
        case .skipped(.notInTrash), .skipped(.identityChanged), .skipped(.volumeIdentityUnavailable),
             .skipped(.volumeIdentityChanged): return
        case .skipped, .failed:
            guard ticket.restoreStartedAt != nil, let place = ticket.trashed else { return }
            ticket.found(in: place, at: now())
        }
        try? save(ticket, epoch: currentEpoch)
    }

    // MARK: Recovery

    /// Completes the summaries of ended cleanups with what the tickets tell. The same input
    /// can be given again: without a change nothing is written. Creates no cleanup and no
    /// item, and replaces no outcome that is known already.
    @discardableResult
    func recover(_ outcomes: [RecoveredOutcome]) throws -> HistoryRecovery {
        load()
        try requireNoBlock()
        var completed = 0, unchanged = 0, conflicting = 0, missing = 0
        var updated = document
        for outcome in outcomes {
            guard let run = updated.runs.firstIndex(where: { $0.id == outcome.runID }),
                  let item = updated.runs[run].items.firstIndex(where: { $0.id == outcome.itemID }) else {
                missing += 1
                continue
            }
            // `record` updates a running one.
            guard updated.runs[run].state != .running else { continue }
            let status = updated.runs[run].items[item].status
            switch (status.kind, outcome.result) {
            case (.unknown, .moved):
                updated.runs[run].items[item].status = .movedToTrash
                completed += 1
            case (.unknown, .notMoved):
                updated.runs[run].items[item].status = .notMoved
                completed += 1
            case (.movedToTrash, .moved), (.skipped, .notMoved), (.failed, .notMoved): unchanged += 1
            default: conflicting += 1
            }
        }
        if completed > 0 {
            let runs = updated.runs
            try change { $0.runs = runs }
        }
        return HistoryRecovery(completed: completed, unchanged: unchanged, conflicting: conflicting, missing: missing)
    }

    /// Brings the tickets and then the summaries in line with what was seen on the disks.
    /// Moves nothing. Doing it twice, or a crash in between, gives the same result.
    /// - Parameter epoch: `currentEpoch` when the tickets were read.
    func settle(_ looks: [RestoreLooked], epoch: Int, startup: StartupVolume? = nil) throws -> RestoreReconciliation {
        try require(epoch)
        guard restoring.isEmpty else { throw HistoryError.restoreRunning }
        closeEnded()
        let date = now()
        let running = Set(document.runs.filter { $0.state == .running }.map(\.id))
        var changed: [RestoreTicket] = [], discarded: [RestoreTicket] = []
        for look in looks where !running.contains(look.ticket.runID) {
            // Changed since it was read: what was seen is about the past.
            guard openArchive().tickets[look.ticket.id] == look.ticket else { continue }
            switch RestoreCheck.update(look.ticket, with: look.evidence, at: date, startup: startup) {
            case .discard: discarded.append(look.ticket)
            case let .keep(ticket):
                if ticket.state != look.ticket.state || ticket.trashed != look.ticket.trashed
                    || ticket.restoreStartedAt != look.ticket.restoreStartedAt { changed.append(ticket) }
            }
        }
        var updated = 0, failed = 0
        for ticket in changed {
            do {
                try save(ticket, epoch: epoch)
                updated += 1
            } catch { failed += 1 }
        }

        // The summary first: a ticket is only removed once nothing depends on it.
        let seen = openArchive().tickets.values.filter { $0.trashed != nil && !running.contains($0.runID) }
        let outcomes = seen.map { RecoveredOutcome(runID: $0.runID, itemID: $0.itemID, result: .moved) }
            + discarded.map { RecoveredOutcome(runID: $0.runID, itemID: $0.itemID, result: .notMoved) }
        guard let recovery = try? recover(outcomes) else {
            return RestoreReconciliation(updated: updated, removed: 0, failed: failed + discarded.count, history: nil)
        }
        let all = Array(openArchive().tickets.values)
        let kept = Set(RestoreRetention.kept(all, days: closedDays(), now: date).map(\.id))
        var removed = 0
        for id in Set(discarded.map(\.id)).union(all.map(\.id).filter { !kept.contains($0) }) {
            do {
                try removeRestoreTicket(id)
                removed += 1
            } catch { failed += 1 }
        }
        return RestoreReconciliation(updated: updated, removed: removed, failed: failed, history: recovery)
    }

    /// Summaries by cleanup and item, for the tickets that belong to them.
    func restorableItems() -> [RestorableItem] {
        let tickets = restoreTickets().filter { !$0.state.isClosed }
        let runs = Dictionary(document.runs.map { ($0.id, $0) }) { first, _ in first }
        return tickets.map { ticket in
            let run = runs[ticket.runID]
            return RestorableItem(ticket: ticket, cleanedAt: run?.startedAt, summary: run?.items.first { $0.id == ticket.itemID })
        }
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
        try requireNoBlock()
        guard lock != nil else { throw HistoryError.unavailable(problem ?? .unreadable) }
    }

    private func requireNoBlock() throws {
        switch block {
        case .inUse: throw HistoryError.inUse
        case let .deletionIncomplete(remaining): throw HistoryError.deletionIncomplete(remaining)
        case nil: break
        }
    }

    // MARK: File

    private var file: URL { folder.appending(path: Self.fileName, directoryHint: .notDirectory) }
    private var marker: URL { folder.appending(path: Self.markerName, directoryHint: .notDirectory) }
    private var scopeMarker: URL { folder.appending(path: Self.scopeName, directoryHint: .notDirectory) }
    private var tickets: URL { folder.appending(path: "Restore", directoryHint: .isDirectory) }

    private func load() {
        guard !loaded else { return }
        loaded = true
        readFolder()
        // Before anything is shown. An unreadable scope deletes nothing.
        guard lock != nil, block == nil, files.isRegularFile(scopeMarker) else { return }
        guard let data = try? files.read(scopeMarker, limit: 1 << 24) else {
            lock = nil
            problem = .unreadable
            return
        }
        if let scope = HistoryDeletionScope.decode(data) { finish(scope) } else { _ = removeMarker(scopeMarker) }
    }

    private func readFolder() {
        lock = nil
        block = nil
        unfinished = nil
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
        if document.runs.contains(where: { $0.state != .running && $0.startedAt < limit }), let needed = neededRuns() {
            document.runs.removeAll { $0.state != .running && $0.startedAt < limit && !needed.contains($0.id) }
        }
        document.days.removeAll { $0.day < oldestDay }
        return document.runs.count + document.days.count != before
    }

    /// Cleanups with an item that may still be restored. Nil when nobody can tell, because
    /// some tickets cannot be read: then no summary expires. The key is only asked for when
    /// there are tickets.
    private func neededRuns() -> Set<HistoryRun.ID>? {
        guard let names = try? files.names(in: tickets) ?? [] else { return nil }
        guard names.contains(where: { TicketFile.id($0) != nil }) else { return [] }
        let archive = openArchive()
        return archive.isComplete ? RestoreRetention.protectedRuns(Array(archive.tickets.values)) : nil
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
