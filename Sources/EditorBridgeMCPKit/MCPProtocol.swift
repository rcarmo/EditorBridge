import EditorBridgeKit
import Foundation

// MCP payloads are mostly "JSON-ish" dictionaries whose exact shape depends on
// the method, tool, or resource being returned. Swift's Codable model wants
// concrete types, so this wrapper preserves arbitrary JSON values while still
// letting the JSON-RPC envelope use JSONEncoder/JSONDecoder.
struct AnyCodable: Codable, @unchecked Sendable {
    var value: Any

    init(_ value: Any) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            value = bool
        } else if let int = try? container.decode(Int.self) {
            value = int
        } else if let double = try? container.decode(Double.self) {
            value = double
        } else if let string = try? container.decode(String.self) {
            value = string
        } else if let array = try? container.decode([AnyCodable].self) {
            value = array.map(\.value)
        } else if let object = try? container.decode([String: AnyCodable].self) {
            value = object.mapValues(\.value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull:
            try container.encodeNil()
        case let bool as Bool:
            try container.encode(bool)
        case let int as Int:
            try container.encode(int)
        case let double as Double:
            try container.encode(double)
        case let string as String:
            try container.encode(string)
        case let array as [Any]:
            try container.encode(array.map { AnyCodable($0) })
        case let object as [String: Any]:
            try container.encode(object.mapValues { AnyCodable($0) })
        default:
            try container.encode(String(describing: value))
        }
    }
}

struct JSONRPCRequest: Codable, Sendable {
    var jsonrpc: String?
    var id: AnyCodable?
    var method: String
    var params: AnyCodable?
}

struct JSONRPCResponse: Codable, Sendable {
    var jsonrpc: String = "2.0"
    var id: AnyCodable?
    var result: AnyCodable?
    var error: JSONRPCError?
}

struct JSONRPCError: Codable, Sendable {
    var code: Int
    var message: String
    var data: AnyCodable?
}

// Keep protocol-level failures typed until the final JSON-RPC mapping step.
// The transport decides which JSON-RPC error code to use; callers get specific
// domain errors while the wire format stays compatible with MCP clients.
enum MCPProtocolError: Error, LocalizedError {
    case invalidRequest(String)
    case invalidParams(String)
    case unknownMethod(String)
    case unknownTool(String)
    case unknownResource(String)
    case unknownPrompt(String)

    var errorDescription: String? {
        switch self {
        case .invalidRequest(let message):
            return "Invalid request: \(message)"
        case .invalidParams(let message):
            return "Invalid parameters: \(message)"
        case .unknownMethod(let method):
            return "Unknown method: \(method)"
        case .unknownTool(let tool):
            return "Unknown tool: \(tool)"
        case .unknownResource(let uri):
            return "Unknown resource: \(uri)"
        case .unknownPrompt(let prompt):
            return "Unknown prompt: \(prompt)"
        }
    }
}

enum MCPJSON {
    // Sorted keys make tests and smoke output deterministic, which matters
    // because MCP clients often cache tool metadata verbatim.
    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    static let decoder = JSONDecoder()
}

func jsonObject<T: Encodable>(_ value: T) throws -> Any {
    // Bridge strongly typed EditorBridge models back into Foundation JSON so
    // the rest of the MCP code can return plain dictionaries and arrays.
    let data = try MCPJSON.encoder.encode(value)
    return try JSONSerialization.jsonObject(with: data)
}

func jsonText(_ value: Any) -> String {
    // Tool and resource content blocks carry text, so JSON values are rendered
    // as stable, pretty-printed JSON rather than leaking Swift descriptions.
    guard JSONSerialization.isValidJSONObject(value),
          let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
        return String(describing: value)
    }
    return text
}

func objectParams(_ params: AnyCodable?) throws -> [String: Any] {
    // MCP request params are always object-shaped for methods used here. An
    // empty object is the friendliest interpretation of omitted params.
    guard let params else { return [:] }
    guard let dict = params.value as? [String: Any] else {
        throw MCPProtocolError.invalidParams("expected object")
    }
    return dict
}

func validateNoUnknownArguments(_ args: [String: Any], schema: [String: Any]) throws {
    // The validator intentionally handles only the shallow object contract we
    // publish for tools/prompts. Deep validation is left to concrete argument
    // parsers such as patchArg, keeping the core small and predictable.
    guard let properties = schema["properties"] as? [String: Any] else {
        guard args.isEmpty else {
            throw MCPProtocolError.invalidParams("Unrecognized parameter(s): \(args.keys.sorted().joined(separator: ", "))")
        }
        return
    }
    let allowed = Set(properties.keys)
    let unknown = args.keys.filter { !allowed.contains($0) }.sorted()
    if !unknown.isEmpty {
        throw MCPProtocolError.invalidParams("Unrecognized parameter(s): \(unknown.joined(separator: ", "))")
    }
}

func validateRequiredArguments(_ args: [String: Any], schema: [String: Any]) throws {
    // Required keys are enforced centrally so both direct tools and proxy tools
    // get the same MCP-ish invalid-params behavior.
    let required = schema["required"] as? [String] ?? []
    let missing = required.filter { args[$0] == nil }
    if !missing.isEmpty {
        throw MCPProtocolError.invalidParams("Missing required parameter(s): \(missing.joined(separator: ", "))")
    }
}

