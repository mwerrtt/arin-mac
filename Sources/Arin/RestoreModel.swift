import SwiftUI
import UserNotifications

/// The steps of the Restore Center, shared by the real one and the example.
enum RestoreStage { case select, progress, conflict, result }

/// An open ticket as the interface shows it. Holds real paths: show them, never log them.
struct RestoreListing: Identifiable, Sendable {
    let item: RestorableItem
    let offer: RestoreOffer
    /// Nil while its disk is not connected: Arın does not keep names.
    let disk: String?

    var id: RestoreTicket.ID { item.id }
    var name: String { item.original.lastPathComponent }
    var folder: URL { item.original.deletingLastPathComponent() }
    var category: ScanCategory? { item.summary?.category }
    /// The engine checks everything again. This only decides what can be chosen.
    var canRestore: Bool {
        guard case .restore = offer else { return false }
        return item.record != nil
    }
}

extension RestoreReconciler {
    /// Looks at the disks, brings the records in line with them, and lists what is open.
    func listings() async -> [RestoreListing] {
        let epoch = store.currentEpoch
        let open = await store.restoreTickets().filter { !$0.state.isClosed }
        let looks = open.map { RestoreLooked(ticket: $0, evidence: look.evidence(for: $0)) }
        // Not saved: the records stay as they were, and the next look tries again.
        _ = try? await store.settle(looks, epoch: epoch, startup: startup())
        let evidence = Dictionary(uniqueKeysWithValues: looks.map { ($0.ticket.id, $0.evidence) })
        let volumes = look.connected()
        return await store.restorableItems().map { item in
            // Without a look, such as for an item that was moved just now: ask again later.
            let offer = evidence[item.id].map { RestoreCheck.offer(for: item.ticket, with: $0) } ?? .unavailable(.notChecked)
            return RestoreListing(item: item, offer: offer, disk: MountedVolume.holding(item.ticket, in: volumes)?.name)
        }.sorted { ($0.item.ticket.createdAt, $0.name) > ($1.item.ticket.createdAt, $1.name) }
    }
}

struct RestoreListFilter: Equatable {
    var query = ""
    /// Start of the day of the cleanup.
    var day: Date?
    var category: ScanCategory?
    /// UUID of the disk.
    var disk: String?

    func visible(_ listings: [RestoreListing], calendar: Calendar = .current) -> [RestoreListing] {
        listings.filter { listing in
            (day == nil || calendar.startOfDay(for: listing.item.ticket.createdAt) == day) &&
            (category == nil || listing.category == category) &&
            (disk == nil || listing.item.ticket.identity.volumeID == disk) &&
            (query.isEmpty || listing.item.original.path(percentEncoded: false).localizedCaseInsensitiveContains(query))
        }
    }
}

/// Drives the Restore Center with the real engine. Lives as long as the app, so that a
/// restore goes on while no window shows it.
@MainActor
final class RestoreModel: ObservableObject {
    static let shared = RestoreModel()

    /// Real items are not moved before the checks in the test account are done. Changing
    /// this is a decision of its own, together with the keychain and the bookmarks.
    nonisolated static let movesRealItems = false

    @Published private(set) var stage = RestoreStage.select
    @Published private(set) var isLoading = true
    @Published private(set) var listings: [RestoreListing] = []
    @Published private(set) var store: HistoryStoreStatus?
    @Published var filter = RestoreListFilter()
    @Published var selected: Set<RestoreTicket.ID> = []

    /// The items of this restore, in their order.
    @Published private(set) var items: [RestoreListing] = []
    @Published private(set) var results: [RestoreTicket.ID: RestoreOutcome.Status] = [:]
    @Published private(set) var active: RestoreTicket.ID?
    @Published private(set) var question: RestoreQuestion?
    /// What is in the way. Nil until it was read, and when it cannot be.
    @Published private(set) var existing: RestoreConflict.Existing?
    @Published private(set) var isStopping = false
    @Published var draft = RestoreDraft()
    /// The folder chosen for an item was refused.
    @Published private(set) var refusal: [RestoreTicket.ID: FolderComparison.Result] = [:]
    @Published var visible = false
    @Published var notify = false

