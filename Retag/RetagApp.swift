import RetagCore
import SwiftUI

@main
struct RetagApp: App {
    @StateObject private var engine = Engine()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Retag", id: "main") {
            ContentView()
                .environmentObject(engine)
                .frame(minWidth: 980, minHeight: 620)
                .onAppear { engine.applySettings() }
        }
        Settings {
            SettingsView().environmentObject(engine)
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
        Text(engine.running ? "\(engine.phase) (\(engine.done)/\(engine.total))" : (engine.lastSummary.isEmpty ? "Ready" : engine.lastSummary))
        if engine.review.count > 0 { Text("\(engine.review.count) albums to review") }
        Divider()
        if engine.running {
            Button("Stop") { engine.stop() }
        } else {
            Button("Check new songs") { engine.start(.newOnly) }
            Button("Full run") { engine.start(.full) }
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
