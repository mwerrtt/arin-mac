import CryptoKit
import Foundation

/// One encrypted file per restore ticket, so that damage costs a single ticket.
/// Owned by `HistoryStore`, which holds the folder lock and runs every call in order.
struct RestoreArchive {
    enum Failure: Error { case notSaved, uncertain, unavailable }

    private let folder: URL
    private let keys: (any RestoreKeyProvider)?
    private let files: DurableFiles

    private(set) var tickets: [UUID: RestoreTicket] = [:]
    private(set) var damaged = 0
    /// Nil while there is no folder.
    private(set) var isExcludedFromBackup: Bool?
    private var key: RestoreKey?
    /// Left in place: another key, unreadable or with unknown contents.
    private var unopened: Set<UUID> = []
    /// Left in place: written by a newer version.
    private var newer: Set<UUID> = []
    /// Written, but not known to be permanent.
    private var uncertain: Set<UUID> = []
    private var uncertainRemoval = false
    private var writeFailed = false
    /// Keeps the archive closed whatever is written.
    private var obstacle: RestoreStoreState?

    /// Reads every ticket. Call it with the lock held.
    init(folder: URL, keys: (any RestoreKeyProvider)?, files: DurableFiles) {
        self.folder = folder
        self.keys = keys
        self.files = files
        load()
    }

    var unopenedCount: Int { unopened.count + newer.count }
    var fileCount: Int { tickets.count + unopenedCount + damaged }

    /// Whether every ticket that may still be used was read.
    var isComplete: Bool { obstacle == nil && unopenedCount == 0 }

    var state: RestoreStoreState {
        if let obstacle { return obstacle }
        if !newer.isEmpty { return .newerVersion }
        if !uncertain.isEmpty || uncertainRemoval { return .writeUncertain }
        return writeFailed ? .storageFailed : .ready
    }

    // MARK: Reading

    private static let asidePrefix = "damaged/"
    private var aside: URL { folder.appending(path: "damaged", directoryHint: .isDirectory) }

    private func file(_ id: UUID) -> URL {
        folder.appending(path: id.uuidString + TicketFile.suffix, directoryHint: .notDirectory)
    }

    private mutating func load() {
        defer { countDamaged() }
        var sealed: [UUID: Data] = [:]
        do {
            for name in try files.names(in: folder) ?? [] {
                if DurableFiles.isTemporary(name) {
                    // An unfinished write. Never read; if it stays, it does no harm.
                    try? files.remove(folder.appending(path: name))
                    continue
                }
                guard let id = TicketFile.id(name), files.isRegularFile(file(id)) else { continue }
                guard let data = try? files.read(file(id), limit: TicketFile.sizeLimit) else {
                    unopened.insert(id)
                    continue
                }
                switch TicketFile.version(of: data) {
                case nil: setAside(id)
                case TicketFile.version: sealed[id] = data
                case .some: newer.insert(id)
                }
            }
        } catch {
            // Not the same as empty: a new key could make existing tickets useless.
            obstacle = .storageFailed
            return
        }
        verifyBackup()

        do {
            guard let keys else { throw Failure.unavailable }
            key = try keys.load()
        } catch {
            obstacle = .keyUnavailable
            unopened.formUnion(sealed.keys)
            return
        }
        guard let key else {
            // Without tickets this is an ordinary first use.
            if !sealed.isEmpty || !unopened.isEmpty || !newer.isEmpty { obstacle = .keyMissing }
            unopened.formUnion(sealed.keys)
            return
        }
        for (id, data) in sealed {
            switch TicketFile.open(data, id: id, with: key) {
            case let .ticket(ticket): tickets[id] = ticket
            case .damaged: setAside(id)
            case .otherKey, .unknownContents: unopened.insert(id)
            }
        }
    }

    /// Moves a damaged ticket out of the way. It is kept: only deleting the history
    /// removes it.
    private mutating func setAside(_ id: UUID) {
        do {
            try files.makeFolder(aside)
            let plain = aside.appending(path: id.uuidString + TicketFile.suffix)
            let target = files.exists(plain)
                ? aside.appending(path: "\(id.uuidString)-\(UUID().uuidString)\(TicketFile.suffix)") : plain
            try files.move(file(id), to: target)
        } catch {
            unopened.insert(id)
        }
    }

