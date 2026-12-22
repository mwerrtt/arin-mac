import Foundation

struct DiskMapProgress: Sendable {
    let processedItems: Int
    /// Measured so far, so the map can fill up live. There is no percentage: the
    /// amount of work is unknown until the end.
    let summary: DiskSummary
    /// Name of the root folder being measured, not its path.
    let currentRoot: String?
    let elapsed: Duration
}

enum DiskMapEvent: Sendable {
    case progress(DiskMapProgress)
    /// Always the last event, after a cancel as well.
    case finished(DiskMap)
}

/// Starts analyses. Every call returns a new, independent session.
protocol DiskMapEngine: Sendable {
    func start(_ request: DiskMapRequest) -> DiskMapSession
}

/// One analysis. Keep a reference while it runs: releasing the session stops it.
final class DiskMapSession: Identifiable, Sendable {
    let id = UUID()
    /// For a single listener.
    let events: AsyncStream<DiskMapEvent>
    private let task: Task<DiskMap, Never>

    /// - Parameter work: Measures and returns the map. It checks `Task.isCancelled`
    ///   between folders and then returns what it has, marked `cancelled`.
    init(work: @escaping @Sendable (_ report: @Sendable (DiskMapProgress) -> Void) async -> DiskMap) {
        let (events, continuation) = AsyncStream<DiskMapEvent>.makeStream()
        self.events = events
        task = Task.detached(priority: .utility) {
            let map = await work { continuation.yield(.progress($0)) }
            continuation.yield(.finished(map))
            continuation.finish()
            return map
        }
    }

    deinit { task.cancel() }

    var map: DiskMap {
        get async { await task.value }
    }

    /// The partial result arrives as usual, in `finished` and `map`.
    func cancel() async { task.cancel() }
}
