import Foundation

// Adapter for editors with a useful AppleScript document model. MarkEdit,
// iA Writer, and TextEdit expose different property names, so the adapter is
// configured with the text/selection properties instead of hard-coding one app.
public struct ScriptableEditorAdapter: EditorAdapter {
    // AppleScript returns a single string, so multi-field reads use a sentinel
    // separator that is unlikely to appear in normal document metadata. The
    // document text may contain the separator, so readDocument rejoins the tail.
    private static let fieldSeparator = "\n<<<EDITORBRIDGE-FIELD>>>\n"

    public let capabilities: EditorCapabilities
    private let textProperty: String
    private let selectionProperty: String?
    private let runner: AppleScriptRunner
    private var applicationNameLiteral: String {
        appleScriptStringLiteral(capabilities.appName)
    }

    public init(
        capabilities: EditorCapabilities,
        textProperty: String,
        selectionProperty: String? = nil,
        runner: AppleScriptRunner = AppleScriptRunner()
    ) {
        self.capabilities = capabilities
        self.textProperty = textProperty
        self.selectionProperty = selectionProperty
        self.runner = runner
    }

    public func readDocument() async throws -> EditorDocument {
        // Read name, path, and text in one AppleScript round trip. Some editors
        // do not expose a path; that is recorded as nil rather than guessed from
        // a window title.
        let script = """
        tell application \(applicationNameLiteral)
            set fieldSeparator to "\(Self.fieldSeparator)"
            set docName to ""
            set docPath to ""
            set docText to ""
            try
                set docName to name of front document
            end try
            try
                set docPath to path of front document as string
            end try
            set docText to \(textProperty) of front document
            return docName & fieldSeparator & docPath & fieldSeparator & docText
        end tell
        """

        let output = try await runner.run(script)
        let parts = output.components(separatedBy: Self.fieldSeparator)
        guard parts.count >= 3 else {
            throw EditorBridgeError.malformedScriptOutput(output)
        }

        let name = parts[0].isEmpty ? nil : parts[0]
        let path = parts[1].isEmpty ? nil : parts[1]
        let text = parts.dropFirst(2).joined(separator: Self.fieldSeparator)

        return EditorDocument(
            adapterID: capabilities.adapterID,
            appName: capabilities.appName,
            bundleID: capabilities.bundleID,
            name: name,
            path: path,
            text: text
        )
    }

    public func readSelection() async throws -> String {
        // Selection support is app-dependent. For iA Writer/TextEdit this adapter
        // deliberately reports unsupported rather than falling back to clipboard
        // tricks that could disturb user state.
        guard let selectionProperty else {
            throw EditorBridgeError.unsupportedOperation("readSelection")
        }

        let script = """
        tell application \(applicationNameLiteral)
            return \(selectionProperty) of front document
        end tell
        """
        return try await runner.run(script)
    }