    private mutating func countDamaged() {
        let names = (try? files.names(in: aside)) ?? nil
        damaged = (names ?? []).filter(isSetAsideFile).count
    }

    private func isSetAsideFile(_ name: String) -> Bool {
        TicketFile.isSetAside(name) && files.isRegularFile(aside.appending(path: name))
    }

    // MARK: Writing

    /// Saves a ticket. A new one needs `ready`; a known one may be updated after a failed
    /// write as well, because it records what has already happened.
    mutating func save(_ ticket: RestoreTicket) throws {
        let isKnown = tickets[ticket.id] != nil
        guard state == .ready || (isKnown && (state == .writeUncertain || state == .storageFailed)),
              !unopened.contains(ticket.id) else { throw Failure.unavailable }
        do {
            // Not before the first ticket, and never while there are tickets without one.
            if key == nil { key = try keys?.create() }
        } catch {
            obstacle = .keyUnavailable
        }
        guard let key else { throw Failure.unavailable }
        guard let data = try? TicketFile.seal(ticket, with: key), prepareFolder() else {
            writeFailed = true
            throw Failure.notSaved
        }
        switch files.write(data, to: file(ticket.id)) {
        case .saved:
            tickets[ticket.id] = ticket
            uncertain.remove(ticket.id)
            writeFailed = false
        case .notSaved:
            writeFailed = true
            throw Failure.notSaved
        case .uncertain:
            // Either version may be on the disk. The newer one is what really happened.
            tickets[ticket.id] = ticket
            uncertain.insert(ticket.id)
            throw Failure.uncertain
        }
    }

    /// Removes a ticket whose item was never moved. One that was not written for certain
    /// stays until it was.
    mutating func remove(_ id: UUID) throws {
        guard tickets[id] != nil else { return }
        guard !uncertain.contains(id) else { throw Failure.uncertain }
        do { try files.remove(file(id)) } catch {
            writeFailed = true
            throw Failure.notSaved
        }
        tickets[id] = nil
        do { try files.sync(folder) } catch {
            // It may come back after a power failure, where it is checked again.
            uncertainRemoval = true
            throw Failure.uncertain
        }
    }

    /// Writes uncertain tickets again from scratch: only repeating the last step could
    /// report a success that is none.
    mutating func retry() {
        // Nothing uncertain is lost: an obstacle stops every write.
        if obstacle != nil { self = RestoreArchive(folder: folder, keys: keys, files: files) }
        for id in uncertain {
            guard let ticket = tickets[id] else { continue }
            try? save(ticket)
        }
        if uncertainRemoval { uncertainRemoval = (try? files.sync(folder)) == nil }
        if writeFailed { writeFailed = !(prepareFolder() && files.canWrite(in: folder)) }
    }

    private mutating func prepareFolder() -> Bool {
        guard let created = try? files.makeFolder(folder) else { return false }
        if created || isExcludedFromBackup != true { verifyBackup() }
        return true
    }

    /// The setting is lost when the folder is created again, so it is always read back.
    mutating func verifyBackup() {
        isExcludedFromBackup = files.exists(folder) ? files.excludeFromBackup(folder) : nil
    }

    // MARK: Deleting

    /// File names of the tickets that cannot be opened, relative to the folder.
    var unreadableFiles: Set<String> {
        let names = (try? files.names(in: aside)) ?? nil
        return Set(unopened.union(newer).map(Self.fileName))
            .union((names ?? []).filter(isSetAsideFile).map { Self.asidePrefix + $0 })
    }

    static func fileName(_ id: UUID) -> String { id.uuidString + TicketFile.suffix }

    /// Deletes just these files, whether they can be opened or not.
    /// - Returns: False unless they are gone for certain.
    mutating func delete(_ names: Set<String>) -> Bool {
        var succeeded = true
        for name in names {
            let isAside = name.hasPrefix(Self.asidePrefix)
            let plain = isAside ? String(name.dropFirst(Self.asidePrefix.count)) : name
            // The names come from a file: never leave the folder because of it.
            guard isAside ? TicketFile.isSetAside(plain) : TicketFile.id(plain) != nil else { continue }
            let url = (isAside ? aside : folder).appending(path: plain, directoryHint: .notDirectory)
            guard files.isRegularFile(url) || !files.exists(url) else { continue }
            do { try files.remove(url) } catch {
                succeeded = false
                continue
            }
            if !isAside, let id = TicketFile.id(plain) {
                tickets[id] = nil
                uncertain.remove(id)
                unopened.remove(id)
                newer.remove(id)
            }
        }
        for place in [aside, folder] where files.exists(place) {
            if (try? files.sync(place)) == nil { succeeded = false }
        }
        countDamaged()
        return succeeded
    }

