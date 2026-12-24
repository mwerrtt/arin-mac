import SwiftUI

@main
struct ArinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("appearance") private var appearance = Appearance.system
    @StateObject private var scan = Inspection()
    @StateObject private var restore = RestoreModel.shared
    @StateObject private var example = RestoreDemo()
    @State private var showsExample = false
    @State private var settings = false

    #if ARIN_TEST_CENTER
    @State private var center = true
    #elseif DEBUG
    @State private var center = false
    #endif

    init() { StoredPreferences.migrate() }

    var body: some Scene {
        Window("Arın", id: "home") {
            #if DEBUG || ARIN_TEST_CENTER
            if center {
                TestCenter { center = false }.preferredColorScheme(appearance.scheme)
            } else {
                home
            }
            #else
            home
            #endif
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 980, height: 636)
        .commands {
            #if DEBUG || ARIN_TEST_CENTER
            CommandMenu("Geliştirici") {
                Button("Test Merkezi…") { center = true }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(settings || center)
            }
            #endif
            CommandMenu("Geri alma") {
                RestoreLauncher()
            }
            CommandGroup(replacing: .appSettings) {
                Button("Ayarlar…") { settings = true }.keyboardShortcut(",", modifiers: .command)
                    #if DEBUG || ARIN_TEST_CENTER
                    .disabled(center)
                    #endif
            }
        }
        Window("Geri Alma Merkezi", id: "restore") {
            RestoreHome(live: restore, example: example, showsExample: $showsExample, logAccess: scan.logAccess).preferredColorScheme(appearance.scheme)
        }
        .defaultSize(width: 990, height: 680)
        .windowResizability(.contentMinSize)
        // The real restore comes first; the example only shows while there is none.
        MenuBarExtra(isInserted: .constant(isLive || example.stage != .select)) {
            Text(isLive ? "Arın · Geri alma" : "Arın · Örnek işlem")
            Text(menuTitle)
            RestoreLauncher()
            if isLive, restore.isRunning {
                Button("Durdur") { Task { await restore.stop() } }.disabled(restore.isStopping)
            } else if !isLive, example.stage == .progress {
                Button("Durdur") { example.stop() }.disabled(example.stopping)
            }
        } label: {
            Label(menuTitle, systemImage: (isLive ? restore.stage : example.stage) == .conflict
                  ? "exclamationmark.bubble.fill" : "arrow.uturn.backward.circle")
                .labelStyle(.titleAndIcon)
        }
    }

    private var isLive: Bool { restore.stage != .select }
    private var menuTitle: String { isLive ? restore.message : example.message }

    private var home: some View {
        Home(settings: $settings, scan: scan)
            .sheet(isPresented: $settings) { Preferences(scan: scan) }
            // After a crash: find out what really happened before anything else is moved.
            .task { await restore.refresh() }
            .preferredColorScheme(appearance.scheme)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if ScanProbe.isRequested { ScanProbe.run() }
        if MapProbe.isRequested { MapProbe.run() }
        if SelfTestCommand.isRequested { SelfTestCommand.run() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !RestoreDemo.keepsMenu && RestoreModel.shared.stage == .select
    }

    /// Quitting during a restore would leave items half way through the list.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let restore = RestoreModel.shared
        guard restore.isRunning else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Geri alma sürüyor"
        alert.informativeText = "Çıkarsan taşınmakta olan öğe tamamlanır, kalanlar Çöp Sepeti’nde bekler. Sonra kaldığın yerden sürdürebilirsin."
        alert.addButton(withTitle: "Geri almayı sürdür")
        alert.addButton(withTitle: "Durdur ve çık")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await restore.stopAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension Appearance {
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
