# EditorBridge Specification

EditorBridge is a local macOS automation bridge for agent-driven editing in GUI editors such as MarkEdit, Textastic, TextEdit, and iA Writer.

It gives agents a stable contract for reading, selecting, patching, and saving editor buffers without each agent having to learn Accessibility, AppleScript, clipboard handling, app-specific autosave behavior, or Markdown editing policy.

## Goals

- Provide one Mac-native authority for editor automation permissions.
- Normalize app-specific editor capabilities into a common model.
- Support safe selection edits, whole-document edits, and patch workflows.
- Expose the same bridge to Pi, Codex, menu/sidebar UI, Shortcuts, and other MCP hosts.
- Keep editor operations deterministic: snapshot before mutation, verify after mutation, and fail closed on target ambiguity.
- Host reusable prompts and resources for editor workflows.
- Survive until Apple decides to Sherlock it by both doing proper desktop automation, releasing Apple Intelligence in the EU, or hell freezes over

## Non-Goals

- Replace the editor's own document model or file watcher.
- Become a full agent runtime in the first iteration.
- Hide destructive writes behind prompt templates.
- Depend on clipboard automation when a direct scripting or Accessibility route is available.

## Architecture

```text
Codex / Pi / Claude / other MCP hosts
        |
        | stdio MCP
        v
editorbridge-mcp
        |
        | local bridge API
        v
EditorBridge.app
        |
        | AX / AppleScript / NSWorkspace
        v
MarkEdit / Textastic / TextEdit / iA Writer
```

The implementation in this repository includes `EditorBridgeKit`, `EditorBridgeMCPKit`, `EditorBridgePiSwiftTools` (for the experimental PiSwift agent), `editorbridge-mcp`, and an initial `editorbridge-app` SwiftUI host. `EditorBridge.app` owns the UI-side bridge service, starts a local TCP MCP endpoint on launch, and shows the assigned endpoint in the status view and menu bar. A future packaged app can replace direct adapter calls from command-line clients with app-owned IPC once persistence and service management harden.

## Packages

- `EditorBridgeKit`: shared model, safety policy, adapter protocols, scriptable adapters, and bridge orchestration.
- `EditorBridgeMCPKit`: reusable newline-delimited JSON-RPC/MCP implementation split into an `MCPProtocolServer` core, an `MCPProtocolApplication` contract, and the EditorBridge-specific application layer for editor tools, resources, and prompts.
- `EditorBridgePiSwiftTools`: reusable PiSwift `CustomTool` factory exposing the same core bridge vocabulary natively.
- `editorbridge-mcp`: thin executable that hosts `EditorBridgeMCPKit` over stdio by default or local TCP with `--port`.
- `editorbridge-app`: SwiftUI menu/sidebar host that invokes `EditorBridgeKit`, prompts for Accessibility permission, and hosts a local TCP MCP endpoint backed by the same bridge service and snapshot store as the UI.

Build the local app bundle with:

```sh
scripts/editorbridge/build-app.sh
```

The script emits `.build/editorbridge/EditorBridge.app`.

Run the MCP server over stdio with:

```sh
.build/debug/editorbridge-mcp
```

Run a local TCP listener with:

```sh
.build/debug/editorbridge-mcp --port 0
```

Port `0` asks macOS to assign an ephemeral port and prints `Listening on 127.0.0.1:<port>`. Use `--host` to bind a different local interface.

`EditorBridge.app` starts the same TCP MCP server on launch with an ephemeral localhost port. The visible endpoint uses the form `tcp://127.0.0.1:<port>`. The status view and menu bar can stop and restart the listener.

Build the PiSwift custom tool bundle with:

```sh
scripts/editorbridge/build-piswift-tool-bundle.sh
```

The script emits `.build/editorbridge/EditorBridgePiSwiftTools.bundle`. Pass `--install` to copy it into `~/.pi/agent/tools`.

## Capability Model

Every editor adapter reports capabilities instead of relying on app-name assumptions.

```json
{
  "adapterID": "markedit",
  "appName": "MarkEdit",
  "bundleID": "app.cyan.markedit",
  "recommendedMode": "agentic",
  "canReadWholeBuffer": true,
  "canWriteWholeBuffer": true,
  "canReadSelection": true,
  "canWriteSelection": true,
  "canSetSelectionRange": true,
  "canReadFilePath": false,
  "canSave": true,
  "canUndo": true,
  "writeTouchesDiskImmediately": true,
  "requiresSnapshotBeforeWrite": true,
  "notes": ["AppleScript source writes save immediately."]
}
```

Recommended modes:

- `selection`: edits only explicitly selected text.
- `document`: can read and rewrite the current document safely.
- `surgical`: can select and edit exact ranges in the live buffer.
- `agentic`: can support multi-step patch workflows with snapshots and verification.

## Initial Adapter Matrix