    public func replaceSelection(with text: String) async throws -> EditorMutationResult {
        // MarkEdit exposes a writable selection property, which gives us a true
        // selection-only edit path. The result is considered verified because
        // AppleScript accepts the assignment or throws.
        guard let selectionProperty else {
            throw EditorBridgeError.unsupportedOperation("replaceSelection")
        }

        let script = """
        tell application \(applicationNameLiteral)
            set \(selectionProperty) of front document to \(appleScriptStringLiteral(text))
            set docName to ""
            set docPath to ""
            try
                set docName to name of front document
            end try
            try
                set docPath to path of front document as string
            end try
            return docName & "\(Self.fieldSeparator)" & docPath
        end tell
        """

        let output = try await runner.run(script)
        let parts = output.components(separatedBy: Self.fieldSeparator)
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: parts.first?.isEmpty == false ? parts[0] : nil,
            path: parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil,
            snapshotID: nil,
            verified: true,
            warning: capabilities.writeTouchesDiskImmediately ? "This editor may write mutations to disk immediately." : nil
        )
    }

    public func selectRange(_ range: EditorTextRange) async throws -> EditorMutationResult {
        // Scriptable editors in this adapter do not share a reliable range
        // selection API. AXTextEditorAdapter covers editors where range selection
        // is available through Accessibility.
        throw EditorBridgeError.unsupportedOperation("selectRange")
    }

    public func applyWholeText(_ text: String, snapshot: EditorSnapshot?) async throws -> EditorMutationResult {
        // Whole-buffer writes are guarded locally because AppleScript assignment
        // can be immediate and, for MarkEdit/iA Writer, may quickly touch disk.
        let before = try await readDocument()
        if capabilities.requiresSnapshotBeforeWrite {
            guard let snapshot else {
                throw EditorBridgeError.missingSnapshot
            }
            guard snapshot.document.text == before.text else {
                throw EditorBridgeError.staleSnapshot(expected: snapshot.id, actual: before.name ?? before.adapterID)
            }
        }

        let script = """
        tell application \(applicationNameLiteral)
            set \(textProperty) of front document to \(appleScriptStringLiteral(text))
        end tell
        """
        _ = try await runner.run(script)

        // Re-read after mutation so callers get verification based on the live
        // editor buffer, not merely on AppleScript command success.
        let after = try await readDocument()
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            snapshotID: snapshot?.id,
            verified: after.text == text,
            warning: capabilities.writeTouchesDiskImmediately ? "This editor may write mutations to disk immediately." : nil
        )
    }

    public func restoreSnapshot(_ snapshot: EditorSnapshot) async throws -> EditorMutationResult {
        // Restore is intentionally direct: a stale live buffer is exactly the
        // case restore is meant to recover from, so it does not require matching
        // current text before writing the snapshot text back.
        let text = snapshot.document.text
        let script = """
        tell application \(applicationNameLiteral)
            set \(textProperty) of front document to \(appleScriptStringLiteral(text))
        end tell
        """
        _ = try await runner.run(script)

        let after = try await readDocument()
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            snapshotID: snapshot.id,
            verified: after.text == text,
            warning: capabilities.writeTouchesDiskImmediately ? "This editor may write mutations to disk immediately." : nil
        )
    }

    public func save() async throws -> EditorCommandResult {
        // Use the app's native Save command when advertised by capabilities.
        // Verification here means the command completed and the document remains
        // readable afterward; not every editor exposes a dirty flag.
        guard capabilities.canSave else {
            throw EditorBridgeError.unsupportedOperation("save")
        }

        let script = """
        tell application \(applicationNameLiteral)
            save front document
        end tell
        """
        _ = try await runner.run(script)
        let after = try await readDocument()
        return EditorCommandResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            command: "save",
            verified: true,
            warning: nil
        )
    }

    public func undo() async throws -> EditorCommandResult {
        // AppleScript dictionaries do not consistently expose undo, so this path
        // activates the app and clicks the first Edit menu item whose name begins
        // with "Undo". A before/after read gives best-effort verification.
        guard capabilities.canUndo else {
            throw EditorBridgeError.unsupportedOperation("undo")
        }

        let before = try await readDocument()
        let script = """
        tell application \(applicationNameLiteral) to activate
        tell application "System Events"
            tell process "\(capabilities.appName)"
                set editMenu to menu "Edit" of menu bar 1
                set undoItems to menu items of editMenu whose name begins with "Undo"
                if (count of undoItems) is 0 then error "Undo menu item unavailable"
                click item 1 of undoItems
            end tell
        end tell
        delay 0.2
        """
        _ = try await runner.run(script)
        let after = try await readDocument()
        let changed = before.text != after.text || before.selection != after.selection
        return EditorCommandResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            command: "undo",
            verified: changed,
            warning: changed ? nil : "Undo command completed, but EditorBridge did not observe a buffer or selection change."
        )
    }
}

