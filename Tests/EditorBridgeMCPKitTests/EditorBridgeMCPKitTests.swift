import EditorBridgeKit
import EditorBridgeMCPKit
import Foundation
import XCTest

final class EditorBridgeMCPKitTests: XCTestCase {
    func testInitializeMatchesUMCPCapabilityShape() async throws {
        let response = try await responseObject(for: request(id: 1, method: "initialize"))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let capabilities = try XCTUnwrap(result["capabilities"] as? [String: Any])
        let tools = try XCTUnwrap(capabilities["tools"] as? [String: Any])
        let resources = try XCTUnwrap(capabilities["resources"] as? [String: Any])
        let prompts = try XCTUnwrap(capabilities["prompts"] as? [String: Any])

        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        XCTAssertEqual(tools["listChanged"] as? Bool, true)
        XCTAssertEqual(resources["subscribe"] as? Bool, true)
        XCTAssertEqual(resources["listChanged"] as? Bool, true)
        XCTAssertEqual(prompts["get"] as? Bool, true)
        XCTAssertEqual(prompts["listChanged"] as? Bool, true)
    }

    func testPromptsListIncludesUMCPSchemaAndCategories() async throws {
        let response = try await responseObject(for: request(id: 2, method: "prompts/list"))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let prompts = try XCTUnwrap(result["prompts"] as? [[String: Any]])
        let patchPrompt = try XCTUnwrap(prompts.first { $0["name"] as? String == "propose_document_patch" })
        let schema = try XCTUnwrap(patchPrompt["inputSchema"] as? [String: Any])
        let categories = try XCTUnwrap(patchPrompt["categories"] as? [String])

        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertEqual(schema["required"] as? [String], ["goal"])
        XCTAssertTrue(categories.contains("patch"))
    }