| App | Adapter | Recommended Mode | Notes |
| --- | --- | --- | --- |
| MarkEdit | AppleScript `source` / `selection`, AX fallback | `agentic` | `source` writes hit disk immediately and `modified` stays false. Snapshot first. |
| TextEdit | AppleScript `path` / `text`, AX ranges | `surgical` | Generic text baseline. Confirm plain-text mode for Markdown. |
| Textastic | AX first | `surgical` when AX text areas are exposed | No useful AppleScript document collection. EditorBridge uses bounded AX traversal and fails closed if an accessible editor text area is not visible yet. |
| iA Writer | AppleScript `text`, AX ranges | `surgical` | Path unavailable via scripting; scripted writes may autosave after a delay. |

## Core Operations

Adapters should support as many of these operations as their capabilities allow:

- `discover`: list supported adapters and known capabilities.
- `probe`: list supported adapters with installed/running/frontmost state and an automation score.
- `activeDocument`: identify the active supported editor/document when possible.
- `read`: read the current live buffer.
- `readSelection`: read selected text.
- `snapshot`: capture current buffer, selection metadata, and adapter identity.
- `previewPatch`: validate and preview a patch against a snapshot.
- `applyPatch`: apply a patch only if the expected snapshot/context still matches.
- `replaceSelection`: replace the selected text.
- `selectRange`: select a character range.
- `save`: invoke save where supported.
- `undo`: invoke undo where supported.
- `restoreSnapshot`: restore the exact snapshotted buffer.

## Safety Rules

1. Mutating operations require an explicit adapter target or unambiguous active editor.
2. Whole-buffer writes require a fresh snapshot unless a caller explicitly opts out.
3. App adapters declare whether writes can hit disk immediately.
4. Patch application must verify current buffer or snapshot identity before writing.
5. Selection operations must verify post-selection text when the app supports reading selected text.
6. File path absence is not an error, but callers must not infer disk identity from window title alone.
7. Clipboard fallback must preserve and restore clipboard contents.
8. Modal dialogs, missing focus, and unsupported capabilities must fail closed.

## Observability

`EditorBridgeService` keeps a bounded in-memory list of recent operation events. Events include operation name, adapter ID, document metadata, snapshot ID, verification status, and short messages, but never document text.

The app shows the five newest events in the status view. MCP and PiSwift clients can call `editor_list_events` or read `editorbridge://events`.

## MCP Surface

`EditorBridgeMCPKit` follows the local `umcp.py` contract where practical:

- `initialize` advertises MCP protocol `2025-03-26`.
- Capabilities include `tools.listChanged`, `prompts.get`, `prompts.listChanged`, `resources.subscribe`, and `resources.listChanged`.
- Tool and prompt arguments are checked against their JSON schemas; unknown arguments fail with `-32602`.
- Stringified boolean and integer arguments are coerced for clients that serialize all tool arguments as strings.
- Unknown tools and prompts use JSON-RPC method-not-found error `-32601`; unknown resources use MCP resource-not-found error `-32002` with the URI in error data.
- `resources/subscribe` and `resources/unsubscribe` are accepted over stdio and TCP. Subscribed clients receive `notifications/resources/updated` for affected EditorBridge resources after bridge operations.
- Prompt definitions include umcp-style `inputSchema` and `categories`, while retaining MCP `arguments` arrays for compatibility.

EditorBridge implements stdio and local TCP transports. It does not yet implement umcp's SSE transport or dynamic introspection-based registration.

The MCP implementation is intentionally split along umcp-style boundaries:

- `MCPProtocolCore.swift`: JSON-RPC decoding/encoding, request dispatch, standard MCP method handling, schema validation, error mapping, subscriptions, resource update notifications, and stdio/TCP transports.
- `MCPProtocol.swift`: JSON value wrappers, request/response/error models, argument coercion, schema helpers, and content helpers.
- `EditorBridgeMCPApplication.swift`: EditorBridge tool/resource/prompt catalog plus concrete handlers backed by `EditorBridgeService`.
- `EditorBridgeMCPServer.swift`: compatibility wrapper used by the CLI and app, preserving the existing public API while delegating protocol behavior to the core.

### Tools

EditorBridge uses progressive tool discovery by default so MCP hosts do not have to ingest every editor operation schema up front. `tools/list` normally advertises only three discovery/proxy tools:

- `editor_tool_search`: search concrete editor tools by task, name, or category and receive compact summaries.
- `editor_tool_describe`: return the full schema, safety hints, and categories for one concrete editor tool.
- `editor_tool_call`: invoke a discovered concrete editor tool with JSON arguments.

The concrete tools below are callable through `editor_tool_call` when enabled. Set `EDITORBRIDGE_DIRECT_TOOLS` to a comma-separated subset, or `*`, to also promote selected concrete tools into `tools/list` for clients that need direct registration. Set `EDITORBRIDGE_ENABLED_TOOLS` to constrain which concrete tools can be discovered or called.

