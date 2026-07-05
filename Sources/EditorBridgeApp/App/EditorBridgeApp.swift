#if os(macOS)
import SwiftUI

@main
struct EditorBridgeApp: App {
    @StateObject private var model = EditorBridgeAppModel()

    var body: some Scene {
        Window("EditorBridge", id: "main") {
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
