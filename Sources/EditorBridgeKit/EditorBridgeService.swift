import Foundation

// In-memory snapshot store. Snapshots are intentionally process-local for now:
// they are safety tokens for a live editing session, not durable document
// history. Persisting them later would require path identity and privacy rules.
public actor EditorSnapshotStore {
    private var snapshots: [String: EditorSnapshot] = [:]

    public init() {}

    public func put(_ snapshot: EditorSnapshot) {
        snapshots[snapshot.id] = snapshot
    }

    public func get(_ id: String) -> EditorSnapshot? {
        snapshots[id]
    }

    public func list() -> [EditorSnapshot] {
        snapshots.values.sorted { $0.createdAt > $1.createdAt }
    }
}

public actor EditorBridgeService {
    // Two indexes support the two targeting modes:
    // - explicit adapter_id from agents/UI
    // - frontmost bundle identifier when the caller wants "active editor"
    private let adaptersByID: [String: any EditorAdapter]
    private let adaptersByBundleID: [String: any EditorAdapter]
    private let runner: AppleScriptRunner
    private let snapshots: EditorSnapshotStore
    private let events: EditorBridgeEventStore

    public init(
        adapters: [any EditorAdapter] = BuiltInEditorAdapters.makeAll(),
        runner: AppleScriptRunner = AppleScriptRunner(),
        snapshots: EditorSnapshotStore = EditorSnapshotStore(),
        events: EditorBridgeEventStore = EditorBridgeEventStore()
    ) {
        self.adaptersByID = Dictionary(uniqueKeysWithValues: adapters.map { ($0.capabilities.adapterID, $0) })
        self.adaptersByBundleID = Dictionary(uniqueKeysWithValues: adapters.map { ($0.capabilities.bundleID, $0) })
        self.runner = runner
        self.snapshots = snapshots
        self.events = events
    }

    public func discover() -> [EditorCapabilities] {
        // Discovery is pure metadata and never touches running applications.
        // That makes it safe for menus, MCP startup, and permission-light probes.
        adaptersByID.values
            .map(\.capabilities)
            .sorted { $0.adapterID < $1.adapterID }
    }

    public func probeAdapters() -> [EditorAdapterProbe] {
        // Probe adds host state such as installed/running/frontmost and a rough
        // automation score, but still does not read document contents.
        EditorBridgeProbe.probe(discover())
    }

    public func activeDocument() async throws -> EditorDocument {
        // activeDocument is effectively read(nil) with a more explicit event
        // type for diagnostics.
        let adapter = try await resolveAdapter(nil)
        let document = try await adapter.readDocument()
        await record(.activeDocument, document: document)
        return document
    }

    public func read(adapterID: String? = nil) async throws -> EditorDocument {
        let adapter = try await resolveAdapter(adapterID)
        let document = try await adapter.readDocument()
        await record(.read, document: document)
        return document
    }

    public func readSelection(adapterID: String? = nil) async throws -> String {
        let adapter = try await resolveAdapter(adapterID)
        let selection = try await adapter.readSelection()
        await record(.readSelection, adapterID: adapter.capabilities.adapterID, message: "\(selection.count) characters")
        return selection
    }

    public func snapshot(adapterID: String? = nil) async throws -> EditorSnapshot {
        // Snapshots capture the exact text that later whole-buffer mutations
        // must match. They are the central guardrail against writing over a
        // document that changed after the agent reasoned about it.
        let document = try await read(adapterID: adapterID)
        let snapshot = EditorSnapshot(document: document)
        await snapshots.put(snapshot)
        await record(.snapshot, document: document, snapshotID: snapshot.id)
        return snapshot
    }

    public func snapshot(id: String) async -> EditorSnapshot? {
        await snapshots.get(id)
    }

    public func listSnapshots() async -> [EditorSnapshot] {
        await snapshots.list()
    }

    public func listEvents() async -> [EditorBridgeEvent] {
        await events.list()
    }

    public func replaceSelection(adapterID: String? = nil, text: String) async throws -> EditorMutationResult {
        let adapter = try await resolveAdapter(adapterID)
        let result = try await adapter.replaceSelection(with: text)
        await record(.replaceSelection, result: result)
        return result
    }

    public func selectRange(adapterID: String? = nil, range: EditorTextRange) async throws -> EditorMutationResult {
        let adapter = try await resolveAdapter(adapterID)
        let result = try await adapter.selectRange(range)
        await record(.selectRange, result: result, message: "\(range.location), \(range.length)")
        return result
    }

    public func applyWholeText(adapterID: String? = nil, text: String, snapshotID: String?) async throws -> EditorMutationResult {
        let adapter = try await resolveAdapter(adapterID)
        let snapshot: EditorSnapshot?
        if let snapshotID {
            // Resolve the snapshot in the service before calling the adapter so
            // each adapter can do app-specific verification with the same token.
            snapshot = await snapshots.get(snapshotID)
            if snapshot == nil {
                throw EditorBridgeError.missingSnapshot
            }
        } else {
            snapshot = nil
        }
        let result = try await adapter.applyWholeText(text, snapshot: snapshot)
        await record(.applyText, result: result)
        return result
    }

    public func previewPatch(snapshotID: String, patch: EditorPatch) async throws -> EditorPatchPreview {
        // Preview never touches the live editor. It gives an agent a deterministic
        // before/after view using the immutable snapshot text.
        guard let snapshot = await snapshots.get(snapshotID) else {
            throw EditorBridgeError.missingSnapshot
        }
        let patchedText = try EditorPatchEngine.apply(patch, to: snapshot.document.text)
        let preview = EditorPatchPreview(
            snapshotID: snapshot.id,
            originalText: snapshot.document.text,
            patchedText: patchedText,
            hunkCount: patch.hunks.count
        )
        await record(.previewPatch, document: snapshot.document, snapshotID: snapshot.id, message: "\(patch.hunks.count) hunks")
        return preview
    }

    public func applyPatch(snapshotID: String, patch: EditorPatch) async throws -> EditorMutationResult {
        guard let snapshot = await snapshots.get(snapshotID) else {
            throw EditorBridgeError.missingSnapshot
        }

        // Re-read the live document and compare it to the snapshot before
        // applying a generated patch. This catches user edits, autosave races,
        // or focus drift before any mutation is attempted.
        let adapter = try await resolveAdapter(snapshot.document.adapterID)
        let current = try await adapter.readDocument()
        guard current.text == snapshot.document.text else {
            throw EditorBridgeError.staleSnapshot(expected: snapshot.id, actual: current.name ?? current.adapterID)
        }

        let preview = try await previewPatch(snapshotID: snapshotID, patch: patch)
        let result = try await adapter.applyWholeText(preview.patchedText, snapshot: snapshot)
        await record(.applyPatch, result: result, message: "\(patch.hunks.count) hunks")
        return result
    }

    public func save(adapterID: String? = nil) async throws -> EditorCommandResult {
        let adapter = try await resolveAdapter(adapterID)
        let result = try await adapter.save()
        await record(.save, result: result)
        return result
    }

    public func undo(adapterID: String? = nil) async throws -> EditorCommandResult {
        let adapter = try await resolveAdapter(adapterID)
        let result = try await adapter.undo()
        await record(.undo, result: result)
        return result
    }

    public func restoreSnapshot(id: String) async throws -> EditorMutationResult {
        // Restore uses the adapter saved in the snapshot rather than the current
        // frontmost app. That avoids restoring text into whichever editor happens
        // to be active when the user asks for recovery.
        guard let snapshot = await snapshots.get(id) else {
            throw EditorBridgeError.missingSnapshot
        }
        let adapter = try await resolveAdapter(snapshot.document.adapterID)
        let result = try await adapter.restoreSnapshot(snapshot)
        await record(.restoreSnapshot, result: result)
        return result
    }

    private func record(
        _ operation: EditorBridgeEventOperation,
        document: EditorDocument,
        snapshotID: String? = nil,
        message: String? = nil
    ) async {
        await events.append(EditorBridgeEvent(
            operation: operation,
            adapterID: document.adapterID,
            documentName: document.name,
            path: document.path,
            snapshotID: snapshotID,
            message: message
        ))
    }

    private func record(
        _ operation: EditorBridgeEventOperation,
        adapterID: String,
        message: String? = nil
    ) async {
        await events.append(EditorBridgeEvent(
            operation: operation,
            adapterID: adapterID,
            message: message
        ))
    }

    private func record(
        _ operation: EditorBridgeEventOperation,
        result: EditorMutationResult,
        message: String? = nil
    ) async {
        await events.append(EditorBridgeEvent(
            operation: operation,
            adapterID: result.adapterID,
            documentName: result.documentName,
            path: result.path,
            snapshotID: result.snapshotID,
            verified: result.verified,
            message: message ?? result.warning
        ))
    }

    private func record(
        _ operation: EditorBridgeEventOperation,
        result: EditorCommandResult,
        message: String? = nil
    ) async {
        await events.append(EditorBridgeEvent(
            operation: operation,
            adapterID: result.adapterID,
            documentName: result.documentName,
            path: result.path,
            verified: result.verified,
            message: message ?? result.warning
        ))
    }

    private func resolveAdapter(_ adapterID: String?) async throws -> any EditorAdapter {
        // Explicit targeting wins. If no adapter is supplied, fall back to the
        // frontmost supported app, but fail closed when it is unsupported or
        // cannot be identified.
        if let adapterID {
            guard let adapter = adaptersByID[adapterID] else {
                throw EditorBridgeError.unsupportedAdapter(adapterID)
            }
            return adapter
        }

        let bundleID = try await frontmostBundleID()
        guard let adapter = adaptersByBundleID[bundleID] else {
            throw EditorBridgeError.activeEditorUnavailable
        }
        return adapter
    }

    private func frontmostBundleID() async throws -> String {
        // System Events is used only for target resolution here. Individual
        // adapters may use AppleScript or Accessibility for actual editing.
        let script = """
        tell application "System Events"
            return bundle identifier of first application process whose frontmost is true
        end tell
        """
        let output = try await runner.run(script)
        guard !output.isEmpty else {
            throw EditorBridgeError.activeEditorUnavailable
        }
        return output
    }
}
