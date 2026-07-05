import EditorBridgeKit
import Foundation

// EditorBridgeMCPApplication is the product-specific half of the MCP server.
// MCPProtocolServer handles JSON-RPC and MCP plumbing; this class decides which
// editor operations exist, how they are grouped for progressive discovery, and
// how tool calls map onto EditorBridgeService.
final class EditorBridgeMCPApplication: MCPProtocolApplication, @unchecked Sendable {
    let serverName = "editorbridge"
    let serverVersion = "0.1.0"
    let instructions = "EditorBridge exposes local GUI editor automation. Snapshot before whole-buffer mutation, prefer selected text when present, and fail closed when the active editor is ambiguous."

    private let bridge: EditorBridgeService
    // enabledToolNames is a concrete-tool allow-list. Discovery tools are
    // always present so clients can still learn why a concrete tool is missing.
    private let enabledToolNames: Set<String>?
    private let skillsDirectory: URL?
    // directToolNames controls which concrete tools are promoted into
    // tools/list. nil/empty means proxy-only; "*" promotes every enabled tool.
    private let directToolNames: Set<String>?

    init(
        bridge: EditorBridgeService,
        enabledToolNames: Set<String>? = nil,
        skillsDirectory: URL? = nil,
        directToolNames: Set<String>? = nil
    ) {
        self.bridge = bridge
        self.enabledToolNames = enabledToolNames
        self.skillsDirectory = skillsDirectory
        self.directToolNames = directToolNames
    }

    static var defaultToolSummaries: [EditorBridgeMCPToolSummary] {
        // The menu app wants to show the concrete editor operations, not the
        // small MCP discovery façade. Use the full catalog here.
        concreteToolDefinitions().map { tool in
            EditorBridgeMCPToolSummary(
                name: tool.name,
                description: tool.description,
                readOnly: tool.annotations["readOnlyHint"] as? Bool ?? false,
                destructive: tool.annotations["destructiveHint"] as? Bool ?? false
            )
        }
    }

    func toolDefinitions() -> [MCPToolDefinition] {
        // Progressive discovery: default tools/list stays tiny, and concrete
        // editor tools are reached through editor_tool_search/describe/call.
        // Opt-in direct tools can still be appended for clients that benefit
        // from seeing a few concrete schemas upfront.
        var tools = Self.discoveryToolDefinitions()
        tools.append(contentsOf: directConcreteToolDefinitions())
        return tools
    }

    private func callableConcreteToolDefinitions() -> [MCPToolDefinition] {
        // Search and proxy calls should only expose tools allowed by the current
        // host configuration. This keeps the allow-list effective even though
        // concrete tools are hidden from tools/list by default.
        let tools = Self.concreteToolDefinitions()
        guard let enabledToolNames else {
            return tools
        }
        return tools.filter { enabledToolNames.contains($0.name) }
    }

    private func directConcreteToolDefinitions() -> [MCPToolDefinition] {
        // Direct promotion is deliberately layered after the enabled-tool
        // filter. A disabled tool must not become callable just because a host
        // also asked for "*" direct registration.
        guard let directToolNames, !directToolNames.isEmpty else {
            return []
        }

        let tools = callableConcreteToolDefinitions()
        if directToolNames.contains("*") {
            return tools
        }
        return tools.filter { directToolNames.contains($0.name) }
    }

    func callTool(name: String, arguments args: [String: Any]) async throws -> MCPToolCallResponse {
        // The protocol core already verified that direct calls target an
        // advertised tool. Hidden concrete tools enter here only through
        // editor_tool_call, which performs its own validation below.
        switch name {
        case "editor_tool_search":
            return try MCPToolCallResponse(result: jsonToolResult(searchTools(args)))

        case "editor_tool_describe":
            return try MCPToolCallResponse(result: jsonToolResult(describeTool(args)))

        case "editor_tool_call":
            return try await proxyToolCall(args)

        default:
            return try await callConcreteTool(name: name, arguments: args)
        }
    }