    let isEnabled: Bool
    private let history: HistoryStore
    private let reconciler: RestoreReconciler
    private let restorer: TrashRestorer
    private let access: any ScopedAccess
    private var session: RestoreSession?
    private var reader: Task<Void, Never>?
    /// Folders the user chose again, for this restore only.
    private var folders: [RestoreTicket.ID: FolderPlace] = [:]
    private var scopes: [URL] = []

    init(store: HistoryStore = .shared, look: RestoreLook = RestoreLook(),
         startup: @escaping @Sendable () -> StartupVolume? = { StartupVolume.current() },
         restorer: TrashRestorer = TrashRestorer(), access: any ScopedAccess = SystemScopedAccess(),
         isEnabled: Bool = RestoreModel.movesRealItems) {
        history = store
        reconciler = RestoreReconciler(store: store, look: look, startup: startup)
        self.restorer = restorer
        self.access = access
        self.isEnabled = isEnabled
    }

    var visibleListings: [RestoreListing] { filter.visible(listings) }
    /// Hidden items are never restored, even if they were chosen before.
    var chosen: [RestoreListing] { visibleListings.filter { $0.canRestore && selected.contains($0.id) } }
    var isRunning: Bool { stage == .progress || stage == .conflict }
    var successes: Int { results.values.filter(\.isRestored).count }
    var isComplete: Bool { successes == items.count }
    var message: String {
        switch stage {
        case .select: "Geri Alma Merkezi"
        case .progress: isStopping ? "Durduruluyor" : "\(results.count) / \(items.count) tamamlandı"
        case .conflict: "Karar gerekli"
        case .result: "\(successes) / \(items.count) geri alındı"
        }
    }

    // MARK: Listing

    /// Lists the items now and after every change of the disks or the records, while the
    /// calling task runs.
    func observe() async {
        for await update in RestoreMonitor(store: history, connected: reconciler.look.connected).updates() {
            store = update.overview.store
            await refresh()
        }
    }

    func refresh() async {
        // During a restore the records are in use; its end lists them again.
        guard stage == .select else { return }
        let found = await reconciler.listings()
        store = await history.status()
        guard stage == .select else { return }
        listings = found
        selected.formIntersection(found.filter(\.canRestore).map(\.id))
        isLoading = false
    }

    func retryStore() async {
        store = await history.retry()
        await refresh()
    }

    // MARK: Restoring

    func begin() {
        guard isEnabled, stage == .select, !chosen.isEmpty else { return }
        items = chosen
        results = [:]
        start(items.compactMap(\.item.record))
    }

    /// Tries one item again, from the beginning.
    func retry(_ id: RestoreTicket.ID) async {
        guard isEnabled, stage == .result, results[id]?.canRetry == true else { return }
        stage = .progress
        results[id] = nil
        // Its disk may be back, or it was renamed in the Trash meanwhile.
        let now = await reconciler.listings().first { $0.id == id }
        guard !isStopping else {
            results[id] = .skipped(.cancelled)
            return end()
        }
        guard let record = (now ?? items.first { $0.id == id })?.item.record else {
            results[id] = .skipped(.recordUnavailable)
            return end()
        }
        start([folders[id].map(record.with) ?? record])
    }

    /// Checks a folder the user chose for an item whose original folder was not usable, and
    /// tries again if it is the right one. A recreated folder is asked about on the way.
    func choose(_ folder: URL, for id: RestoreTicket.ID) async {
        guard isEnabled, stage == .result, results[id]?.canRetry == true,
              let record = items.first(where: { $0.id == id })?.item.record else { return }
        let isOpen = access.start(folder)
        let comparison = await FolderAuthorizer(volumes: restorer.volumes, connected: restorer.connected)
            .compare(folder, with: record.folder)
        if isOpen { access.stop(folder) }
        guard comparison.canBeAccepted, let selected = comparison.selected else {
            refusal[id] = comparison.result
            return
        }
        refusal[id] = nil
        // A moved folder is still the original one; a recreated one is at its old place.
        if comparison.result == .same { folders[id] = selected }
        if !scopes.contains(folder) { scopes.append(folder) }
        await retry(id)
    }