    /// No ticket file of any kind is left.
    var isEmpty: Bool { tickets.isEmpty && unopened.isEmpty && newer.isEmpty && damaged == 0 && obstacle != .storageFailed }

    /// Deletes every ticket, damaged and unopened ones included, but nothing that Arın did
    /// not write. The folder stays.
    /// - Returns: False unless they are gone for certain.
    static func deleteFiles(in folder: URL, files: DurableFiles) -> Bool {
        let aside = folder.appending(path: "damaged", directoryHint: .isDirectory)
        var succeeded = true
        for place in [aside, folder] {
            do {
                guard let names = try files.names(in: place) else { continue }
                for name in names {
                    let url = place.appending(path: name, directoryHint: .notDirectory)
                    let isOurs = DurableFiles.isTemporary(name) || TicketFile.id(name) != nil
                        || (place == aside && TicketFile.isSetAside(name))
                    guard isOurs, files.isRegularFile(url) else { continue }
                    do { try files.remove(url) } catch { succeeded = false }
                }
                try files.sync(place)
            } catch {
                succeeded = false
            }
        }
        // Fails when something else is in there, which is fine.
        try? files.remove(aside)
        return succeeded
    }
}

/// Format of a `.ticket` file: a readable header, then the encrypted ticket. The header
/// and the ticket number in the file name are authenticated with it, so a changed header
/// or a swapped file does not open.
enum TicketFile {
    enum Contents { case ticket(RestoreTicket), damaged, otherKey, unknownContents }

    static let suffix = ".ticket"
    static let version: UInt8 = 1
    /// Far more than two bookmarks need.
    static let sizeLimit = 1 << 20

    private static let signature = Data("ArinTkt".utf8)
    private static var headerLength: Int { signature.count + 1 + 16 }

    static func seal(_ ticket: RestoreTicket, with key: RestoreKey) throws -> Data {
        let header = signature + [version] + bytes(key.id)
        // Every call uses a new random nonce.
        let box = try AES.GCM.seal(JSONEncoder().encode(ticket), using: key.key, authenticating: header + bytes(ticket.id))
        guard let body = box.combined else { throw CryptoKitError.incorrectParameterSize }
        return header + body
    }

    /// Nil when it is not a ticket file at all.
    static func version(of data: Data) -> UInt8? {
        guard data.count > signature.count, data.starts(with: signature) else { return nil }
        let version = data[data.startIndex + signature.count]
        return version == 0 ? nil : version
    }

    static func open(_ data: Data, id: UUID, with key: RestoreKey) -> Contents {
        guard data.count > headerLength else { return .damaged }
        let header = data.prefix(headerLength)
        guard header.suffix(16) == bytes(key.id) else { return .otherKey }
        guard let box = try? AES.GCM.SealedBox(combined: data.dropFirst(headerLength)),
              let plain = try? AES.GCM.open(box, using: key.key, authenticating: header + bytes(id)) else { return .damaged }
        // Really written by Arın, so not damaged.
        guard let ticket = try? JSONDecoder().decode(RestoreTicket.self, from: plain), ticket.id == id else {
            return .unknownContents
        }
        return .ticket(ticket)
    }

    static func id(_ name: String) -> UUID? {
        guard name.hasSuffix(suffix), let id = UUID(uuidString: String(name.dropLast(suffix.count))),
              name == id.uuidString + suffix else { return nil }
        return id
    }

    /// `<ticket>.ticket`, or `<ticket>-<random>.ticket` when that name was taken.
    static func isSetAside(_ name: String) -> Bool {
        guard name.hasSuffix(suffix) else { return false }
        let stem = name.dropLast(suffix.count)
        guard stem.count == 73 else { return id(name) != nil }
        return UUID(uuidString: String(stem.prefix(36))) != nil && stem.dropFirst(36).first == "-"
            && UUID(uuidString: String(stem.suffix(36))) != nil
    }

    private static func bytes(_ id: UUID) -> Data { withUnsafeBytes(of: id.uuid) { Data($0) } }
}
