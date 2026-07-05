#if os(macOS)
import EditorBridgeKit
import Foundation

enum EditorBridgeSelection: String, CaseIterable, Identifiable {
    case status
    case capabilities
    case snapshots
    case mcp
    case tools
    case skills

    var id: String { rawValue }

    var title: String {
        switch self {
        case .status: "Status"
        case .capabilities: "Capabilities"
        case .snapshots: "Snapshots"
        case .mcp: "MCP"
        case .tools: "Tools"
        case .skills: "Skills"
        }
    }

    var isSettingsSection: Bool {
        switch self {
        case .mcp, .tools, .skills: true
        case .status, .capabilities, .snapshots: false
        }
    }
}

struct EditorBridgeStatusMessage: Identifiable, Equatable {
    enum Kind {
        case info
        case success
        case warning
        case error
    }

    var id = UUID()
    var kind: Kind
    var text: String
}
#endif
