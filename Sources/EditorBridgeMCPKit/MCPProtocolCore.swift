import Foundation
#if canImport(Darwin)
import Darwin
#endif

// A compact in-process representation of an MCP tool definition. The public
// JSON shape is produced later by MCPProtocolServer so application code can
// stay focused on names, descriptions, schemas, and annotations.
struct MCPToolDefinition {
    var name: String
    var description: String
    var inputSchema: [String: Any]
    var annotations: [String: Any]

    init(
        name: String,
        description: String,
        inputSchema: [String: Any],
        annotations: [String: Any] = [:]
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
    }
}

struct MCPPromptDefinition {
    var name: String
    var description: String
    var inputSchema: [String: Any]
    var arguments: [[String: Any]]
    var categories: [String]
}

struct MCPToolCallResponse {
    var result: [String: Any]
    var updatedResourceURIs: [String]

    // updatedResourceURIs is a tiny bridge between domain operations and MCP
    // subscriptions: a mutation can return its normal tool result while also
    // asking the protocol core to emit resources/updated notifications.
    init(result: [String: Any], updatedResourceURIs: [String] = []) {
        self.result = result
        self.updatedResourceURIs = updatedResourceURIs
    }
}

// This is the boundary between the protocol implementation and a concrete MCP
// product. MCPProtocolServer owns JSON-RPC, transports, validation, and error
// codes; EditorBridgeMCPApplication owns the actual editor tools/resources.
protocol MCPProtocolApplication: AnyObject {
    var serverName: String { get }
    var serverVersion: String { get }
    var protocolVersion: String { get }
    var instructions: String { get }
    var capabilities: [String: Any] { get }

    func toolDefinitions() -> [MCPToolDefinition]
    func callTool(name: String, arguments: [String: Any]) async throws -> MCPToolCallResponse
    func resourceDefinitions() -> [[String: Any]]
    func resourceTemplateDefinitions() -> [[String: Any]]
    func readResource(uri: String) async throws -> [String: Any]
    func promptDefinitions() -> [MCPPromptDefinition]
    func getPrompt(name: String, arguments: [String: Any]) async throws -> [String: Any]
}

extension MCPProtocolApplication {
    // Match the local umcp-style contract used by the rest of this project.
    // Newer MCP clients tend to negotiate gracefully when the advertised
    // version is stable and capabilities are explicit.
    var protocolVersion: String { "2025-03-26" }

    var capabilities: [String: Any] {
        [
            "tools": ["listChanged": true],
            "resources": [
                "listChanged": true,
                "subscribe": true,
            ],
            "prompts": [
                "listChanged": true,
                "get": true,
            ],
        ]
    }
}

final class MCPProtocolServer: @unchecked Sendable {
    private let application: MCPProtocolApplication
    private var resourceSubscriptions = Set<String>()
    private var pendingNotifications: [[String: Any]] = []

    init(application: MCPProtocolApplication) {
        self.application = application
    }

    func run() async {
        // stdio transport: one newline-delimited JSON-RPC request per line.
        // Notifications from the client are ignored by returning nil.
        while let line = readLine(strippingNewline: true) {
            guard let response = await responseString(for: line) else {
                continue
            }
            FileHandle.standardOutput.write(Data(response.utf8))
        }
    }

    func response(for line: String) async -> JSONRPCResponse? {
        // First perform a raw JSON object check so malformed top-level values
        // can return the correct JSON-RPC parse/invalid-request code even when
        // Codable cannot decode the envelope.
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let data = Data(line.utf8)
        do {
            let json = try JSONSerialization.jsonObject(with: data)
            guard json is [String: Any] else {
                return JSONRPCResponse(
                    id: nil,
                    result: nil,
                    error: JSONRPCError(
                        code: errorCode(for: MCPProtocolError.invalidRequest("top-level JSON value must be an object")),
                        message: "Invalid request: top-level JSON value must be an object",
                        data: nil
                    )
                )
            }
        } catch {
            return JSONRPCResponse(
                id: nil,
                result: nil,
                error: JSONRPCError(code: -32700, message: "Parse error", data: nil)
            )
        }

        do {
            let request = try MCPJSON.decoder.decode(JSONRPCRequest.self, from: data)
            guard request.id != nil else {
                // JSON-RPC notifications have no id and must not receive a
                // response. This keeps client-side initialize/initialized flows
                // compatible with normal MCP behavior.
                return nil
            }

            do {
                let result = try await handle(request)
                return JSONRPCResponse(id: request.id, result: AnyCodable(result), error: nil)
            } catch {
                return JSONRPCResponse(
                    id: request.id,
                    result: nil,
                    error: JSONRPCError(
                        code: errorCode(for: error),
                        message: error.localizedDescription,
                        data: errorData(for: error).map(AnyCodable.init)
                    )
                )
            }
        } catch {
            return JSONRPCResponse(
                id: nil,
                result: nil,
                error: JSONRPCError(
                    code: errorCode(for: MCPProtocolError.invalidRequest("missing or invalid JSON-RPC fields")),
                    message: "Invalid request: missing or invalid JSON-RPC fields",
                    data: nil
                )
            )
        }
    }

