#if os(macOS)
import EditorBridgeMCPKit
import SwiftUI

struct EditorBridgePreferencesView: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        TabView {
            MCPPreferencesPane(model: model)
                .tabItem {
                    Label("MCP", systemImage: "network")
                }

            ToolPreferencesPane(model: model)
                .tabItem {
                    Label("Tools", systemImage: "switch.2")
                }

            SkillsPreferencesPane(model: model)
                .tabItem {
                    Label("Skills", systemImage: "folder")
                }
        }
        .padding(20)
    }
}

private struct MCPPreferencesPane: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        Form {
            Section("Permissions") {
                HStack {
                    Label(
                        model.accessibilityTrusted ? "Accessibility trusted" : "Accessibility permission needed",
                        systemImage: model.accessibilityTrusted ? "checkmark.seal" : "exclamationmark.triangle"
                    )
                    .foregroundStyle(model.accessibilityTrusted ? .green : .orange)

                    Spacer()

                    Button {
                        model.requestAccessibility()
                    } label: {
                        Label("Request", systemImage: "hand.raised")
                    }

                    Button {
                        model.openPrivacySettings()
                    } label: {
                        Label("Privacy & Security", systemImage: "lock.shield")
                    }
                }
            }

            Section("Server") {
                Toggle("Start MCP server on launch", isOn: $model.startMCPServerOnLaunch)

                HStack {
                    TextField("Host", text: $model.mcpHost)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 180)

                    TextField("Port", value: $model.mcpPort, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)

                    Button {
                        model.restartMCPServer()
                    } label: {
                        Label("Apply", systemImage: "arrow.clockwise")
                    }
                }

                HStack {
                    Label(model.mcpServerRunning ? "Listening" : "Stopped", systemImage: model.mcpServerRunning ? "network" : "network.slash")
                        .foregroundStyle(model.mcpServerRunning ? .green : .secondary)

                    if let endpoint = model.mcpEndpoint {
                        Text(endpoint)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)

                        Button {
                            model.copyMCPEndpoint()
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                    }
                }

                HStack {
                    Button {
                        model.startMCPServer()
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .disabled(model.mcpServerRunning)

                    Button {
                        model.stopMCPServer()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .disabled(!model.mcpServerRunning)
                }
            }

            Section("Codex") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.codexMCPConfigSnippet)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))

                    Button {
                        model.copyCodexMCPConfig()
                    } label: {
                        Label("Copy Config", systemImage: "doc.on.doc")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ToolPreferencesPane: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(model.enabledToolNames.count) of \(model.availableMCPTools.count) enabled")
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    model.disableDestructiveTools()
                } label: {
                    Label("Read-Only", systemImage: "lock")
                }

                Button {
                    model.enableAllTools()
                } label: {
                    Label("All", systemImage: "checklist.checked")
                }
            }

            List(model.availableMCPTools) { tool in
                ToolToggleRow(
                    tool: tool,
                    isEnabled: model.enabledToolNames.contains(tool.name)
                ) { enabled in
                    model.setTool(tool.name, enabled: enabled)
                }
            }
            .listStyle(.inset)
        }
    }
}

private struct ToolToggleRow: View {
    var tool: EditorBridgeMCPToolSummary
    var isEnabled: Bool
    var onChange: (Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(
            get: { isEnabled },
            set: { newValue in
                onChange(newValue)
            }
        )) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tool.name)
                        .font(.system(.body, design: .monospaced))

                    if tool.readOnly {
                        Label("Read", systemImage: "eye")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                    }

                    if tool.destructive {
                        Label("Write", systemImage: "pencil")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.orange)
                    }
                }

                Text(tool.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .toggleStyle(.switch)
    }
}

private struct SkillsPreferencesPane: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        Form {
            Section("Writing Skills Folder") {
                Text(model.skillsFolderPath)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)

                HStack {
                    Button {
                        model.chooseSkillsFolder()
                    } label: {
                        Label("Choose", systemImage: "folder")
                    }

                    Button {
                        model.revealSkillsFolder()
                    } label: {
                        Label("Reveal", systemImage: "arrow.up.forward.app")
                    }
                }
            }

            Section("MCP Resource") {
                Text("editorbridge://skills")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }
}
#endif
