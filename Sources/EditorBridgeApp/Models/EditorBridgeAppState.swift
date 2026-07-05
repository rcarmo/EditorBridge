#if os(macOS)
import EditorBridgeKit
import Foundation

enum EditorBridgeSelection: String, CaseIterable, Identifiable {
    case status
    case capabilities
    case snapshots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .status: "Status"
        case .capabilities: "Capabilities"
        case .snapshots: "Snapshots"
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
