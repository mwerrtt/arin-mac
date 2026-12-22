import SwiftUI

@main
struct ArinApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("appearance") private var appearance = Appearance.system
    @State private var settings = false

    init() { StoredPreferences.migrate() }

    var body: some Scene {
        Window("Arın", id: "home") {
            Home(settings: $settings)
                .sheet(isPresented: $settings) { Preferences() }
                .preferredColorScheme(appearance.scheme)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 980, height: 636)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Ayarlar…") { settings = true }.keyboardShortcut(",", modifiers: .command)
            }
        }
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
