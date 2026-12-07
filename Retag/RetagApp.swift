import RetagCore
import SwiftUI

@main
struct RetagApp: App {
    @StateObject private var engine = Engine()
    @StateObject private var updater = Updater()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("ReTag", id: "main") {
            ContentView()
                .environmentObject(engine)
                .environmentObject(updater)
                .frame(minWidth: 720, minHeight: 500)
                .onAppear { engine.applySettings() }
        }
        Settings {
            SettingsView().environmentObject(engine).environmentObject(updater)
        }
        MenuBarExtra {
            MenuContent().environmentObject(engine)
        } label: {
            Image(systemName: engine.busy ? "music.note.list" : "music.note")
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject var engine: Engine
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Pref.hiddenOrigins) private var hiddenOrigins = ""

    var body: some View {
        if let p = engine.progress, !engine.running {
            Text("\(p.title) (\(p.done)/\(p.total))")
        } else if engine.running {
            Text("\(engine.phase) (\(engine.done)/\(engine.total))")
        } else if engine.lastSummaryLines.isEmpty {
            Text("Ready")
        } else {
            ForEach(Array(engine.lastSummaryLines.enumerated()), id: \.offset) { Text($0.element) }  // one count a line keeps the menu narrow
        }
        if case let n = engine.reviewCount(hiding: hiddenOrigins), n > 0 { Text(plain(AttributedString(localized: "^[\(n) album](inflect: true) to review"))) }
        Divider()
        if engine.running {
            Button("Stop") { engine.stop() }
        } else {
            Button("Run") { engine.runNow() }.disabled(engine.writing)
        }
        Divider()
        Button("Open ReTag") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button("Settings…") {
            NSApp.activate(ignoringOtherApps: true)  // in front of other apps, also when Retag has no Dock icon
            openSettings()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit ReTag") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

/// With "Hide Dock icon" on, Retag is a menu bar app while no window is open. macOS shows an app's own menus
/// (Retag ▸ Settings…) only for a regular app, so Retag is one, Dock icon included, while a window is open.
@MainActor
enum DockIcon {
    private static var observing = false

    static func update() {
        guard let app = NSApp else { return }
        startObserving()
        let windowOpen = app.windows.contains { w in
            w.styleMask.contains(.titled) && !(w is NSPanel) && (w.isVisible || w.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = UserDefaults.standard.bool(forKey: Pref.hideDock) && !windowOpen ? .accessory : .regular
        guard app.activationPolicy() != policy else { return }
        app.setActivationPolicy(policy)
        if policy == .regular && windowOpen { app.activate(ignoringOtherApps: true) }  // so the menu bar shows Retag's menus
    }

    private static func startObserving() {
        guard !observing else { return }
        observing = true
        // occlusion changes catch a window that appears without becoming key (Settings opened from the menu bar icon)
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // willClose comes while the window is still up: look again once it has gone
                DispatchQueue.main.async { MainActor.assumeIsolated { update() } }
            }
        }
    }
}
