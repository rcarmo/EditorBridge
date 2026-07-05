#if os(macOS)
import EditorBridgeKit
import SwiftUI

struct CapabilitiesDetailView: View {
    @ObservedObject var model: EditorBridgeAppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                HeaderView(title: "Capabilities", subtitle: "\(model.capabilities.count) adapters")
                Spacer()
                Button {
                    model.refreshAll()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }

            if model.capabilities.isEmpty {
                ContentUnavailableView(
                    "No Capabilities Loaded",
                    systemImage: "switch.2",
                    description: Text("Refresh to load supported editor adapters.")
                )
            } else {
                List(model.capabilities, id: \.adapterID) { capability in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(capability.appName)
                                .font(.headline)
                            Text(capability.adapterID)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(capability.recommendedMode.rawValue)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text(capability.bundleID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)

                        CapabilityFlagsView(capability: capability)

                        ForEach(capability.notes, id: \.self) { note in
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .padding(24)
    }
}

struct CapabilityFlagsView: View {
    var capability: EditorCapabilities

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
            GridRow {
                CapabilityFlag(title: "Read", enabled: capability.canReadWholeBuffer)
                CapabilityFlag(title: "Write", enabled: capability.canWriteWholeBuffer)
                CapabilityFlag(title: "Selection", enabled: capability.canReadSelection && capability.canWriteSelection)
            }
            GridRow {
                CapabilityFlag(title: "Range", enabled: capability.canSetSelectionRange)
                CapabilityFlag(title: "Path", enabled: capability.canReadFilePath)
                CapabilityFlag(title: "Save", enabled: capability.canSave)
            }
            GridRow {
                CapabilityFlag(title: "Undo", enabled: capability.canUndo)
                CapabilityFlag(title: "Immediate Disk", enabled: capability.writeTouchesDiskImmediately)
                CapabilityFlag(title: "Snapshot", enabled: capability.requiresSnapshotBeforeWrite)
            }
        }
    }
}

struct CapabilityFlag: View {
    var title: String
    var enabled: Bool

    var body: some View {
        Label(title, systemImage: enabled ? "checkmark.circle.fill" : "minus.circle")
            .foregroundStyle(enabled ? .primary : .secondary)
            .font(.caption)
    }
}
#endif