- `editor_discover`: list known adapters and capabilities.
- `editor_probe`: rank supported editor adapters by installed/running state and automatable capability.
- `editor_list_events`: list recent EditorBridge operation events.
- `editor_check_permissions`: report Accessibility trust and related host permission status.
- `editor_request_accessibility`: ask macOS to show the Accessibility permission prompt for the hosting process.
- `editor_open_accessibility_settings`: open macOS Accessibility privacy settings.
- `editor_active_document`: return the active document summary when available.
- `editor_read`: read a whole buffer.
- `editor_read_selection`: read selected text.
- `editor_snapshot`: create a snapshot.
- `editor_preview_patch`: validate and preview either a literal replacement patch or unified diff against a snapshot.
- `editor_replace_selection`: replace selected text.
- `editor_select_range`: select a UTF-16 character range.
- `editor_apply_text`: replace the whole buffer, requiring `snapshot_id` by default.
- `editor_apply_patch`: apply either a literal replacement patch or unified diff after verifying that the live buffer still matches the snapshot.
- `editor_save`: save the active document.
- `editor_undo`: invoke Undo in the active editor.
- `editor_restore_snapshot`: restore a previous snapshot.

Future tools:
- richer menu-command discovery

### Resources

- `editorbridge://capabilities`: supported adapters and capabilities.
- `editorbridge://probes`: installed/running/frontmost state and automation scores for supported adapters.
- `editorbridge://events`: recent bridge operation events.
- `editorbridge://permissions`: Accessibility trust and related host permission status.
- `editorbridge://active/document`: current active document summary.
- `editorbridge://active/selection`: selected text.
- `editorbridge://safety-policy`: mutation policy.
- `editorbridge://skills`: hosted workflow descriptions.
- `editorbridge://snapshots/{id}`: snapshot metadata and content.

### Prompts

Prompts are reusable workflow templates above raw tools:

- `rewrite_selection`
- `review_markdown`
- `propose_document_patch`

Prompt templates should include active capability metadata and required safety steps, not silently mutate documents.

## EditorBridge-Hosted Skills

EditorBridge may host skills as portable workflow documents. These skills should describe what to do and which tools to use, while the tools enforce safety.

Project skills are included under `.pi/skills` so PiSwift can discover them from this repository:

- `editorbridge-safe-selection-rewrite`: selection-only rewrite workflow.
- `editorbridge-document-patch`: snapshot, preview, patch, verify, and restore workflow.
- `editorbridge-editor-safety`: editor-specific automation mode and safety guidance.

The MCP `editorbridge://skills` resource exposes a compact hosted-skill summary for non-PiSwift clients.

## PiSwift Native Tools

`EditorBridgePiSwiftTools.makeTools()` returns PiSwift `CustomTool` definitions backed by `EditorBridgeService`. `EditorBridgePiSwiftToolPlugin` is the loadable bundle principal class; its `register(_:)` implementation calls `api.register(EditorBridgePiSwiftTools.makeTools())`.

Tool names mirror the MCP surface:

- `editor_discover`
- `editor_probe`
- `editor_list_events`
- `editor_check_permissions`
- `editor_request_accessibility`
- `editor_open_accessibility_settings`
- `editor_read`
- `editor_read_selection`
- `editor_snapshot`
- `editor_replace_selection`
- `editor_select_range`
- `editor_apply_text`
- `editor_preview_patch`
- `editor_apply_patch`
- `editor_save`
- `editor_undo`
- `editor_restore_snapshot`

The native tools can be used through built-in registration or the packaged `EditorBridgePiSwiftTools.bundle`.

## Live Validation Notes

The scratch-file smoke flow has been validated for MarkEdit, Textastic, TextEdit, and iA Writer with `editor_read`, `editor_snapshot`, `editor_apply_patch`, `editor_restore_snapshot`, and post-restore disk checks.

Textastic required bounded AX traversal because it can transiently report application/menu structures before the editor text area is reachable. The adapter now avoids recursive `AXApplication`/menu traversal, applies short AX messaging timeouts, and returns `focused AX text area unavailable` instead of hanging when the editor surface is not exposed.

## Implementation Milestones

1. Add compileable `EditorBridgeKit` model and scriptable adapters.
2. Add `EditorBridgeMCPKit` and `editorbridge-mcp` with discovery, read, selection, snapshot, patch, save, undo, restore, resources, and prompts.
3. Add tests for capability models, snapshot store, patch parsing, restore behavior, and MCP/umcp registration.
4. Package and sign `editorbridge-app` as `EditorBridge.app`, then route editor automation through the app-owned bridge service.
5. Add AX adapter for Textastic and range selection.
6. Add broader unified-diff coverage for rename/new-file/delete-file cases if those become useful.
7. Add SwiftUI sidebar/menu UI.
8. Add host-side skills that prefer the native PiSwift tools when available and fall back to `editorbridge-mcp` otherwise.
