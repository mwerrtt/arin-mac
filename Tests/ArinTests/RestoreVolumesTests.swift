import AppKit
import XCTest
@testable import Arin

/// Volume information only: no folder is opened and no disk is changed.
final class RestoreVolumesTests: XCTestCase {
    private let system = StartupVolume.Facts(mountPoint: "/", id: "D", isRoot: true, ownID: "S")
    private let data = StartupVolume.Facts(mountPoint: "/System/Volumes/Data", id: "D", isRoot: true, ownID: "D")

    private func ticket(on volume: String) -> RestoreTicket {
        RestoreTicket(runID: UUID(), itemID: UUID(), kind: .file, identity: FileIdentity(volumeID: volume, inode: 1),
                      original: "/ornek", at: .now)
    }

    /// The system volume's own UUID differs and must not become the identity.
    func testStartupDiskIsTheDataVolume() {
        XCTAssertEqual(StartupVolume.verified(system: system, data: data)?.id, "D")
    }

    func testAnyDoubtMeansNoStartupDisk() {
        let doubts: [(String, (inout StartupVolume.Facts, inout StartupVolume.Facts) -> Void)] = [
            ("sistem kimliği yok", { system, _ in system.id = nil }),
            ("veri kimliği yok", { _, data in data.id = nil }),
            ("ikisi de boş", { $0.id = ""; $1.id = ""; $1.ownID = "" }),
            ("ikisi de boşluk", { $0.id = " "; $1.id = " "; $1.ownID = " " }),
            ("ayrı diskler", { system, _ in system.id = "S" }),
            ("kök değil", { system, _ in system.isRoot = false }),
            ("veri birimi başka diskin", { _, data in data.isRoot = false }),
            ("kök bilinmiyor", { _, data in data.isRoot = nil }),
            ("kendi kimliği farklı", { _, data in data.ownID = "X" }),
            ("kendi kimliği okunamadı", { _, data in data.ownID = nil }),
            ("veri birimi bağlı değil", { _, data in data.mountPoint = "/" }),
            ("bağlantı noktası okunamadı", { system, _ in system.mountPoint = nil })
        ]
        for (name, change) in doubts {
            var system = system, data = data
            change(&system, &data)
            XCTAssertNil(StartupVolume.verified(system: system, data: data), name)
        }
    }

    /// The real startup disk: it must be found, and with the UUID a ticket would hold.
    func testThisMacsStartupDisk() throws {
        let startup = try XCTUnwrap(StartupVolume.current())
        let home = try XCTUnwrap(getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) })
        var info = statfs()
        XCTAssertEqual(statfs(home, &info), 0)
        let mount = withUnsafeBytes(of: info.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        try XCTSkipUnless(mount == StartupVolume.dataRoot, "Ev klasörü başka bir diskte")
        let values = try URL(filePath: home, directoryHint: .isDirectory).resourceValues(forKeys: [.volumeUUIDStringKey])
        XCTAssertEqual(values.volumeUUIDString, startup.id)
        XCTAssertNotNil(MountedVolume.holding(ticket(on: startup.id), in: MountedVolume.connected()))
    }

    func testSystemAndDataVolumeAreOneDisk() {
        let root = MountedVolume(id: "D", name: "Macintosh HD", root: "/")
        let data = MountedVolume(id: "D", name: "Data", root: "/System/Volumes/Data")
        let copy = MountedVolume(id: "D", name: "Kopya", root: "/Volumes/Kopya")
        XCTAssertEqual(MountedVolume.holding(ticket(on: "D"), in: [data, root]), root)
        XCTAssertNil(MountedVolume.holding(ticket(on: "D"), in: [root, data, copy]))
        // macOS lists mount points with a trailing slash.
        let listed = MountedVolume(id: "D", name: "Data", root: "/System/Volumes/Data/")
        XCTAssertEqual(MountedVolume.holding(ticket(on: "D"), in: [listed, root]), root)
        XCTAssertEqual(root.root, "/")
    }

    func testMountAndUnmountAreReported() async {
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            let center = NotificationCenter()
            var events = VolumeEvents.changes(in: center).makeAsyncIterator()
            // Sent before anyone waits: must not be lost.
            center.post(name: name, object: nil)
            let event: Void? = await events.next()
            XCTAssertNotNil(event, name.rawValue)
        }
    }

    func testListeningEndsWithItsTask() async {
        let center = CountingCenter()
        let stream = VolumeEvents.changes(in: center)
        XCTAssertEqual(center.count, 2)
        let listener = Task { for await _ in stream {} }
        listener.cancel()
        await listener.value
        XCTAssertEqual(center.count, 0)
    }
}

private final class CountingCenter: NotificationCenter, @unchecked Sendable {
    private let lock = NSLock()
    private var observers = 0
    var count: Int { lock.withLock { observers } }

    override func addObserver(forName name: NSNotification.Name?, object: Any?, queue: OperationQueue?,
                              using block: @escaping @Sendable (Notification) -> Void) -> NSObjectProtocol {
        lock.withLock { observers += 1 }
        return super.addObserver(forName: name, object: object, queue: queue, using: block)
    }

    override func removeObserver(_ observer: Any) {
        lock.withLock { observers -= 1 }
        super.removeObserver(observer)
    }
}