    private func callConcreteTool(name: String, arguments args: [String: Any]) async throws -> MCPToolCallResponse {
        // Concrete handlers are intentionally boring adapters around
        // EditorBridgeService. The service owns target resolution, snapshots,
        // stale-buffer checks, and event recording; the MCP layer owns argument
        // parsing and response/resource-notification shape.
        switch name {
        case "editor_discover":
            return try MCPToolCallResponse(result: jsonToolResult(jsonObject(await bridge.discover())))

        case "editor_probe":
            return try MCPToolCallResponse(result: jsonToolResult(jsonObject(await bridge.probeAdapters())))

        case "editor_list_events":
            return try MCPToolCallResponse(result: jsonToolResult(jsonObject(await bridge.listEvents())))

        case "editor_check_permissions":
            return try MCPToolCallResponse(result: jsonToolResult(jsonObject(EditorBridgePermissions.status())))

        case "editor_request_accessibility":
            return try MCPToolCallResponse(result: jsonToolResult(jsonObject(EditorBridgePermissions.requestAccessibility(openSettings: true))))

        case "editor_open_accessibility_settings":
            return MCPToolCallResponse(result: jsonToolResult([
                "opened": EditorBridgePermissions.openAccessibilitySettings(),
                "url": EditorBridgePermissions.accessibilitySettingsURL,
            ] as [String: Any]))

        case "editor_active_document":
            return try await MCPToolCallResponse(result: jsonToolResult(jsonObject(bridge.activeDocument())))

        case "editor_read":
            let document = try await bridge.read(adapterID: stringArg(args, "adapter_id"))
            return try MCPToolCallResponse(result: jsonToolResult(jsonObject(document)))

        case "editor_read_selection":
            let selection = try await bridge.readSelection(adapterID: stringArg(args, "adapter_id"))
            return MCPToolCallResponse(result: textToolResult(selection))

        case "editor_snapshot":
            let snapshot = try await bridge.snapshot(adapterID: stringArg(args, "adapter_id"))
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(snapshot)),
                updatedResourceURIs: [
                    // Snapshot changes affect both the event stream and the
                    // snapshot resource namespace. active/document is included
                    // because snapshot capture also reads the live document.
                    "editorbridge://events",
                    "editorbridge://active/document",
                    "editorbridge://snapshots/\(snapshot.id)",
                ]
            )

