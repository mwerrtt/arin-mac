import SwiftUI

@main
struct ArinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("appearance") private var appearance = Appearance.system
    @StateObject private var scan = Inspection()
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
            CommandGroup(replacing: .appSettings) {
                Button("Ayarlar…") { settings = true }.keyboardShortcut(",", modifiers: .command)
                    #if DEBUG || ARIN_TEST_CENTER
                    .disabled(center)
                    #endif
            }
        }
    }

    private var home: some View {
        Home(settings: $settings, scan: scan)
            .sheet(isPresented: $settings) { Preferences(scan: scan) }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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