    func testToolsListUsesProgressiveDiscoverySurfaceByDefault() async throws {
        let response = try await responseObject(for: request(id: 20, method: "tools/list"))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })

        XCTAssertEqual(names, ["editor_tool_search", "editor_tool_describe", "editor_tool_call"])
        XCTAssertFalse(names.contains("editor_read"))
    }

    func testToolSearchFindsPermissionTools() async throws {
        let response = try await responseObject(for: request(
            id: 21,
            method: "tools/call",
            params: [
                "name": "editor_tool_search",
                "arguments": ["category": "permissions"],
            ]
        ))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let matches = try decodedToolResult(result)
        let tools = try XCTUnwrap(matches["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })

        XCTAssertTrue(names.contains("editor_check_permissions"))
        XCTAssertTrue(names.contains("editor_request_accessibility"))
        XCTAssertTrue(names.contains("editor_open_accessibility_settings"))
    }

    func testToolsListHonorsEnabledToolSet() async throws {
        let server = EditorBridgeMCPServer(enabledToolNames: ["editor_probe"], directToolNames: ["*"])
        let response = try await responseObject(server: server, for: request(id: 25, method: "tools/list"))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])

        XCTAssertEqual(
            tools.compactMap { $0["name"] as? String },
            ["editor_tool_search", "editor_tool_describe", "editor_tool_call", "editor_probe"]
        )
    }

    func testToolsListCanPromoteDirectTools() async throws {
        let server = EditorBridgeMCPServer(directToolNames: ["editor_probe"])
        let response = try await responseObject(server: server, for: request(id: 28, method: "tools/list"))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }

        XCTAssertTrue(names.contains("editor_tool_search"))
        XCTAssertTrue(names.contains("editor_probe"))
        XCTAssertFalse(names.contains("editor_read"))
    }

    func testDisabledToolIsRejectedAsUnknown() async throws {
        let server = EditorBridgeMCPServer(enabledToolNames: ["editor_probe"])
        let response = try await responseObject(
            server: server,
            for: request(
                id: 26,
                method: "tools/call",
                params: ["name": "editor_read", "arguments": [:]]
            )
        )
        let error = try XCTUnwrap(response["error"] as? [String: Any])

        XCTAssertEqual(error["code"] as? Int, -32601)
    }

    func testProxyRejectsDisabledToolAsUnknown() async throws {
        let server = EditorBridgeMCPServer(enabledToolNames: ["editor_probe"])
        let response = try await responseObject(
            server: server,
            for: request(
                id: 29,
                method: "tools/call",
                params: [
                    "name": "editor_tool_call",
                    "arguments": ["tool": "editor_read"],
                ]
            )
        )
        let error = try XCTUnwrap(response["error"] as? [String: Any])

        XCTAssertEqual(error["code"] as? Int, -32601)
    }

    func testProbeToolReturnsAdapterProbeArray() async throws {
        let response = try await responseObject(for: request(
            id: 23,
            method: "tools/call",
            params: [
                "name": "editor_tool_call",
                "arguments": ["tool": "editor_probe"],
            ]
        ))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let data = try XCTUnwrap(text.data(using: .utf8))
        let probes = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])

        XCTAssertTrue(probes.contains { ($0["capabilities"] as? [String: Any])?["adapterID"] as? String == "markedit" })
        XCTAssertNotNil(probes.first?["automationScore"] as? Int)
    }

    func testProbesResourceReturnsArray() async throws {
        let response = try await responseObject(for: request(
            id: 24,
            method: "resources/read",
            params: ["uri": "editorbridge://probes"]
        ))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let contents = try XCTUnwrap(result["contents"] as? [[String: Any]])
        let first = try XCTUnwrap(contents.first)
        let text = try XCTUnwrap(first["text"] as? String)
        let data = try XCTUnwrap(text.data(using: .utf8))

        XCTAssertNotNil(try JSONSerialization.jsonObject(with: data) as? [Any])
    }

    func testEventsResourceReturnsArray() async throws {
        let response = try await responseObject(for: request(
            id: 22,
            method: "resources/read",
            params: ["uri": "editorbridge://events"]
        ))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let contents = try XCTUnwrap(result["contents"] as? [[String: Any]])
        let first = try XCTUnwrap(contents.first)
        let text = try XCTUnwrap(first["text"] as? String)
        let data = try XCTUnwrap(text.data(using: .utf8))

        XCTAssertNotNil(try JSONSerialization.jsonObject(with: data) as? [Any])
    }

    func testPermissionsResourceReturnsStatus() async throws {
        let response = try await responseObject(for: request(
            id: 33,
            method: "resources/read",
            params: ["uri": "editorbridge://permissions"]
        ))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let contents = try XCTUnwrap(result["contents"] as? [[String: Any]])
        let first = try XCTUnwrap(contents.first)
        let text = try XCTUnwrap(first["text"] as? String)
        let data = try XCTUnwrap(text.data(using: .utf8))
        let status = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertNotNil(status["accessibilityTrusted"] as? Bool)
        XCTAssertNotNil(status["canPromptForAccessibility"] as? Bool)
    }

    func testSkillsResourceIncludesConfiguredFolderSkills() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let skillDirectory = root.appendingPathComponent("tighten-writing", isDirectory: true)
        try FileManager.default.createDirectory(at: skillDirectory, withIntermediateDirectories: true)
        try """
        ---
        name: tighten-writing
        description: Tighten selected prose while preserving Markdown.
        ---
        """.write(to: skillDirectory.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let server = EditorBridgeMCPServer(skillsDirectory: root)
        let response = try await responseObject(
            server: server,
            for: request(id: 27, method: "resources/read", params: ["uri": "editorbridge://skills"])
        )
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let contents = try XCTUnwrap(result["contents"] as? [[String: Any]])
        let text = try XCTUnwrap(contents.first?["text"] as? String)

        XCTAssertTrue(text.contains(root.path))
        XCTAssertTrue(text.contains("tighten-writing"))
        XCTAssertTrue(text.contains("Tighten selected prose"))
    }

    func testPromptGetRejectsMissingRequiredArgument() async throws {
        let response = try await responseObject(for: request(
            id: 3,
            method: "prompts/get",
            params: ["name": "propose_document_patch", "arguments": [:]]
        ))
        let error = try XCTUnwrap(response["error"] as? [String: Any])

        XCTAssertEqual(error["code"] as? Int, -32602)
        XCTAssertTrue((error["message"] as? String ?? "").contains("Missing required parameter"))
    }

    func testToolCallRejectsUnknownArguments() async throws {
        let response = try await responseObject(for: request(
            id: 4,
            method: "tools/call",
            params: [
                "name": "editor_tool_call",
                "arguments": [
                    "tool": "editor_read",
                    "arguments": ["unexpected": true],
                ],
            ]
        ))
        let error = try XCTUnwrap(response["error"] as? [String: Any])

        XCTAssertEqual(error["code"] as? Int, -32602)
        XCTAssertTrue((error["message"] as? String ?? "").contains("Unrecognized parameter"))
    }

    func testUnknownToolUsesMethodNotFoundCodeLikeUMCP() async throws {
        let response = try await responseObject(for: request(
            id: 5,
            method: "tools/call",
            params: ["name": "not_a_tool", "arguments": [:]]
        ))
        let error = try XCTUnwrap(response["error"] as? [String: Any])

        XCTAssertEqual(error["code"] as? Int, -32601)
    }

    func testResourceSubscribeRoundTrips() async throws {
        let response = try await responseObject(for: request(
            id: 6,
            method: "resources/subscribe",
            params: ["uri": "editorbridge://capabilities"]
        ))

        XCTAssertNotNil(response["result"] as? [String: Any])
        XCTAssertNil(response["error"])
    }

    func testSubscribedResourceReceivesUpdateNotification() async throws {
        let server = EditorBridgeMCPServer(bridge: EditorBridgeService(adapters: [MCPFakeEditorAdapter(text: "Alpha")]))
        _ = await server.responseString(for: try request(
            id: 30,
            method: "resources/subscribe",
            params: ["uri": "editorbridge://events"]
        ))

        let lines = try await responseObjects(
            server: server,
            for: request(
                id: 31,
                method: "tools/call",
                params: [
                    "name": "editor_tool_call",
                    "arguments": [
                        "tool": "editor_snapshot",
                        "arguments": ["adapter_id": "fake"],
                    ],
                ]
            )
        )

        let notification = try XCTUnwrap(lines.dropFirst().first)
        XCTAssertEqual(notification["method"] as? String, "notifications/resources/updated")
        let params = try XCTUnwrap(notification["params"] as? [String: Any])
        XCTAssertEqual(params["uri"] as? String, "editorbridge://events")
    }

    func testStringyIntegerArgumentsAreCoerced() async throws {
        let server = EditorBridgeMCPServer(bridge: EditorBridgeService(adapters: [MCPFakeEditorAdapter(text: "Alpha")]))
        let response = try await responseObject(
            server: server,
            for: request(
                id: 32,
                method: "tools/call",
                params: [
                    "name": "editor_tool_call",
                    "arguments": [
                        "tool": "editor_select_range",
                        "arguments": [
                            "adapter_id": "fake",
                            "location": "1",
                            "length": "2",
                        ],
                    ],
                ]
            )
        )

        XCTAssertNil(response["error"])
        XCTAssertNotNil(response["result"] as? [String: Any])
    }

    func testToolDescribeReturnsSchemaWithoutListingAllTools() async throws {
        let response = try await responseObject(for: request(
            id: 34,
            method: "tools/call",
            params: [
                "name": "editor_tool_describe",
                "arguments": ["tool": "editor_apply_patch"],
            ]
        ))
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let descriptor = try decodedToolResult(result)
        let schema = try XCTUnwrap(descriptor["inputSchema"] as? [String: Any])
        let categories = try XCTUnwrap(descriptor["categories"] as? [String])

        XCTAssertEqual(descriptor["name"] as? String, "editor_apply_patch")
        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertTrue(categories.contains("patch"))
    }

    func testValidJSONNonObjectIsInvalidRequest() async throws {
        let response = try await responseObject(for: "[]")
        let error = try XCTUnwrap(response["error"] as? [String: Any])

        XCTAssertEqual(error["code"] as? Int, -32600)
    }

    func testTCPHandleBindsEphemeralPortAndCloses() throws {
        let server = EditorBridgeMCPServer()
        let handle = try server.makeTCPHandle(port: 0)

        XCTAssertEqual(handle.host, "127.0.0.1")
        XCTAssertGreaterThan(handle.port, 0)
        XCTAssertFalse(handle.isClosed)

        handle.close()
        XCTAssertTrue(handle.isClosed)
    }

    private func responseObject(for json: String) async throws -> [String: Any] {
        let server = EditorBridgeMCPServer()
        return try await responseObject(server: server, for: json)
    }

    private func responseObject(server: EditorBridgeMCPServer, for json: String) async throws -> [String: Any] {
        let responseText = await server.responseString(for: json)
        let text = try XCTUnwrap(responseText)
        let data = try XCTUnwrap(text.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func responseObjects(server: EditorBridgeMCPServer, for json: String) async throws -> [[String: Any]] {
        let responseText = await server.responseString(for: json)
        let text = try XCTUnwrap(responseText)
        return try text
            .split(separator: "\n")
            .map { line in
                let data = Data(line.utf8)
                return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            }
    }

    private func decodedToolResult(_ result: [String: Any]) throws -> [String: Any] {
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        let text = try XCTUnwrap(content.first?["text"] as? String)
        let data = try XCTUnwrap(text.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func request(id: Int, method: String, params: [String: Any]? = nil) throws -> String {
        var object: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
        ]
        if let params {
            object["params"] = params
        }
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }
}

private actor MCPFakeEditorState {
    var text: String

    init(text: String) {
        self.text = text
    }
}

private struct MCPFakeEditorAdapter: EditorAdapter {
    let capabilities = EditorCapabilities(
        adapterID: "fake",
        appName: "Fake",
        bundleID: "fake.bundle",
        recommendedMode: .agentic,
        canReadWholeBuffer: true,
        canWriteWholeBuffer: true,
        canReadSelection: true,
        canWriteSelection: true,
        canSetSelectionRange: true,
        canReadFilePath: false,
        canSave: true,
        canUndo: true,
        writeTouchesDiskImmediately: false,
        requiresSnapshotBeforeWrite: false
    )

    private let state: MCPFakeEditorState

    init(text: String) {
        self.state = MCPFakeEditorState(text: text)
    }

    func readDocument() async throws -> EditorDocument {
        EditorDocument(
            adapterID: capabilities.adapterID,
            appName: capabilities.appName,
            bundleID: capabilities.bundleID,
            name: "fake.md",
            path: nil,
            text: await state.text
        )
    }

    func readSelection() async throws -> String {
        ""
    }

    func replaceSelection(with text: String) async throws -> EditorMutationResult {
        await state.setText(text)
        return mutationResult(snapshotID: nil)
    }

    func selectRange(_ range: EditorTextRange) async throws -> EditorMutationResult {
        mutationResult(snapshotID: nil, warning: "\(range.location),\(range.length)")
    }

    func applyWholeText(_ text: String, snapshot: EditorSnapshot?) async throws -> EditorMutationResult {
        await state.setText(text)
        return mutationResult(snapshotID: snapshot?.id)
    }

    func restoreSnapshot(_ snapshot: EditorSnapshot) async throws -> EditorMutationResult {
        await state.setText(snapshot.document.text)
        return mutationResult(snapshotID: snapshot.id)
    }

    func save() async throws -> EditorCommandResult {
        EditorCommandResult(adapterID: capabilities.adapterID, documentName: "fake.md", path: nil, command: "save", verified: true)
    }

    func undo() async throws -> EditorCommandResult {
        EditorCommandResult(adapterID: capabilities.adapterID, documentName: "fake.md", path: nil, command: "undo", verified: true)
    }

    private func mutationResult(snapshotID: String?, warning: String? = nil) -> EditorMutationResult {
        EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: "fake.md",
            path: nil,
            snapshotID: snapshotID,
            verified: true,
            warning: warning
        )
    }
}

private extension MCPFakeEditorState {
    func setText(_ newText: String) {
        text = newText
    }
}