public enum BuiltInEditorAdapters {
    public static func makeAll(runner: AppleScriptRunner = AppleScriptRunner()) -> [any EditorAdapter] {
        // Built-in capabilities are intentionally explicit. Agents should reason
        // from these flags rather than from app names or folklore about editors.
        [
            ScriptableEditorAdapter(
                capabilities: EditorCapabilities(
                    adapterID: "markedit",
                    appName: "MarkEdit",
                    bundleID: "app.cyan.markedit",
                    recommendedMode: .agentic,
                    canReadWholeBuffer: true,
                    canWriteWholeBuffer: true,
                    canReadSelection: true,
                    canWriteSelection: true,
                    canSetSelectionRange: true,
                    canReadFilePath: false,
                    canSave: true,
                    canUndo: true,
                    writeTouchesDiskImmediately: true,
                    requiresSnapshotBeforeWrite: true,
                    notes: ["AppleScript source writes hit disk immediately."]
                ),
                textProperty: "source",
                selectionProperty: "selection",
                runner: runner
            ),
            ScriptableEditorAdapter(
                capabilities: EditorCapabilities(
                    adapterID: "ia-writer",
                    appName: "iA Writer",
                    bundleID: "pro.writer.mac",
                    recommendedMode: .surgical,
                    canReadWholeBuffer: true,
                    canWriteWholeBuffer: true,
                    canReadSelection: false,
                    canWriteSelection: false,
                    canSetSelectionRange: true,
                    canReadFilePath: false,
                    canSave: true,
                    canUndo: true,
                    writeTouchesDiskImmediately: true,
                    requiresSnapshotBeforeWrite: true,
                    notes: ["Scripted text writes can autosave after a delay."]
                ),
                textProperty: "text",
                runner: runner
            ),
            ScriptableEditorAdapter(
                capabilities: EditorCapabilities(
                    adapterID: "textedit",
                    appName: "TextEdit",
                    bundleID: "com.apple.TextEdit",
                    recommendedMode: .surgical,
                    canReadWholeBuffer: true,
                    canWriteWholeBuffer: true,
                    canReadSelection: false,
                    canWriteSelection: false,
                    canSetSelectionRange: true,
                    canReadFilePath: true,
                    canSave: true,
                    canUndo: true,
                    writeTouchesDiskImmediately: false,
                    requiresSnapshotBeforeWrite: true,
                    notes: ["Confirm plain-text mode before using TextEdit for Markdown."]
                ),
                textProperty: "text",
                runner: runner
            ),
            AXTextEditorAdapter(
                // Textastic has no useful document AppleScript collection for
                // our purposes, but its editor surface exposes enough AX text
                // attributes for surgical reads/writes.
                capabilities: EditorCapabilities(
                    adapterID: "textastic",
                    appName: "Textastic",
                    bundleID: "com.textasticapp.textastic-mac",
                    recommendedMode: .surgical,
                    canReadWholeBuffer: true,
                    canWriteWholeBuffer: true,
                    canReadSelection: true,
                    canWriteSelection: true,
                    canSetSelectionRange: true,
                    canReadFilePath: false,
                    canSave: true,
                    canUndo: true,
                    writeTouchesDiskImmediately: false,
                    requiresSnapshotBeforeWrite: true,
                    notes: ["Textastic is AX-first. Uses AXValue and AXSelectedTextRange."]
                )
            ),
        ]
    }
}

public struct StaticCapabilityAdapter: EditorAdapter {
    // Test/probe helper for cases where we want capability metadata without a
    // live editor implementation.
    public let capabilities: EditorCapabilities

    public init(capabilities: EditorCapabilities) {
        self.capabilities = capabilities
    }

    public func readDocument() async throws -> EditorDocument {
        throw EditorBridgeError.unsupportedOperation("readDocument")
    }

    public func readSelection() async throws -> String {
        throw EditorBridgeError.unsupportedOperation("readSelection")
    }

    public func replaceSelection(with text: String) async throws -> EditorMutationResult {
        throw EditorBridgeError.unsupportedOperation("replaceSelection")
    }

    public func selectRange(_ range: EditorTextRange) async throws -> EditorMutationResult {
        throw EditorBridgeError.unsupportedOperation("selectRange")
    }

    public func applyWholeText(_ text: String, snapshot: EditorSnapshot?) async throws -> EditorMutationResult {
        throw EditorBridgeError.unsupportedOperation("applyWholeText")
    }

    public func restoreSnapshot(_ snapshot: EditorSnapshot) async throws -> EditorMutationResult {
        throw EditorBridgeError.unsupportedOperation("restoreSnapshot")
    }

    public func save() async throws -> EditorCommandResult {
        throw EditorBridgeError.unsupportedOperation("save")
    }

    public func undo() async throws -> EditorCommandResult {
        throw EditorBridgeError.unsupportedOperation("undo")
    }
}