    func responseString(for line: String) async -> String? {
        // A single request can yield the JSON-RPC response plus queued resource
        // notifications. The stdio and TCP paths both use this newline-delimited
        // packaging to avoid duplicating notification draining logic.
        guard let response = await response(for: line),
              var text = jsonLine(response) else {
            return nil
        }
        text.append("\n")
        for notification in drainPendingNotifications() {
            if let notificationText = jsonLine(notification) {
                text.append(notificationText)
                text.append("\n")
            }
        }
        return text
    }

    func runTCP(
        host: String = "127.0.0.1",
        port: UInt16,
        onReady: ((_ host: String, _ port: UInt16) -> Void)? = nil
    ) async throws {
#if canImport(Darwin)
        // The TCP transport is intentionally local and simple. It is mainly for
        // the menu bar app and manual MCP probing; stdio remains the Codex path.
        let handle = try TCPServerHandle(host: host, port: port)
        defer { handle.close() }
        onReady?(handle.host, handle.port)
        FileHandle.standardOutput.write(Data("Listening on \(handle.host):\(handle.port)\n".utf8))
        try await runTCP(handle: handle)
#else
        _ = host
        _ = port
        throw TCPTransportError.unavailable
#endif
    }

    func makeTCPHandle(host: String = "127.0.0.1", port: UInt16 = 0) throws -> TCPServerHandle {
        try TCPServerHandle(host: host, port: port)
    }

    func runTCP(handle: TCPServerHandle) async throws {
#if canImport(Darwin)
        // Connections are handled serially for now. Editor automation itself is
        // stateful and frontmost-app dependent, so parallel request handling
        // would not be a free win without a broader scheduling model.
        while !handle.isClosed {
            let clientSocket = accept(handle.socket, nil, nil)
            guard clientSocket >= 0 else {
                if errno == EINTR {
                    continue
                }
                if handle.isClosed || errno == EBADF {
                    return
                }
                throw TCPTransportError.systemCall("accept", errno)
            }
            await handleTCPConnection(clientSocket)
        }
#else
        _ = handle
        throw TCPTransportError.unavailable
#endif
    }

    private func handle(_ request: JSONRPCRequest) async throws -> Any {
        guard request.jsonrpc == "2.0" else {
            throw MCPProtocolError.invalidRequest("Not a JSON-RPC 2.0 request")
        }

        // Keep the core MCP method table deliberately small. Product-specific
        // behavior enters through the MCPProtocolApplication methods below.
        switch request.method {
        case "initialize":
            return [
                "protocolVersion": application.protocolVersion,
                "serverInfo": [
                    "name": application.serverName,
                    "version": application.serverVersion,
                ],
                "capabilities": application.capabilities,
                "instructions": application.instructions,
            ] as [String: Any]

        case "tools/list":
            return ["tools": application.toolDefinitions().map(toolJSON)]

        case "tools/call":
            return try await callTool(params: objectParams(request.params))

        case "resources/list":
            return ["resources": application.resourceDefinitions()]

        case "resources/templates/list":
            return ["resourceTemplates": application.resourceTemplateDefinitions()]

        case "resources/read":
            return try await readResource(params: objectParams(request.params))

        case "resources/subscribe":
            return try subscribeResource(params: objectParams(request.params))

        case "resources/unsubscribe":
            return try unsubscribeResource(params: objectParams(request.params))

        case "prompts/list":
            return ["prompts": application.promptDefinitions().map(promptJSON)]

        case "prompts/get":
            return try await getPrompt(params: objectParams(request.params))

        default:
            throw MCPProtocolError.unknownMethod(request.method)
        }
    }

