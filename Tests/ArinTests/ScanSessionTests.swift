import XCTest
@testable import Arin

final class ScanSessionTests: XCTestCase {
    private let request = ScanRequest(roots: [ScanSample.home])

    private func collect(_ session: ScanSession) async -> [ScanEvent] {
        var events: [ScanEvent] = []
        for await event in session.events { events.append(event) }
        return events
    }

    func testSampleScanCompletes() async {
        let session = SampleScanEngine(stepDelay: .zero).start(request)
        let events = await collect(session)
        let report = await session.report

        XCTAssertEqual(report.completion, .completed)
        XCTAssertEqual(report.sessionID, session.id)
        XCTAssertEqual(report.items.count, 5)
        XCTAssertEqual(report.issues.count, 1)
        XCTAssertEqual(report.total.logicalSize, 26_000_000_000)
        XCTAssertEqual(report.recommended.logicalSize, 10_400_000_000)

        guard case let .finished(last)? = events.last else { return XCTFail("finished must be last") }
        XCTAssertEqual(last.sessionID, session.id)

        let progress = events.compactMap { event -> ScanProgress? in
            if case let .progress(value) = event { return value } else { return nil }
        }
        XCTAssertEqual(progress.map(\.processedItems), progress.map(\.processedItems).sorted())
        XCTAssertEqual(progress.last?.processedItems, 6)
        XCTAssertEqual(progress.last?.fractionCompleted, 1)
        XCTAssertEqual(events.filter { if case .issue = $0 { true } else { false } }.count, 1)
    }

    func testCategoryFilterLimitsSampleItems() async {
        let session = SampleScanEngine(stepDelay: .zero).start(ScanRequest(roots: [], categories: [.cache]))
        let report = await session.report
        XCTAssertEqual(report.items.map(\.category), [.cache, .cache])
        XCTAssertEqual(report.total.logicalSize, 10_400_000_000)
    }

    func testPauseStopsWorkAndResumeFinishes() async throws {
        let counter = Counter()
        let session = ScanSession(request: request, progressInterval: .zero) { run in
            for index in 0..<40 {
                try await run.checkpoint()
                try await Task.sleep(for: .milliseconds(5))
                await counter.increment()
                await run.skip()
                _ = index
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        await session.pause()
        try await Task.sleep(for: .milliseconds(60))
        let whilePaused = await counter.value
        try await Task.sleep(for: .milliseconds(120))
        let later = await counter.value
        XCTAssertEqual(whilePaused, later, "No work while paused")
        XCTAssertLessThan(later, 40)

        await session.resume()
        let report = await session.report
        XCTAssertEqual(report.completion, .completed)
        let finished = await counter.value
        XCTAssertEqual(finished, 40)
    }

    func testPausedScanCanBeCancelled() async throws {
        let session = SampleScanEngine(stepDelay: .milliseconds(20)).start(request)
        try await Task.sleep(for: .milliseconds(30))
        await session.pause()
        await session.cancel()
        let events = await collect(session)
        let report = await session.report

        XCTAssertEqual(report.completion, .cancelled)
        XCTAssertLessThan(report.items.count, 5)
        guard case let .finished(last)? = events.last else { return XCTFail("finished must be last") }
        XCTAssertEqual(last.completion, .cancelled)
    }

    func testCancelledScanIsNeverReportedComplete() async {
        let session = ScanSession(request: request) { run in
            await run.record(ScanSample.items[0])
            try await Task.sleep(for: .seconds(10))
        }
        await session.cancel()
        let report = await session.report
        XCTAssertEqual(report.completion, .cancelled)
    }

    func testScannerErrorIsReportedAsFailure() async {
        struct Broken: Error {}
        let session = ScanSession(request: request) { _ in throw Broken() }
        let report = await session.report
        XCTAssertEqual(report.completion, .failed)
    }

    func testNewSessionGetsNoDataFromAnOldOne() async throws {
        let engine = SampleScanEngine(stepDelay: .milliseconds(20))
        let old = engine.start(request)
        try await Task.sleep(for: .milliseconds(30))
        await old.cancel()

        let fresh = SampleScanEngine(stepDelay: .zero).start(request)
        let events = await collect(fresh)
        let oldReport = await old.report
        let freshReport = await fresh.report

        XCTAssertNotEqual(old.id, fresh.id)
        XCTAssertEqual(oldReport.completion, .cancelled)
        XCTAssertEqual(freshReport.sessionID, fresh.id)
        XCTAssertEqual(freshReport.items.count, 5)
        for case let .finished(report) in events {
            XCTAssertEqual(report.sessionID, fresh.id)
        }
    }

    func testElapsedExcludesPausedTime() async throws {
        // Almost no work and a long pause: the margin holds on slow CI machines too.
        let session = ScanSession(request: request) { run in
            for _ in 0..<3 { try await run.checkpoint() }
        }
        await session.pause()
        try await Task.sleep(for: .seconds(1))
        await session.resume()
        let report = await session.report
        XCTAssertEqual(report.completion, .completed)
        XCTAssertLessThan(report.elapsed, .milliseconds(500))
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
