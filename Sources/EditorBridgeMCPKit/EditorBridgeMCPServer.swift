import EditorBridgeKit
import Foundation

// Lightweight view model for the menu app's tool preferences. It intentionally
// summarizes concrete EditorBridge tools, not the progressive MCP façade, so
// users can allow/deny real editor operations.
public struct EditorBridgeMCPToolSummary: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let readOnly: Bool
    public let destructive: Bool

    public init(name: String, description: String, readOnly: Bool, destructive: Bool) {
        self.name = name
        self.description = description
        self.readOnly = readOnly
        self.destructive = destructive
    }
}

public final class EditorBridgeMCPServer: @unchecked Sendable {
    private let protocolServer: MCPProtocolServer

    // Public compatibility wrapper used by the CLI, tests, and menu bar app.
    // The protocol core is reusable, but callers should not have to construct
    // the EditorBridge-specific application object by hand.
    public init(
        bridge: EditorBridgeService = EditorBridgeService(),
        enabledToolNames: Set<String>? = nil,
        skillsDirectory: URL? = nil,
        directToolNames: Set<String>? = nil
    ) {
        let application = EditorBridgeMCPApplication(
            bridge: bridge,
            enabledToolNames: enabledToolNames,
            skillsDirectory: skillsDirectory,
            directToolNames: directToolNames
        )
        self.protocolServer = MCPProtocolServer(application: application)
    }

    public static var defaultToolSummaries: [EditorBridgeMCPToolSummary] {
        // Preferences need the full concrete catalog even when the MCP server
        // itself defaults to proxy-only progressive discovery.
        EditorBridgeMCPApplication.defaultToolSummaries
    }

    public func run() async {
        await protocolServer.run()
    }

    func response(for line: String) async -> JSONRPCResponse? {
        await protocolServer.response(for: line)
    }

    public func responseString(for line: String) async -> String? {
        await protocolServer.responseString(for: line)
    }

    public func runTCP(
        host: String = "127.0.0.1",
        port: UInt16,
        onReady: ((_ host: String, _ port: UInt16) -> Void)? = nil
    ) async throws {
        try await protocolServer.runTCP(host: host, port: port, onReady: onReady)
    }

    public func makeTCPHandle(host: String = "127.0.0.1", port: UInt16 = 0) throws -> TCPServerHandle {
        try protocolServer.makeTCPHandle(host: host, port: port)
    }

    public func runTCP(handle: TCPServerHandle) async throws {
        try await protocolServer.runTCP(handle: handle)
    }
}