        case "editor_preview_patch":
            let preview = try await bridge.previewPatch(
                snapshotID: stringArg(args, "snapshot_id", required: true) ?? "",
                patch: patchArg(args)
            )
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(preview)),
                updatedResourceURIs: ["editorbridge://events"]
            )

        case "editor_replace_selection":
            let result = try await bridge.replaceSelection(
                adapterID: stringArg(args, "adapter_id"),
                text: stringArg(args, "text", required: true) ?? ""
            )
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: editorMutationResourceURIs
            )

        case "editor_select_range":
            let result = try await bridge.selectRange(
                adapterID: stringArg(args, "adapter_id"),
                range: textRangeArg(args)
            )
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: ["editorbridge://events", "editorbridge://active/selection"]
            )

        case "editor_apply_text":
            let allowWithoutSnapshot = try boolArg(args, "allow_without_snapshot", default: false)
            let snapshotID = try stringArg(args, "snapshot_id")
            if !allowWithoutSnapshot && snapshotID == nil {
                // Whole-buffer replacement is the riskiest editor action, so
                // MCP enforces the snapshot requirement before the service gets
                // a chance to touch any GUI editor.
                throw MCPProtocolError.invalidParams("snapshot_id is required unless allow_without_snapshot is true")
            }
            let result = try await bridge.applyWholeText(
                adapterID: stringArg(args, "adapter_id"),
                text: stringArg(args, "text", required: true) ?? "",
                snapshotID: snapshotID
            )
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: editorMutationResourceURIs
            )

        case "editor_apply_patch":
            let result = try await bridge.applyPatch(
                snapshotID: stringArg(args, "snapshot_id", required: true) ?? "",
                patch: patchArg(args)
            )
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: editorMutationResourceURIs
            )

        case "editor_save":
            let result = try await bridge.save(adapterID: stringArg(args, "adapter_id"))
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: ["editorbridge://events", "editorbridge://active/document"]
            )

        case "editor_undo":
            let result = try await bridge.undo(adapterID: stringArg(args, "adapter_id"))
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: editorMutationResourceURIs
            )

        case "editor_restore_snapshot":
            let result = try await bridge.restoreSnapshot(id: stringArg(args, "snapshot_id", required: true) ?? "")
            return try MCPToolCallResponse(
                result: jsonToolResult(jsonObject(result)),
                updatedResourceURIs: editorMutationResourceURIs
            )

        default:
            throw MCPProtocolError.unknownTool(name)
        }
    }

    private func searchTools(_ args: [String: Any]) throws -> [String: Any] {
        // Search returns compact descriptors rather than schemas. This mirrors
        // the Pi MCP adapter pattern: agents can ask "what do I need for this
        // task?" without spending context on every parameter description.
        let query = try stringArg(args, "query")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let category = try stringArg(args, "category")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let includeDisabled = try boolArg(args, "include_disabled", default: false)
        let limit = max(1, min(try intArg(args, "limit") ?? 8, 25))

        let sourceTools = includeDisabled ? Self.concreteToolDefinitions() : callableConcreteToolDefinitions()
        // Space-separated search terms are OR'd. That makes broad task searches
        // useful ("selection patch") without requiring the agent to know exact
        // tool names in advance.
        let tokens = query?
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !$0.isEmpty } ?? []

        let matches = sourceTools.filter { tool in
            let categories = toolCategories(for: tool.name)
            if let category, !category.isEmpty, !categories.contains(category) {
                return false
            }

            guard !tokens.isEmpty else {
                return true
            }

            let haystack = ([tool.name, tool.description] + categories).joined(separator: " ").lowercased()
            return tokens.contains { haystack.contains($0) }
        }

        return [
            "tools": matches.prefix(limit).map { toolDescriptor($0, includeSchema: false) },
            "count": min(matches.count, limit),
            "total": matches.count,
            "hint": "Call editor_tool_describe with a tool name, then editor_tool_call with tool and arguments.",
        ]
    }

    private func describeTool(_ args: [String: Any]) throws -> [String: Any] {
        // Describe can reveal disabled tools because it is read-only metadata.
        // The enabled flag and hint tell the caller whether editor_tool_call can
        // actually invoke it in this server configuration.
        let name = try stringArg(args, "tool", required: true) ?? ""
        guard let tool = Self.concreteToolDefinitions().first(where: { $0.name == name }) else {
            throw MCPProtocolError.unknownTool(name)
        }

        var descriptor = toolDescriptor(tool, includeSchema: true)
        descriptor["hint"] = isConcreteToolEnabled(name)
            ? "Invoke with editor_tool_call using this tool name and a JSON arguments object."
            : "This tool is disabled by the current EditorBridge MCP configuration."
        return descriptor
    }

    private func proxyToolCall(_ args: [String: Any]) async throws -> MCPToolCallResponse {
        // The proxy is the only path from the compact discovery surface to the
        // full editor operation set. It intentionally refuses to recursively
        // call discovery tools, then validates the concrete arguments against
        // the concrete tool schema before dispatching.
        let name = try stringArg(args, "tool", required: true) ?? ""
        guard !Self.discoveryToolDefinitions().contains(where: { $0.name == name }) else {
            throw MCPProtocolError.invalidParams("editor_tool_call cannot call discovery tools")
        }
        guard let tool = callableConcreteToolDefinitions().first(where: { $0.name == name }) else {
            throw MCPProtocolError.unknownTool(name)
        }

        let toolArgs = try proxyArguments(args)
        try validateNoUnknownArguments(toolArgs, schema: tool.inputSchema)
        try validateRequiredArguments(toolArgs, schema: tool.inputSchema)
        return try await callConcreteTool(name: name, arguments: toolArgs)
    }

    private func proxyArguments(_ args: [String: Any]) throws -> [String: Any] {
        // Some hosts can pass nested objects, others prefer JSON strings for
        // proxy arguments. Supporting both keeps the API pleasant for Codex and
        // Pi-style clients without duplicating tools.
        if let object = args["arguments"] as? [String: Any] {
            return object
        }

        if let text = args["arguments_json"] as? String {
            guard let data = text.data(using: .utf8) else {
                throw MCPProtocolError.invalidParams("arguments_json must be UTF-8 JSON")
            }
            let value = try JSONSerialization.jsonObject(with: data)
            guard let object = value as? [String: Any] else {
                throw MCPProtocolError.invalidParams("arguments_json must decode to an object")
            }
            return object
        }

        return [:]
    }

    private func toolDescriptor(_ tool: MCPToolDefinition, includeSchema: Bool) -> [String: Any] {
        // Compact descriptors are stable enough for agents to rank candidates,
        // while full descriptors include the input schema only after the agent
        // has selected a specific tool.
        var descriptor: [String: Any] = [
            "name": tool.name,
            "summary": tool.description,
            "categories": toolCategories(for: tool.name),
            "readOnly": tool.annotations["readOnlyHint"] as? Bool ?? false,
            "destructive": tool.annotations["destructiveHint"] as? Bool ?? false,
            "enabled": isConcreteToolEnabled(tool.name),
            "direct": directConcreteToolDefinitions().contains { $0.name == tool.name },
        ]
        if includeSchema {
            descriptor["description"] = tool.description
            descriptor["inputSchema"] = tool.inputSchema
            if !tool.annotations.isEmpty {
                descriptor["annotations"] = tool.annotations
            }
        }
        return descriptor
    }

    private func isConcreteToolEnabled(_ name: String) -> Bool {
        guard let enabledToolNames else {
            return true
        }
        return enabledToolNames.contains(name)
    }

    private func toolCategories(for name: String) -> [String] {
        // Categories are deliberately hand-curated. They are not only UI labels;
        // they are retrieval hints for agents searching by task.
        switch name {
        case "editor_discover":
            return ["discovery", "diagnostics"]
        case "editor_probe":
            return ["discovery", "diagnostics", "workflow"]
        case "editor_list_events":
            return ["diagnostics", "events"]
        case "editor_check_permissions", "editor_request_accessibility", "editor_open_accessibility_settings":
            return ["permissions", "diagnostics"]
        case "editor_active_document", "editor_read":
            return ["read", "document"]
        case "editor_read_selection":
            return ["read", "selection"]
        case "editor_snapshot":
            return ["snapshot", "read", "safety"]
        case "editor_preview_patch":
            return ["patch", "preview", "safety"]
        case "editor_replace_selection":
            return ["write", "selection"]
        case "editor_select_range":
            return ["selection", "write"]
        case "editor_apply_text":
            return ["write", "document", "safety"]
        case "editor_apply_patch":
            return ["patch", "write", "safety"]
        case "editor_save":
            return ["save", "write"]
        case "editor_undo":
            return ["undo", "restore", "safety"]
        case "editor_restore_snapshot":
            return ["restore", "snapshot", "write", "safety"]
        default:
            return ["editor"]
        }
    }

    func resourceDefinitions() -> [[String: Any]] {
        [
            [
                "uri": "editorbridge://capabilities",
                "name": "EditorBridge Capabilities",
                "description": "Supported editor adapters and normalized capabilities.",
                "mimeType": "application/json",
            ],
            [
                "uri": "editorbridge://probes",
                "name": "EditorBridge Adapter Probes",
                "description": "Installed/running/frontmost state and automation scores for supported editor adapters.",
                "mimeType": "application/json",
            ],
            [
                "uri": "editorbridge://permissions",
                "name": "EditorBridge Permissions",
                "description": "Host permissions needed for GUI editor automation.",
                "mimeType": "application/json",
            ],
            [
                "uri": "editorbridge://events",
                "name": "EditorBridge Events",
                "description": "Recent bridge operation events.",
                "mimeType": "application/json",
            ],
            [
                "uri": "editorbridge://active/document",
                "name": "Active Editor Document",
                "description": "Current active editor document, if a supported editor is frontmost.",
                "mimeType": "application/json",
            ],
            [
                "uri": "editorbridge://active/selection",
                "name": "Active Editor Selection",
                "description": "Current selected text, if the active adapter supports direct selection reads.",
                "mimeType": "text/plain",
            ],
            [
                "uri": "editorbridge://safety-policy",
                "name": "EditorBridge Safety Policy",
                "description": "Mutation safety rules for editor automation.",
                "mimeType": "text/markdown",
            ],
            [
                "uri": "editorbridge://skills",
                "name": "EditorBridge Hosted Skills",
                "description": "Portable editor workflow descriptions exposed by EditorBridge.",
                "mimeType": "text/markdown",
            ],
        ]
    }

    func resourceTemplateDefinitions() -> [[String: Any]] {
        [
            [
                "uriTemplate": "editorbridge://snapshots/{id}",
                "name": "EditorBridge Snapshot",
                "description": "Snapshot metadata and captured text for a snapshot created by editor_snapshot.",
                "mimeType": "application/json",
            ],
        ]
    }

    func readResource(uri: String) async throws -> [String: Any] {
        switch uri {
        case "editorbridge://capabilities":
            return try jsonResource(uri: uri, mimeType: "application/json", value: jsonObject(await bridge.discover()))

        case "editorbridge://probes":
            return try jsonResource(uri: uri, mimeType: "application/json", value: jsonObject(await bridge.probeAdapters()))

        case "editorbridge://permissions":
            return try jsonResource(uri: uri, mimeType: "application/json", value: jsonObject(EditorBridgePermissions.status()))

        case "editorbridge://events":
            return try jsonResource(uri: uri, mimeType: "application/json", value: jsonObject(await bridge.listEvents()))

        case "editorbridge://active/document":
            let document = try await bridge.activeDocument()
            return try jsonResource(uri: uri, mimeType: "application/json", value: jsonObject(document))

        case "editorbridge://active/selection":
            return textResource(uri: uri, mimeType: "text/plain", text: try await bridge.readSelection())

        case "editorbridge://safety-policy":
            return textResource(uri: uri, mimeType: "text/markdown", text: safetyPolicyText())

        case "editorbridge://skills":
            return textResource(uri: uri, mimeType: "text/markdown", text: hostedSkillsText())

        default:
            if let snapshotID = snapshotID(from: uri),
               let snapshot = await bridge.snapshot(id: snapshotID) {
                return try jsonResource(uri: uri, mimeType: "application/json", value: jsonObject(snapshot))
            }
            throw MCPProtocolError.unknownResource(uri)
        }
    }

    func promptDefinitions() -> [MCPPromptDefinition] {
        [
            MCPPromptDefinition(
                name: "rewrite_selection",
                description: "Rewrite the active selection while preserving Markdown structure.",
                inputSchema: objectSchema(properties: [
                    "instruction": stringSchema(description: "Rewrite instruction or tone."),
                ]),
                arguments: [
                    ["name": "instruction", "description": "Rewrite instruction or tone.", "required": false],
                ],
                categories: ["editing", "selection", "markdown"]
            ),
            MCPPromptDefinition(
                name: "review_markdown",
                description: "Review the active selection or document as Markdown.",
                inputSchema: objectSchema(properties: [
                    "focus": stringSchema(description: "Review focus, such as clarity, structure, links, or style."),
                ]),
                arguments: [
                    ["name": "focus", "description": "Review focus, such as clarity, structure, links, or style.", "required": false],
                ],
                categories: ["review", "markdown"]
            ),
            MCPPromptDefinition(
                name: "propose_document_patch",
                description: "Propose a safe patch for the active editor document. Does not mutate by itself.",
                inputSchema: objectSchema(
                    properties: [
                        "goal": stringSchema(description: "Desired document change."),
                    ],
                    required: ["goal"]
                ),
                arguments: [
                    ["name": "goal", "description": "Desired document change.", "required": true],
                ],
                categories: ["editing", "patch", "markdown"]
            ),
        ]
    }

    func getPrompt(name: String, arguments args: [String: Any]) async throws -> [String: Any] {
        switch name {
        case "rewrite_selection":
            let instruction = args["instruction"] as? String ?? "Improve clarity while preserving meaning."
            return promptResult(
                description: "Rewrite the active selection safely.",
                categories: ["editing", "selection", "markdown"],
                text: """
                Rewrite the active editor selection.

                Instruction: \(instruction)

                Required flow:
                1. Call editor_read_selection.
                2. Produce replacement text only after preserving Markdown syntax.
                3. Call editor_replace_selection only if the user requested an edit.
                4. If selection replacement is unsupported, explain the limitation instead of rewriting the whole document.
                """
            )

        case "review_markdown":
            let focus = args["focus"] as? String ?? "clarity, structure, and Markdown correctness"
            return promptResult(
                description: "Review Markdown from the active editor context.",
                categories: ["review", "markdown"],
                text: """
                Review the active editor Markdown for \(focus).

                Prefer editor_read_selection when text is selected. Use editor_read for whole-document review only when no selection is available or the user asks for document-wide feedback. Do not mutate the editor.
                """
            )

        case "propose_document_patch":
            let goal = args["goal"] as? String ?? ""
            return promptResult(
                description: "Propose a safe document patch.",
                categories: ["editing", "patch", "markdown"],
                text: """
                Propose a patch for the active editor document.

                Goal: \(goal)

                Required flow:
                1. Call editor_snapshot.
                2. Read and reason over the snapshotted text.
                3. Present a concise patch summary.
                4. Apply edits only with editor_apply_text or a future patch tool using the snapshot_id.
                5. Remember that MarkEdit source writes hit disk immediately and iA Writer may autosave after a delay.
                """
            )

        default:
            throw MCPProtocolError.unknownPrompt(name)
        }
    }

    private static func discoveryToolDefinitions() -> [MCPToolDefinition] {
        // These are the only tools shown by default. Keep their schemas small
        // and general because every MCP client pays for them at startup.
        [
            MCPToolDefinition(
                name: "editor_tool_search",
                description: "Search EditorBridge editor tools by task, name, or category without loading every tool schema into context.",
                inputSchema: objectSchema(properties: [
                    "query": stringSchema(description: "Optional words to match against tool names, descriptions, and categories."),
                    "category": stringSchema(description: "Optional category such as discovery, read, selection, snapshot, patch, write, save, undo, restore, permissions, diagnostics, or workflow."),
                    "include_disabled": booleanSchema(description: "Include disabled tools in search results. Defaults to false."),
                    "limit": [
                        "type": "integer",
                        "description": "Maximum number of tools to return. Defaults to 8.",
                    ],
                ]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_tool_describe",
                description: "Return full schema and safety metadata for a single EditorBridge tool after discovery.",
                inputSchema: objectSchema(
                    properties: [
                        "tool": stringSchema(description: "Tool name to describe, such as editor_snapshot or editor_apply_patch."),
                    ],
                    required: ["tool"]
                ),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_tool_call",
                description: "Call a discovered EditorBridge tool by name with JSON arguments. Use after editor_tool_search or editor_tool_describe.",
                inputSchema: objectSchema(
                    properties: [
                        "tool": stringSchema(description: "Concrete EditorBridge tool name to invoke."),
                        "arguments": [
                            "type": "object",
                            "description": "Arguments for the concrete EditorBridge tool.",
                            "additionalProperties": true,
                        ],
                        "arguments_json": stringSchema(description: "JSON object string for clients that serialize tool arguments as strings."),
                    ],
                    required: ["tool"]
                ),
                annotations: destructiveAnnotations()
            ),
        ]
    }

    private static func concreteToolDefinitions() -> [MCPToolDefinition] {
        // The full editor vocabulary. These definitions are used by
        // editor_tool_search/describe/call and optionally promoted directly by
        // EDITORBRIDGE_DIRECT_TOOLS.
        [
            MCPToolDefinition(
                name: "editor_discover",
                description: "List supported editor adapters and their capabilities.",
                inputSchema: objectSchema(properties: [:]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_probe",
                description: "Probe supported editor adapters for installed/running/frontmost state and rank automatable targets.",
                inputSchema: objectSchema(properties: [:]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_list_events",
                description: "List recent EditorBridge operation events.",
                inputSchema: objectSchema(properties: [:]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_check_permissions",
                description: "Report EditorBridge host permissions, including macOS Accessibility trust.",
                inputSchema: objectSchema(properties: [:]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_request_accessibility",
                description: "Ask macOS to request Accessibility trust for the hosting process and open Privacy & Security > Accessibility if manual approval is still needed.",
                inputSchema: objectSchema(properties: [:]),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_open_accessibility_settings",
                description: "Open macOS Accessibility privacy settings.",
                inputSchema: objectSchema(properties: [:]),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_active_document",
                description: "Read metadata and text for the active supported editor document.",
                inputSchema: objectSchema(properties: [:]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_read",
                description: "Read metadata and text from a supported editor document.",
                inputSchema: objectSchema(properties: [
                    "adapter_id": stringSchema(description: "Optional adapter ID such as markedit, textedit, or ia-writer. If omitted, EditorBridge uses the frontmost supported app."),
                ]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_read_selection",
                description: "Read selected text from a supported editor.",
                inputSchema: objectSchema(properties: [
                    "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_snapshot",
                description: "Capture the current editor buffer before mutation.",
                inputSchema: objectSchema(properties: [
                    "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ]),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_preview_patch",
                description: "Preview a literal replacement patch against an existing snapshot without mutating the editor.",
                inputSchema: objectSchema(
                    properties: [
                        "snapshot_id": stringSchema(description: "Snapshot ID captured from editor_snapshot."),
                    ].merging(patchInputProperties()) { current, _ in current },
                    required: ["snapshot_id"]
                ),
                annotations: readOnlyAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_replace_selection",
                description: "Replace the current editor selection. This is only available for adapters with direct selection write support.",
                inputSchema: objectSchema(
                    properties: [
                        "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                        "text": stringSchema(description: "Replacement text."),
                    ],
                    required: ["text"]
                ),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_select_range",
                description: "Select a UTF-16 character range in the active editor buffer.",
                inputSchema: objectSchema(
                    properties: [
                        "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                        "location": [
                            "type": "integer",
                            "description": "Zero-based UTF-16 character offset.",
                        ],
                        "length": [
                            "type": "integer",
                            "description": "UTF-16 character length.",
                        ],
                    ],
                    required: ["location", "length"]
                ),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_apply_text",
                description: "Replace the whole editor buffer. Requires snapshot_id by default.",
                inputSchema: objectSchema(
                    properties: [
                        "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                        "text": stringSchema(description: "Full replacement text."),
                        "snapshot_id": stringSchema(description: "Snapshot ID captured from editor_snapshot."),
                        "allow_without_snapshot": booleanSchema(description: "Allow whole-buffer mutation without a snapshot. Defaults to false."),
                    ],
                    required: ["text"]
                ),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_apply_patch",
                description: "Apply a literal replacement patch after verifying that the live editor buffer still matches the snapshot.",
                inputSchema: objectSchema(
                    properties: [
                        "snapshot_id": stringSchema(description: "Snapshot ID captured from editor_snapshot."),
                    ].merging(patchInputProperties()) { current, _ in current },
                    required: ["snapshot_id"]
                ),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_save",
                description: "Save the active editor document.",
                inputSchema: objectSchema(properties: [
                    "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ]),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_undo",
                description: "Invoke Undo in the active editor.",
                inputSchema: objectSchema(properties: [
                    "adapter_id": stringSchema(description: "Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ]),
                annotations: destructiveAnnotations()
            ),
            MCPToolDefinition(
                name: "editor_restore_snapshot",
                description: "Restore a previously captured snapshot.",
                inputSchema: objectSchema(
                    properties: [
                        "snapshot_id": stringSchema(description: "Snapshot ID to restore."),
                    ],
                    required: ["snapshot_id"]
                ),
                annotations: destructiveAnnotations()
            ),
        ]
    }

    private var editorMutationResourceURIs: [String] {
        [
            "editorbridge://events",
            "editorbridge://active/document",
            "editorbridge://active/selection",
        ]
    }

    private func snapshotID(from uri: String) -> String? {
        let prefix = "editorbridge://snapshots/"
        guard uri.hasPrefix(prefix) else { return nil }
        let id = String(uri.dropFirst(prefix.count))
        return id.isEmpty ? nil : id.removingPercentEncoding ?? id
    }

    private func textResource(uri: String, mimeType: String, text: String) -> [String: Any] {
        [
            "contents": [
                [
                    "uri": uri,
                    "mimeType": mimeType,
                    "text": text,
                ],
            ],
        ]
    }

    private func jsonResource(uri: String, mimeType: String, value: Any) throws -> [String: Any] {
        textResource(uri: uri, mimeType: mimeType, text: jsonText(value))
    }

    private func promptResult(description: String, categories: [String], text: String) -> [String: Any] {
        [
            "description": description,
            "categories": categories,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        "type": "text",
                        "text": text,
                    ],
                ],
            ],
        ]
    }

    private func safetyPolicyText() -> String {
        """
        # EditorBridge Safety Policy

        - Prefer selection edits over whole-document edits.
        - Capture a snapshot before any whole-buffer mutation.
        - Use the snapshot ID when applying or restoring text.
        - Treat MarkEdit source writes and iA Writer scripted writes as potentially disk-touching.
        - Do not infer file identity from window title when `path` is unavailable.
        - Stop on unsupported capabilities instead of falling back to blind typing.
        """
    }

    private func hostedSkillsText() -> String {
        // Skills are exposed as a resource, not as individual MCP prompts/tools.
        // This lets agents load workflow guidance when useful without making
        // every hosted writing skill part of the initial protocol context.
        var text = """
        # EditorBridge Hosted Skills

        ## safe-selection-rewrite
        Read selected text, rewrite it while preserving Markdown syntax, then replace the selection only when direct selection replacement is supported.

        ## markdown-cleanup
        Snapshot the active document, propose Markdown cleanup, and apply only after verification against the snapshot.

        ## markedit-source-patch
        Snapshot before source mutation because MarkEdit writes are immediately reflected on disk.

        ## ia-writer-autosave-caution
        Treat scripted text changes as live-buffer mutations that may autosave after a delay.
        """

        guard let skillsDirectory else {
            return text
        }

        text.append("\n\n## Configured Skills Folder\n\n")
        text.append(skillsDirectory.path)

        let skillEntries = discoverSkillEntries(in: skillsDirectory)
        if skillEntries.isEmpty {
            text.append("\n\nNo `SKILL.md` files were found in the configured folder.")
        } else {
            text.append("\n\n## Folder Skills\n")
            for entry in skillEntries {
                text.append("\n- `\(entry.name)`")
                if let summary = entry.summary {
                    text.append(": \(summary)")
                }
            }
        }

        return text
    }

    private func discoverSkillEntries(in directory: URL) -> [(name: String, summary: String?)] {
        // Hosted skills follow the Codex/Pi-style "folder with SKILL.md" shape.
        // We only list one level deep to keep this resource quick and bounded.
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else {
                return nil
            }

            let skillURL = url.appendingPathComponent("SKILL.md")
            guard FileManager.default.fileExists(atPath: skillURL.path) else {
                return nil
            }

            return (name: url.lastPathComponent, summary: skillSummary(from: skillURL))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func skillSummary(from url: URL) -> String? {
        // A lightweight YAML-frontmatter scan is enough for the preferences UI
        // and MCP resource. The full skill text remains in the user's folder.
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return contents
            .split(separator: "\n")
            .compactMap { line -> String? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("description:") else {
                    return nil
                }
                return String(trimmed.dropFirst("description:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .first
    }
}