func stringArg(_ args: [String: Any], _ key: String, required: Bool = false) throws -> String? {
    if let value = args[key] as? String {
        return value
    }
    if args[key] != nil {
        throw MCPProtocolError.invalidParams("expected string argument: \(key)")
    }
    if required {
        throw MCPProtocolError.invalidParams("missing string argument: \(key)")
    }
    return nil
}

func boolArg(_ args: [String: Any], _ key: String, default defaultValue: Bool) throws -> Bool {
    // Some clients stringify form values before sending MCP arguments. Accepting
    // the common boolean spellings makes the bridge more tolerant without
    // weakening the schema advertised to stricter clients.
    guard let value = args[key] else {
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
    throw MCPProtocolError.invalidParams("expected boolean argument: \(key)")
}

func patchArg(_ args: [String: Any], _ key: String = "patch") throws -> EditorPatch {
    // Agent-authored edits usually arrive as either a literal replacement patch
    // or a small unified diff. Both are normalized into EditorPatch so the
    // safety checks in EditorBridgeService can stay format-agnostic.
    if let unifiedDiff = args["unified_diff"] as? String ?? args["unifiedDiff"] as? String {
        do {
            return try EditorPatchEngine.parseUnifiedDiff(unifiedDiff)
        } catch {
            throw MCPProtocolError.invalidParams(error.localizedDescription)
        }
    }

    guard let patchObject = args[key] as? [String: Any],
          let hunkObjects = patchObject["hunks"] as? [[String: Any]] else {
        throw MCPProtocolError.invalidParams("missing patch.hunks or unified_diff")
    }

    let hunks = try hunkObjects.enumerated().map { index, object -> EditorPatchHunk in
        guard let find = object["find"] as? String else {
            throw MCPProtocolError.invalidParams("patch hunk \(index + 1) missing find")
        }
        guard let replace = object["replace"] as? String else {
            throw MCPProtocolError.invalidParams("patch hunk \(index + 1) missing replace")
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

func textRangeArg(_ args: [String: Any]) throws -> EditorTextRange {
    let location = try intArg(args, "location", required: true) ?? 0
    let length = try intArg(args, "length", required: true) ?? 0
    guard location >= 0, length >= 0 else {
        throw MCPProtocolError.invalidParams("location and length must be non-negative")
    }
    return EditorTextRange(location: location, length: length)
}

func intArg(_ args: [String: Any], _ key: String, required: Bool = false) throws -> Int? {
    // Mirror boolArg's string tolerance for MCP clients that serialize every
    // tool argument as text.
    if let int = args[key] as? Int {
        return int
    }
    if let string = args[key] as? String,
       let int = Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
        return int
    }
    if args[key] != nil {
        throw MCPProtocolError.invalidParams("expected integer argument: \(key)")
    }
    if required {
        throw MCPProtocolError.invalidParams("missing integer argument: \(key)")
    }
    return nil
}

func optionalIntArg(_ args: [String: Any], _ key: String, alias: String? = nil, default defaultValue: Int) throws -> Int {
    if let value = try intArg(args, key) {
        return value
    }
    if let alias, let value = try intArg(args, alias) {
        return value
    }
    return defaultValue
}

func textToolResult(_ text: String, isError: Bool = false) -> [String: Any] {
    // Return the standard MCP content block shape. Keeping this centralized
    // avoids subtle differences between text, JSON, and error-ish responses.
    [
        "content": [
            [
                "type": "text",
                "text": text,
            ],
        ],
        "isError": isError,
    ]
}

func jsonToolResult(_ value: Any, isError: Bool = false) -> [String: Any] {
    textToolResult(jsonText(value), isError: isError)
}

func stringSchema(description: String) -> [String: Any] {
    [
        "type": "string",
        "description": description,
    ]
}

func booleanSchema(description: String) -> [String: Any] {
    [
        "type": "boolean",
        "description": description,
    ]
}

func objectSchema(properties: [String: Any], required: [String] = []) -> [String: Any] {
    // Default schemas are closed. Progressive proxy calls explicitly opt into
    // nested additionalProperties for their concrete tool argument bag.
    [
        "type": "object",
        "properties": properties,
        "required": required,
        "additionalProperties": false,
    ]
}

func patchSchema() -> [String: Any] {
    objectSchema(
        properties: [
            "hunks": [
                "type": "array",
                "description": "Ordered literal replacement hunks.",
                "items": objectSchema(
                    properties: [
                        "find": stringSchema(description: "Literal text to find."),
                        "replace": stringSchema(description: "Literal replacement text."),
                        "expected_occurrences": [
                            "type": "integer",
                            "description": "Expected number of matches before replacement. Defaults to 1.",
                        ],
                    ],
                    required: ["find", "replace"]
                ),
            ],
        ],
        required: ["hunks"]
    )
}

func patchInputProperties() -> [String: Any] {
    [
        "patch": patchSchema(),
        "unified_diff": stringSchema(description: "Unified diff text. Converted to a context-checked literal patch before applying."),
        "unifiedDiff": stringSchema(description: "Camel-case alias for unified_diff."),
    ]
}

func readOnlyAnnotations() -> [String: Any] {
    [
        "readOnlyHint": true,
        "destructiveHint": false,
        "openWorldHint": false,
    ]
}

func destructiveAnnotations() -> [String: Any] {
    [
        "readOnlyHint": false,
        "destructiveHint": true,
        "openWorldHint": false,
    ]
}
