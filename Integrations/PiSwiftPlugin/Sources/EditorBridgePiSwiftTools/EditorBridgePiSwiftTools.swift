import EditorBridgeKit
import Foundation
import PiExtensionSDK

// Native PiSwift tool surface for EditorBridge. The tools mirror the concrete
// MCP vocabulary so Pi can call the bridge without going through JSON-RPC, while
// still sharing EditorBridgeService, snapshots, and patch safety behavior.
public enum EditorBridgePiSwiftTools {
    public static func makeTools(bridge: EditorBridgeService = EditorBridgeService()) -> [CustomTool] {
        // Each closure is intentionally thin: parse Pi tool parameters, call the
        // shared bridge service, and return either JSON details or text. Safety
        // decisions live in EditorBridgeService/adapters so MCP and PiSwift stay
        // behaviorally aligned.
        [
            tool(
                name: "editor_discover",
                label: "EditorBridge Discover",
                description: "List supported editor adapters and their capabilities.",
                parameters: objectSchema()
            ) { _, _, _, _, _ in
                let capabilities = await bridge.discover()
                return try jsonResult(capabilities)
            },
            tool(
                name: "editor_probe",
                label: "EditorBridge Probe",
                description: "Probe supported editor adapters for installed/running/frontmost state and automation score.",
                parameters: objectSchema()
            ) { _, _, _, _, _ in
                let probes = await bridge.probeAdapters()
                return try jsonResult(probes)
            },
            tool(
                name: "editor_list_events",
                label: "EditorBridge Events",
                description: "List recent EditorBridge operation events.",
                parameters: objectSchema()
            ) { _, _, _, _, _ in
                let events = await bridge.listEvents()
                return try jsonResult(events)
            },
            tool(
                name: "editor_check_permissions",
                label: "EditorBridge Permissions",
                description: "Report EditorBridge host permissions, including macOS Accessibility trust.",
                parameters: objectSchema()
            ) { _, _, _, _, _ in
                try jsonResult(EditorBridgePermissions.status())
            },
            tool(
                name: "editor_request_accessibility",
                label: "EditorBridge Request Accessibility",
                description: "Ask macOS to show the Accessibility permission prompt for the hosting process.",
                parameters: objectSchema()
            ) { _, _, _, _, _ in
                try jsonResult(EditorBridgePermissions.status(prompt: true))
            },
            tool(
                name: "editor_open_accessibility_settings",
                label: "EditorBridge Accessibility Settings",
                description: "Open macOS Accessibility privacy settings.",
                parameters: objectSchema()
            ) { _, _, _, _, _ in
                let opened = EditorBridgePermissions.openAccessibilitySettings()
                return textResult(
                    opened ? "Opened Accessibility settings" : "Could not open Accessibility settings",
                    details: [
                        "opened": opened,
                        "url": EditorBridgePermissions.accessibilitySettingsURL,
                    ]
                )
            },
            tool(
                name: "editor_read",
                label: "EditorBridge Read",
                description: "Read metadata and text from a supported editor document.",
                parameters: objectSchema(properties: [
                    "adapter_id": stringSchema("Optional adapter ID such as markedit, textedit, textastic, or ia-writer."),
                ])
            ) { _, params, _, _, _ in
                let document = try await bridge.read(adapterID: stringArg(params, "adapter_id"))
                return try jsonResult(document)
            },
            tool(
                name: "editor_read_selection",
                label: "EditorBridge Selection",
                description: "Read selected text from a supported editor.",
                parameters: objectSchema(properties: [
                    "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ])
            ) { _, params, _, _, _ in
                let text = try await bridge.readSelection(adapterID: stringArg(params, "adapter_id"))
                return textResult(text, details: ["text": text])
            },
            tool(
                name: "editor_snapshot",
                label: "EditorBridge Snapshot",
                description: "Capture the current editor buffer before mutation.",
                parameters: objectSchema(properties: [
                    "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ])
            ) { _, params, _, _, _ in
                let snapshot = try await bridge.snapshot(adapterID: stringArg(params, "adapter_id"))
                return try jsonResult(snapshot)
            },
            tool(
                name: "editor_replace_selection",
                label: "EditorBridge Replace Selection",
                description: "Replace the current editor selection when direct selection writes are supported.",
                parameters: objectSchema(
                    properties: [
                        "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                        "text": stringSchema("Replacement text."),
                    ],
                    required: ["text"]
                )
            ) { _, params, _, _, _ in
                let result = try await bridge.replaceSelection(
                    adapterID: stringArg(params, "adapter_id"),
                    text: stringArg(params, "text", required: true) ?? ""
                )
                return try jsonResult(result)
            },
            tool(
                name: "editor_select_range",
                label: "EditorBridge Select Range",
                description: "Select a UTF-16 character range in the active editor buffer.",
                parameters: objectSchema(
                    properties: [
                        "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                        "location": integerSchema("Zero-based UTF-16 character offset."),
                        "length": integerSchema("UTF-16 character length."),
                    ],
                    required: ["location", "length"]
                )
            ) { _, params, _, _, _ in
                let result = try await bridge.selectRange(
                    adapterID: stringArg(params, "adapter_id"),
                    range: try textRange(params)
                )
                return try jsonResult(result)
            },
            tool(
                name: "editor_apply_text",
                label: "EditorBridge Apply Text",
                description: "Replace the whole editor buffer. Requires snapshot_id unless allow_without_snapshot is true.",
                parameters: objectSchema(
                    properties: [
                        "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                        "text": stringSchema("Full replacement text."),
                        "snapshot_id": stringSchema("Snapshot ID captured from editor_snapshot."),
                        "allow_without_snapshot": booleanSchema("Allow whole-buffer mutation without a snapshot. Defaults to false."),
                    ],
                    required: ["text"]
                )
            ) { _, params, _, _, _ in
                let allowWithoutSnapshot = try boolArg(params, "allow_without_snapshot", default: false)
                let snapshotID = try stringArg(params, "snapshot_id")
                if !allowWithoutSnapshot && snapshotID == nil {
                    // Match the MCP layer's whole-buffer safety gate: agents
                    // need either a snapshot token or an explicit opt-out.
                    throw EditorBridgePiSwiftToolsError.invalidArgument("snapshot_id is required unless allow_without_snapshot is true")
                }
                let result = try await bridge.applyWholeText(
                    adapterID: stringArg(params, "adapter_id"),
                    text: stringArg(params, "text", required: true) ?? "",
                    snapshotID: snapshotID
                )
                return try jsonResult(result)
            },
            tool(
                name: "editor_preview_patch",
                label: "EditorBridge Preview Patch",
                description: "Preview a literal replacement patch or unified diff against an existing snapshot without mutating the editor.",
                parameters: patchToolSchema(requiredSnapshot: true)
            ) { _, params, _, _, _ in
                let preview = try await bridge.previewPatch(
                    snapshotID: stringArg(params, "snapshot_id", required: true) ?? "",
                    patch: patchArg(params)
                )
                return try jsonResult(preview)
            },
            tool(
                name: "editor_apply_patch",
                label: "EditorBridge Apply Patch",
                description: "Apply a literal replacement patch or unified diff after verifying the live editor buffer against the snapshot.",
                parameters: patchToolSchema(requiredSnapshot: true)
            ) { _, params, _, _, _ in
                let result = try await bridge.applyPatch(
                    snapshotID: stringArg(params, "snapshot_id", required: true) ?? "",
                    patch: patchArg(params)
                )
                return try jsonResult(result)
            },
            tool(
                name: "editor_save",
                label: "EditorBridge Save",
                description: "Save the active editor document.",
                parameters: objectSchema(properties: [
                    "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ])
            ) { _, params, _, _, _ in
                let result = try await bridge.save(adapterID: stringArg(params, "adapter_id"))
                return try jsonResult(result)
            },
            tool(
                name: "editor_undo",
                label: "EditorBridge Undo",
                description: "Invoke Undo in the active editor.",
                parameters: objectSchema(properties: [
                    "adapter_id": stringSchema("Optional adapter ID. If omitted, EditorBridge uses the frontmost supported app."),
                ])
            ) { _, params, _, _, _ in
                let result = try await bridge.undo(adapterID: stringArg(params, "adapter_id"))
                return try jsonResult(result)
            },
            tool(
                name: "editor_restore_snapshot",
                label: "EditorBridge Restore Snapshot",
                description: "Restore a previously captured snapshot.",
                parameters: objectSchema(
                    properties: [
                        "snapshot_id": stringSchema("Snapshot ID to restore."),
                    ],
                    required: ["snapshot_id"]
                )
            ) { _, params, _, _, _ in
                let result = try await bridge.restoreSnapshot(id: stringArg(params, "snapshot_id", required: true) ?? "")
                return try jsonResult(result)
            },
        ]
    }

    private static func tool(
        name: String,
        label: String,
        description: String,
        parameters: [String: AnyCodable],
        execute: @escaping CustomToolExecute
    ) -> CustomTool {
        // Small factory keeps the catalog visually uniform, which makes it
        // easier to compare this native surface against MCP concrete tools.
        CustomTool(
            name: name,
            label: label,
            description: description,
            parameters: parameters,
            execute: execute
        )
    }
}

private enum EditorBridgePiSwiftToolsError: Error, LocalizedError {
    case invalidArgument(String)

    var errorDescription: String? {
        switch self {
        case .invalidArgument(let message):
            return message
        }
    }
}

private func stringArg(_ params: [String: AnyCodable], _ key: String, required: Bool = false) throws -> String? {
    // PiSwift passes AnyCodable parameter values. Keep validation explicit here
    // so bad tool calls fail with useful, agent-readable errors.
    if let value = params[key]?.value as? String {
        return value
    }
    if params[key] != nil {
        throw EditorBridgePiSwiftToolsError.invalidArgument("expected string argument: \(key)")
    }
    if required {
        throw EditorBridgePiSwiftToolsError.invalidArgument("missing string argument: \(key)")
    }
    return nil
}

private func intArg(_ params: [String: AnyCodable], _ key: String) throws -> Int {
    if let value = params[key]?.value as? Int {
        return value
    }
    if let value = params[key]?.value as? String,
       let int = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)) {
        return int
    }
    throw EditorBridgePiSwiftToolsError.invalidArgument("missing integer argument: \(key)")
}

private func boolArg(_ params: [String: AnyCodable], _ key: String, default defaultValue: Bool) throws -> Bool {
    // Accept string booleans for parity with MCP, where some clients serialize
    // every argument value as text.
    guard let value = params[key]?.value else {
        return defaultValue
    }
    if let bool = value as? Bool {
        return bool
    }
    if let string = value as? String {
        switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "1", "yes", "on":
            return true
        case "false", "0", "no", "off":
            return false
        default:
            break
        }
    }
    throw EditorBridgePiSwiftToolsError.invalidArgument("expected boolean argument: \(key)")
}

private func textRange(_ params: [String: AnyCodable]) throws -> EditorTextRange {
    let location = try intArg(params, "location")
    let length = try intArg(params, "length")
    guard location >= 0, length >= 0 else {
        throw EditorBridgePiSwiftToolsError.invalidArgument("location and length must be non-negative")
    }
    return EditorTextRange(location: location, length: length)
}

private func patchArg(_ params: [String: AnyCodable]) throws -> EditorPatch {
    // Normalize both supported patch formats to EditorPatch so the shared bridge
    // service performs the same preview/apply safety checks for Pi and MCP.
    if let unifiedDiff = params["unified_diff"]?.value as? String ?? params["unifiedDiff"]?.value as? String {
        return try EditorPatchEngine.parseUnifiedDiff(unifiedDiff)
    }

    guard let patchObject = params["patch"]?.value as? [String: Any],
          let hunkObjects = patchObject["hunks"] as? [[String: Any]] else {
        throw EditorBridgePiSwiftToolsError.invalidArgument("missing patch.hunks or unified_diff")
    }

    let hunks = try hunkObjects.enumerated().map { index, object -> EditorPatchHunk in
        guard let find = object["find"] as? String else {
            throw EditorBridgePiSwiftToolsError.invalidArgument("patch hunk \(index + 1) missing find")
        }
        guard let replace = object["replace"] as? String else {
            throw EditorBridgePiSwiftToolsError.invalidArgument("patch hunk \(index + 1) missing replace")
        }
        let expected = try optionalIntArg(
            object,
            "expected_occurrences",
            alias: "expectedOccurrences",
            default: 1
        )
        return EditorPatchHunk(find: find, replace: replace, expectedOccurrences: expected)
    }
    return EditorPatch(hunks: hunks)
}

private func intArg(_ object: [String: Any], _ key: String) throws -> Int? {
    if let int = object[key] as? Int {
        return int
    }
    if let string = object[key] as? String,
       let int = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
        return int
    }
    if object[key] != nil {
        throw EditorBridgePiSwiftToolsError.invalidArgument("expected integer argument: \(key)")
    }
    return nil
}

private func optionalIntArg(_ object: [String: Any], _ key: String, alias: String? = nil, default defaultValue: Int) throws -> Int {
    if let value = try intArg(object, key) {
        return value
    }
    if let alias, let value = try intArg(object, alias) {
        return value
    }
    return defaultValue
}

private func textResult(_ text: String, details: [String: Any] = [:]) -> CustomToolResult {
    // Pi can display text content while still carrying structured details for
    // agents that inspect tool metadata.
    CustomToolResult(
        content: [.text(TextContent(text: text))],
        details: details.isEmpty ? nil : AnyCodable(details)
    )
}

private func jsonResult<T: Encodable>(_ value: T) throws -> CustomToolResult {
    // Use the same "pretty text plus structured details" pattern across native
    // tools so results are useful to both humans and agents.
    let json = try jsonObject(value)
    return CustomToolResult(
        content: [.text(TextContent(text: jsonText(json)))],
        details: AnyCodable(json)
    )
}

private func jsonObject<T: Encodable>(_ value: T) throws -> Any {
    let data = try JSONEncoder.editorBridgeTools.encode(value)
    return try JSONSerialization.jsonObject(with: data)
}

private func jsonText(_ value: Any) -> String {
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
        return String(describing: value)
    }
    return text
}

private func objectSchema(properties: [String: AnyCodable] = [:], required: [String] = []) -> [String: AnyCodable] {
    // Pi tool schemas are closed by default, matching the MCP validation style.
    [
        "type": AnyCodable("object"),
        "properties": AnyCodable(properties.mapValues(\.value)),
        "required": AnyCodable(required),
        "additionalProperties": AnyCodable(false),
    ]
}

private func stringSchema(_ description: String) -> AnyCodable {
    AnyCodable([
        "type": "string",
        "description": description,
    ])
}

private func integerSchema(_ description: String) -> AnyCodable {
    AnyCodable([
        "type": "integer",
        "description": description,
    ])
}

private func booleanSchema(_ description: String) -> AnyCodable {
    AnyCodable([
        "type": "boolean",
        "description": description,
    ])
}

private func patchToolSchema(requiredSnapshot: Bool) -> [String: AnyCodable] {
    // Keep the patch schema shared in spirit with MCPProtocol.swift. The two
    // surfaces do not share types, but they should advertise the same contract.
    var required: [String] = []
    if requiredSnapshot {
        required.append("snapshot_id")
    }
    return objectSchema(
        properties: [
            "snapshot_id": stringSchema("Snapshot ID captured from editor_snapshot."),
            "patch": AnyCodable([
                "type": "object",
                "properties": [
                    "hunks": [
                        "type": "array",
                        "description": "Ordered literal replacement hunks.",
                        "items": [
                            "type": "object",
                            "properties": [
                                "find": ["type": "string", "description": "Literal text to find."],
                                "replace": ["type": "string", "description": "Literal replacement text."],
                                "expected_occurrences": ["type": "integer", "description": "Expected number of matches before replacement. Defaults to 1."],
                            ],
                            "required": ["find", "replace"],
                            "additionalProperties": false,
                        ],
                    ],
                ],
                "required": ["hunks"],
                "additionalProperties": false,
            ]),
            "unified_diff": stringSchema("Unified diff text. Converted to a context-checked literal patch before applying."),
            "unifiedDiff": stringSchema("Camel-case alias for unified_diff."),
        ],
        required: required
    )
}

private extension JSONEncoder {
    static let editorBridgeTools: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
}
