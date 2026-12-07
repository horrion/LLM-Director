import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var state: AppState?
    func applicationWillTerminate(_ notification: Notification) {
        state?.servers.terminateAll()
    }
}

@main
struct LLMDirectorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var state = AppState()

    var body: some Scene {
        WindowGroup("LLM Director") {
            ContentView()
                .environment(state)
                .frame(minWidth: 1000, minHeight: 640)
                .task {
                    delegate.state = state
                    await state.refreshAll()
                }
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Rescan Engines and Models") { Task { await state.refreshAll() } }
                    .keyboardShortcut("r", modifiers: [.command])
            }
        }

        MenuBarExtra {
            MenuBarContent().environment(state)
        } label: {
            Image(systemName: state.servers.running.isEmpty ? "cpu" : "cpu.fill")
        }

        Settings {
            SettingsView().environment(state)
        }
    }
}

struct MenuBarContent: View {
    @Environment(AppState.self) private var state
    var body: some View {
        let running = state.servers.running.filter { !$0.isExternal }
        if running.isEmpty {
            Text("No servers started by LLM Director")
        }
        ForEach(running) { server in
            Menu("\(server.modelName) — :\(server.port)") {
                Button("Copy Base URL (\(server.baseURL))") { copyToPasteboard(server.baseURL) }
                Button("Copy Model ID") { copyToPasteboard(server.apiModelID) }
                Button("Stop") { Task { await state.stop(server) } }
            }
        }
        Divider()
        Button("Open LLM Director") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
        Button("Quit") { NSApp.terminate(nil) }
    }
}
