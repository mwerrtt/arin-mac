import CryptoKit
import Foundation
@testable import Arin

/// Lives in the test target only.
final class FakeRestoreKeys: RestoreKeyProvider, @unchecked Sendable {
    private struct Refused: Error {}
    private let lock = NSLock()
    private var key: RestoreKey?
    private var refuses = false
    private var keepsKey = false
    private var creations = 0

    var current: RestoreKey? { lock.withLock { key } }
    var created: Int { lock.withLock { creations } }
    func refuse(_ value: Bool) { lock.withLock { refuses = value } }
    func keepKey(_ value: Bool) { lock.withLock { keepsKey = value } }
    func replace(with new: RestoreKey?) { lock.withLock { key = new } }

    func load() throws -> RestoreKey? {
        try lock.withLock {
            if refuses { throw Refused() }
            return key
        }
    }

    func create() throws -> RestoreKey {
        try lock.withLock {
            if refuses { throw Refused() }
            if let key { return key }
            creations += 1
            let new = RestoreKey(id: UUID(), key: SymmetricKey(size: .bits256))
            key = new
            return new
        }
    }

    func delete() throws {
        try lock.withLock {
            if refuses || keepsKey { throw Refused() }
            key = nil
        }
    }
}

/// Lets chosen file steps fail, or everything from one step on, as in a crash.
final class StoreFaults: @unchecked Sendable {
    private struct Injected: Error {}
    private let lock = NSLock()
    private var failing: Set<DurableFiles.Step> = []
    private var remaining: Int?
    private var crashStep: DurableFiles.Step?
    private var crashed = false
    private var hook: (@Sendable (DurableFiles.Step) -> Void)?

    var hasCrashed: Bool { lock.withLock { crashed } }
    func fail(_ steps: Set<DurableFiles.Step>) { lock.withLock { failing = steps } }
    func crash(at step: DurableFiles.Step) { lock.withLock { crashStep = step } }
    func crash(after steps: Int) { lock.withLock { remaining = steps } }
    func onStep(_ body: (@Sendable (DurableFiles.Step) -> Void)?) { lock.withLock { hook = body } }

    var files: DurableFiles {
        DurableFiles { [self] step in
            lock.withLock { hook }?(step)
            try lock.withLock {
                if let left = remaining {
                    if left == 0 { crashed = true } else { remaining = left - 1 }
                }
                if crashStep == step { crashed = true }
                if crashed || failing.contains(step) { throw Injected() }
            }
        }
    }
}
