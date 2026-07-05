#if os(macOS)
import EditorBridgeKit
import SwiftUI

struct EditorBridgeRootView: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedSection) {
                Section("Bridge") {
                    ForEach(EditorBridgeSelection.allCases.filter { !$0.isSettingsSection }) { section in
                        Label(section.title, systemImage: icon(for: section))
                            .tag(section)
                    }
                }

                Section("Settings") {
                    ForEach(EditorBridgeSelection.allCases.filter(\.isSettingsSection)) { section in
                        Label(section.title, systemImage: icon(for: section))
                            .tag(section)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("EditorBridge")
        } detail: {
            Group {
                switch model.selectedSection {
                case .status:
                    StatusDetailView(model: model)
                case .capabilities:
                    CapabilitiesDetailView(model: model)
                case .snapshots:
                    SnapshotsDetailView(model: model)
                case .mcp:
                    MCPSettingsPane(model: model)
                case .tools:
                    ToolSettingsPane(model: model)
                case .skills:
                    SkillsSettingsPane(model: model)
                }
            }
            .toolbar {
                ToolbarItemGroup {
                    Button {
                        model.refreshAll()
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .help("Refresh active editor")

                    Button {
                        model.captureSnapshot()
                    } label: {
                        Label("Snapshot", systemImage: "camera")
                    }
                    .help("Capture snapshot")
                }
            }
        }
    }

    private func icon(for section: EditorBridgeSelection) -> String {
        switch section {
        case .status: "dot.radiowaves.left.and.right"
        case .capabilities: "switch.2"
        case .snapshots: "clock.arrow.circlepath"
        case .mcp: "network"
        case .tools: "slider.horizontal.3"
        case .skills: "folder"
        }
    }
}

struct StatusDetailView: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HeaderView(
                title: "Active Editor",
                subtitle: model.activeDocument?.appName ?? model.lastActiveEditorName.map { "Last active: \($0)" } ?? "No supported editor detected"
            )

            PermissionRow(model: model)
            MCPServerRow(model: model)

            if let document = model.activeDocument {
                DocumentSummaryView(document: document)
            } else {
                ContentUnavailableView("No Active Document", systemImage: "text.page", description: Text("Activate MarkEdit, Textastic, TextEdit, or iA Writer, then refresh."))
            }

            ActionGrid(model: model)
            RecentEventsView(events: model.recentEvents)

            if !model.lastSelection.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Selection")
                        .font(.headline)
                    ScrollView {
                        Text(model.lastSelection)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                }
            }

            StatusMessageView(message: model.statusMessage)
            Spacer()
        }
        .padding(24)
    }
}

struct RecentEventsView: View {
    var events: [EditorBridgeEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Events")
                .font(.headline)
            if events.isEmpty {
                Text("No bridge operations yet")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(events.prefix(5)) { event in
                        GridRow {
                            Text(event.operation.rawValue)
                                .font(.system(.body, design: .monospaced))
                            Text(event.adapterID ?? "")
                                .foregroundStyle(.secondary)
                            Text(event.documentName ?? event.snapshotID ?? event.message ?? "")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
        }
    }
}

struct HeaderView: View {
    var title: String
    var subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title2.weight(.semibold))
            Text(subtitle)
                .foregroundStyle(.secondary)
        }
    }
}

struct PermissionRow: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.accessibilityTrusted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(model.accessibilityTrusted ? .green : .orange)
            Text(model.accessibilityTrusted ? "Accessibility trusted" : "Accessibility permission needed")
            Spacer()
            Button("Request") {
                model.requestAccessibility()
            }
            Button("Settings") {
                model.selectedSection = .mcp
            }
        }
    }
}

struct MCPServerRow: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: model.mcpServerRunning ? "network" : "network.slash")
                .foregroundStyle(model.mcpServerRunning ? .green : .orange)
            Text(model.mcpServerRunning ? "MCP server listening" : "MCP server starting")
            if let endpoint = model.mcpEndpoint {
                Text(endpoint)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if model.mcpServerRunning {
                Button("Stop") {
                    model.stopMCPServer()
                }
            } else {
                Button("Start") {
                    model.startMCPServer()
                }
            }
        }
    }
}

struct DocumentSummaryView: View {
    var document: EditorDocument

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Document").foregroundStyle(.secondary)
                Text(document.name ?? "Untitled")
                    .textSelection(.enabled)
            }
            GridRow {
                Text("Adapter").foregroundStyle(.secondary)
                Text(document.adapterID)
            }
            GridRow {
                Text("Characters").foregroundStyle(.secondary)
                Text("\(document.text.count)")
            }
            if let range = document.selectionRange {
                GridRow {
                    Text("Selection").foregroundStyle(.secondary)
                    Text("\(range.location), \(range.length)")
                }
            }
            if let path = document.path {
                GridRow {
                    Text("Path").foregroundStyle(.secondary)
                    Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
    }
}

struct ActionGrid: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Button {
                    model.refreshDocument()
                } label: {
                    Label("Read", systemImage: "doc.text.magnifyingglass")
                }
                Button {
                    model.readSelection()
                } label: {
                    Label("Selection", systemImage: "selection.pin.in.out")
                }
                Button {
                    model.captureSnapshot()
                } label: {
                    Label("Snapshot", systemImage: "camera")
                }
            }
            GridRow {
                Button {
                    model.save()
                } label: {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                Button {
                    model.undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                ProgressView()
                    .opacity(model.isBusy ? 1 : 0)
            }
        }
        .buttonStyle(.bordered)
    }
}

struct StatusMessageView: View {
    var message: EditorBridgeStatusMessage

    var body: some View {
        Label(message.text, systemImage: icon)
            .foregroundStyle(color)
    }

    private var icon: String {
        switch message.kind {
        case .info: "info.circle"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    private var color: Color {
        switch message.kind {
        case .info: .secondary
        case .success: .green
        case .warning: .orange
        case .error: .red
        }
    }
}
#endif
