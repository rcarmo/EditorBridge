#if os(macOS)
import SwiftUI

@main
struct EditorBridgeApp: App {
    @StateObject private var model = EditorBridgeAppModel()

    var body: some Scene {
        WindowGroup("EditorBridge", id: "main") {
            EditorBridgeRootView(model: model)
                .frame(minWidth: 760, minHeight: 460)
                .onAppear {
                    model.startMCPServerIfNeeded()
                    model.refreshAll()
                }
        }
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Refresh Active Editor") {
                    model.refreshDocument()
                }
                .keyboardShortcut("r", modifiers: [.command])
            }
        }

        MenuBarExtra("EditorBridge", systemImage: "text.cursor") {
            EditorBridgeMenuView(model: model)
        }
        .menuBarExtraStyle(.menu)

        Settings {
            EditorBridgePreferencesView(model: model)
                .frame(width: 640, height: 520)
        }
    }
}
#else
@main
struct EditorBridgeApp {
    static func main() {
        fatalError("EditorBridgeApp is only available on macOS")
    }
}
#endif