    private func callTool(params: [String: Any]) async throws -> [String: Any] {
        guard let name = params["name"] as? String else {
            throw MCPProtocolError.invalidParams("missing tool name")
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        // Only advertised tools are directly callable. EditorBridge's
        // progressive proxy uses editor_tool_call, which is advertised, then
        // performs its own lookup against hidden concrete tools.
        guard let tool = application.toolDefinitions().first(where: { $0.name == name }) else {
            throw MCPProtocolError.unknownTool(name)
        }
        try validateNoUnknownArguments(args, schema: tool.inputSchema)
        try validateRequiredArguments(args, schema: tool.inputSchema)

        let response = try await application.callTool(name: name, arguments: args)
        queueResourceUpdates(response.updatedResourceURIs)
        return response.result
    }

    private func readResource(params: [String: Any]) async throws -> [String: Any] {
        guard let uri = params["uri"] as? String else {
            throw MCPProtocolError.invalidParams("missing uri")
        }
        return try await application.readResource(uri: uri)
    }

    private func subscribeResource(params: [String: Any]) throws -> [String: Any] {
        guard let uri = params["uri"] as? String else {
            throw MCPProtocolError.invalidParams("missing uri")
        }
        resourceSubscriptions.insert(uri)
        return [:]
    }

    private func unsubscribeResource(params: [String: Any]) throws -> [String: Any] {
        guard let uri = params["uri"] as? String else {
            throw MCPProtocolError.invalidParams("missing uri")
        }
        resourceSubscriptions.remove(uri)
        return [:]
    }

    private func getPrompt(params: [String: Any]) async throws -> [String: Any] {
        guard let name = params["name"] as? String else {
            throw MCPProtocolError.invalidParams("missing prompt name")
        }
        let args = params["arguments"] as? [String: Any] ?? [:]
        guard let prompt = application.promptDefinitions().first(where: { $0.name == name }) else {
            throw MCPProtocolError.unknownPrompt(name)
        }
        try validateNoUnknownArguments(args, schema: prompt.inputSchema)
        try validateRequiredArguments(args, schema: prompt.inputSchema)
        return try await application.getPrompt(name: name, arguments: args)
    }

    private func queueResourceUpdates(_ uris: [String]) {
        // MCP subscriptions are advisory. We only queue notifications for URIs
        // the client explicitly subscribed to, and the next response flushes
        // them on the same connection.
        for uri in uris where resourceSubscriptions.contains(uri) {
            pendingNotifications.append([
                "jsonrpc": "2.0",
                "method": "notifications/resources/updated",
                "params": ["uri": uri],
            ])
        }
    }

    private func drainPendingNotifications() -> [[String: Any]] {
        let notifications = pendingNotifications
        pendingNotifications.removeAll()
        return notifications
    }

    private func errorCode(for error: Error) -> Int {
        // Preserve the umcp-compatible error vocabulary: bad params are
        // -32602, unknown tools/prompts map to method-not-found, and unknown
        // resources get MCP's resource-ish server error.
        switch error {
        case MCPProtocolError.invalidRequest:
            return -32600
        case MCPProtocolError.invalidParams:
            return -32602
        case MCPProtocolError.unknownMethod, MCPProtocolError.unknownTool, MCPProtocolError.unknownPrompt:
            return -32601
        case MCPProtocolError.unknownResource:
            return -32002
        default:
            return -32000
        }
    }

    private func errorData(for error: Error) -> Any? {
        switch error {
        case MCPProtocolError.unknownResource(let uri):
            return ["uri": uri]
        default:
            return nil
        }
    }

    private func toolJSON(_ tool: MCPToolDefinition) -> [String: Any] {
        // Convert the internal tool struct to the exact JSON object MCP clients
        // expect from tools/list.
        var result: [String: Any] = [
            "name": tool.name,
            "description": tool.description,
            "inputSchema": tool.inputSchema,
        ]
        if !tool.annotations.isEmpty {
            result["annotations"] = tool.annotations
        }
        return result
    }

    private func promptJSON(_ prompt: MCPPromptDefinition) -> [String: Any] {
        [
            "name": prompt.name,
            "description": prompt.description,
            "inputSchema": prompt.inputSchema,
            "arguments": prompt.arguments,
            "categories": prompt.categories,
        ]
    }

    private func jsonLine<T: Encodable>(_ value: T) -> String? {
        guard let data = try? MCPJSON.encoder.encode(value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func jsonLine(_ value: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

public enum TCPTransportError: Error, LocalizedError, Sendable {
    case invalidHost(String)
    case systemCall(String, Int32)
    case unavailable

    public var errorDescription: String? {
        switch self {
        case .invalidHost(let host):
            return "Invalid TCP host: \(host)"
        case .systemCall(let call, let code):
            return "\(call) failed with errno \(code)"
        case .unavailable:
            return "TCP transport is unavailable on this platform"
        }
    }
}

#if canImport(Darwin)
public final class TCPServerHandle: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    let socket: Int32

    private let lock = NSLock()
    private var closed = false

    public var isClosed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return closed
    }

    init(host: String, port: UInt16) throws {
        // Binding port 0 is supported and lets macOS choose an ephemeral port;
        // the menu app uses that to avoid collisions during development.
        let listenSocket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard listenSocket >= 0 else {
            throw TCPTransportError.systemCall("socket", errno)
        }

        do {
            var reuse: Int32 = 1
            guard setsockopt(listenSocket, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                throw TCPTransportError.systemCall("setsockopt", errno)
            }

            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = try ipv4Address(for: host)

            let bindResult = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    bind(listenSocket, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bindResult == 0 else {
                throw TCPTransportError.systemCall("bind", errno)
            }

            guard listen(listenSocket, SOMAXCONN) == 0 else {
                throw TCPTransportError.systemCall("listen", errno)
            }

            self.host = host
            self.port = try boundPort(for: listenSocket)
            self.socket = listenSocket
        } catch {
            Darwin.close(listenSocket)
            throw error
        }
    }

    public func close() {
        // close() may be called by the UI, test teardown, or deinit. The lock
        // makes the shutdown idempotent across those paths.
        lock.lock()
        let shouldClose = !closed
        closed = true
        lock.unlock()

        if shouldClose {
            shutdown(socket, SHUT_RDWR)
            Darwin.close(socket)
        }
    }

    deinit {
        close()
    }
}

private func ipv4Address(for host: String) throws -> in_addr_t {
    let normalized = host == "localhost" ? "127.0.0.1" : host
    let value = inet_addr(normalized)
    guard value != INADDR_NONE else {
        throw TCPTransportError.invalidHost(host)
    }
    return value
}

private func boundPort(for socket: Int32) throws -> UInt16 {
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let result = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            getsockname(socket, sockaddrPointer, &length)
        }
    }
    guard result == 0 else {
        throw TCPTransportError.systemCall("getsockname", errno)
    }
    return UInt16(bigEndian: address.sin_port)
}

private extension MCPProtocolServer {
    func handleTCPConnection(_ clientSocket: Int32) async {
        defer { close(clientSocket) }

        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while true {
            // TCP is stream-oriented, so a read can contain partial lines,
            // multiple requests, or both. pending accumulates bytes until a
            // newline marks a complete JSON-RPC request.
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(clientSocket, bytes.baseAddress, bytes.count)
            }
            if count == 0 {
                return
            }
            if count < 0 {
                if errno == EINTR {
                    continue
                }
                return
            }

            pending.append(buffer, count: count)
            while let newlineIndex = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let lineData = pending[..<newlineIndex]
                pending.removeSubrange(...newlineIndex)

                guard let line = String(data: lineData, encoding: .utf8),
                      let response = await responseString(for: line),
                      let data = response.data(using: .utf8) else {
                    continue
                }
                writeAll(data, to: clientSocket)
            }
        }
    }

    func writeAll(_ data: Data, to socket: Int32) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                return
            }
            var sent = 0
            while sent < data.count {
                let count = Darwin.write(socket, base.advanced(by: sent), data.count - sent)
                if count <= 0 {
                    if errno == EINTR {
                        continue
                    }
                    return
                }
                sent += count
            }
        }
    }
}
#endif
