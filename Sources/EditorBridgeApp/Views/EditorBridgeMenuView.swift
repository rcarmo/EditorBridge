#if os(macOS)
import SwiftUI

struct EditorBridgeMenuView: View {
    @ObservedObject var model: EditorBridgeAppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Refresh Active Editor") {
            model.refreshDocument()
        }

        Button("Capture Snapshot") {
            model.captureSnapshot()
        }

        Button("Read Selection") {
            model.readSelection()
        }

        Divider()

        Button("Save") {
            model.save()
        }

        Button("Undo") {
            model.undo()
        }

        Divider()

        Label(model.accessibilityTrusted ? "Accessibility OK" : "Needs Accessibility", systemImage: model.accessibilityTrusted ? "checkmark.seal" : "exclamationmark.triangle")
        Label(model.mcpEndpoint ?? "MCP starting", systemImage: model.mcpServerRunning ? "network" : "network.slash")

        if model.mcpServerRunning {
            Button("Stop MCP Server") {
                model.stopMCPServer()
            }
        } else {
            Button("Start MCP Server") {
                model.startMCPServer()
            }
        }

        Button {
            model.selectedSection = .mcp
            openWindow(id: "main")
        } label: {
            Label("Settings...", systemImage: "gearshape")
        }

        Divider()

        Button("Quit") {
            NSApplication.shared.terminate(nil)
        }
    }
}
#endif
