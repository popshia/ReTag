import RetagCore
import SwiftUI

@main
struct RetagApp: App {
    @StateObject private var engine = Engine()
    @StateObject private var updater = Updater()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Retag", id: "main") {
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
            Image(systemName: engine.running ? "music.note.list" : "music.note")
        }
    }
}

struct MenuContent: View {
    @EnvironmentObject var engine: Engine
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(engine.running ? "\(engine.phase) (\(engine.done)/\(engine.total))" : (engine.lastSummary.isEmpty ? String(localized: "Ready") : engine.lastSummary))
        if engine.review.count > 0 { Text("\(engine.review.count) albums to review") }
        Divider()
        if engine.running {
            Button("Stop") { engine.stop() }
        } else {
            Button("Run") { engine.runNow() }
        }
        Divider()
        Button("Open Retag") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        SettingsLink { Text("Settings…") }
        Divider()
        Button("Quit Retag") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