    private func start(_ records: [TrashRecord]) {
        stage = .progress
        let session = RestoreSession(records: records, store: history, scopes: scopes, restorer: restorer, access: access)
        self.session = session
        reader = Task { [weak self] in
            for await event in session.events { self?.handle(event) }
        }
    }

    private func handle(_ event: RestoreEvent) {
        switch event {
        case let .itemStarted(progress): active = items.first { $0.item.record?.id == progress.activeItem?.id }?.id
        case let .question(asked):
            question = asked
            existing = nil
            draft = RestoreDraft()
            stage = .conflict
            if case let .conflict(conflict) = asked.kind {
                Task {
                    let found = await conflict.readExisting(volumes: restorer.volumes)
                    if question?.id == asked.id { existing = found }
                }
            }
            if !visible { RestoreAttention.ask(notify: notify) }
        case .answered:
            question = nil
            stage = .progress
        case let .itemFinished(outcome, _):
            if let id = outcome.record.ticket { results[id] = outcome.status }
            active = nil
        case .stopping: isStopping = true
        case .finished: end()
        }
    }

    private func end() {
        session = nil
        reader = nil
        active = nil
        question = nil
        isStopping = false
        stage = .result
    }

    // MARK: Looking

    /// The two items of a name conflict.
    enum Side { case existing, trashed }

    /// Verified access to one item of the open conflict, for Finder or Quick Look. Only
    /// reads; the restore goes on waiting. Close it when it is not shown any more.
    /// - Throws: `ItemAccess.Refusal`.
    func look(at side: Side, for purpose: ItemAccess.Purpose) async throws -> ItemAccess {
        guard case let .conflict(conflict) = question?.kind else { throw ItemAccess.Refusal.missing }
        let target: ItemTarget
        switch side {
        case .existing:
            guard let existing else { throw ItemAccess.Refusal.unreadable }
            target = existing.target
        case .trashed: target = ItemTarget(conflict.record.item, at: conflict.record.trashed)
        }
        return try await ItemAccess.open(target, for: purpose, scopes: scopes, access: access, volumes: restorer.volumes)
    }

    // MARK: Answers

    /// Nil when the typed name can be tried.
    var nameProblem: RestoreName.Problem? {
        draft.choice == .rename ? RestoreName.problem(in: draft.name) : nil
    }

    func decide() async {
        guard let question, case .conflict = question.kind, nameProblem == nil else { return }
        let choice: RestoreDecision.Choice = switch draft.choice {
        case .both: .keepBoth
        case .rename: .rename(draft.name)
        case .skip: .skip
        }
        await session?.answer(question.id, with: RestoreDecision(choice: choice, applyToAll: draft.applyAll && draft.choice != .rename))
    }

    func answer(useFolder: Bool) async {
        guard let question, case .folder = question.kind else { return }
        await session?.answer(question.id, useFolder: useFolder)
    }

    /// The item that is being moved finishes; the rest stay in the Trash.
    func stop() async {
        guard isRunning else { return }
        isStopping = true
        await session?.stop()
    }

    /// Before the app quits. Returns when nothing is moved any more and the records are saved.
    func stopAndWait() async {
        let running = session
        await stop()
        _ = await running?.result
    }

    func reset() async {
        guard stage == .result else { return }
        items = []
        results = [:]
        refusal = [:]
        folders = [:]
        scopes = []
        selected = []
        stage = .select
        await refresh()
    }
}

private extension TrashRecord {
    /// The same item, with its original folder where the user found it.
    func with(_ folder: FolderPlace) -> TrashRecord {
        TrashRecord(item: item, original: original, trashed: trashed, movedAt: movedAt, folder: folder,
                    fingerprint: fingerprint, ticket: ticket)
    }
}

/// Tells about a waiting question while no window shows it. Names no item.
@MainActor
enum RestoreAttention {
    static func ask(notify: Bool, title: String = "Arın · Geri alma") {
        // There is no app to notify from in a test.
        guard Bundle.main.bundleIdentifier != nil, NSApp != nil else { return }
        NSApp.requestUserAttention(.informationalRequest)
        guard notify else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = "Devam etmek için senden bir karar bekliyor."
        let request = UNNotificationRequest(identifier: "restore-question", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: { _ in })
    }

    /// False when it was refused or the app has no bundle.
    static func allow() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])) == true
    }
}
