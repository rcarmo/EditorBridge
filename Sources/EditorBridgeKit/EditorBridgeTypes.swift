import Foundation

public enum EditorBridgeMode: String, Codable, Sendable {
    case selection
    case document
    case surgical
    case agentic
}

public struct EditorCapabilities: Codable, Equatable, Sendable {
    public var adapterID: String
    public var appName: String
    public var bundleID: String
    public var recommendedMode: EditorBridgeMode
    public var canReadWholeBuffer: Bool
    public var canWriteWholeBuffer: Bool
    public var canReadSelection: Bool
    public var canWriteSelection: Bool
    public var canSetSelectionRange: Bool
    public var canReadFilePath: Bool
    public var canSave: Bool
    public var canUndo: Bool
    public var writeTouchesDiskImmediately: Bool
    public var requiresSnapshotBeforeWrite: Bool
    public var notes: [String]

    public init(
        adapterID: String,
        appName: String,
        bundleID: String,
        recommendedMode: EditorBridgeMode,
        canReadWholeBuffer: Bool,
        canWriteWholeBuffer: Bool,
        canReadSelection: Bool,
        canWriteSelection: Bool,
        canSetSelectionRange: Bool,
        canReadFilePath: Bool,
        canSave: Bool = true,
        canUndo: Bool = true,
        writeTouchesDiskImmediately: Bool,
        requiresSnapshotBeforeWrite: Bool,
        notes: [String] = []
    ) {
        self.adapterID = adapterID
        self.appName = appName
        self.bundleID = bundleID
        self.recommendedMode = recommendedMode
        self.canReadWholeBuffer = canReadWholeBuffer
        self.canWriteWholeBuffer = canWriteWholeBuffer
        self.canReadSelection = canReadSelection
        self.canWriteSelection = canWriteSelection
        self.canSetSelectionRange = canSetSelectionRange
        self.canReadFilePath = canReadFilePath
        self.canSave = canSave
        self.canUndo = canUndo
        self.writeTouchesDiskImmediately = writeTouchesDiskImmediately
        self.requiresSnapshotBeforeWrite = requiresSnapshotBeforeWrite
        self.notes = notes
    }
}

public struct EditorAdapterProbe: Codable, Equatable, Sendable {
    public var capabilities: EditorCapabilities
    public var installed: Bool
    public var running: Bool
    public var frontmost: Bool
    public var automationScore: Int
    public var notes: [String]

    public init(
        capabilities: EditorCapabilities,
        installed: Bool,
        running: Bool,
        frontmost: Bool,
        automationScore: Int,
        notes: [String] = []
    ) {
        self.capabilities = capabilities
        self.installed = installed
        self.running = running
        self.frontmost = frontmost
        self.automationScore = automationScore
        self.notes = notes
    }
}

public struct EditorDocument: Codable, Equatable, Sendable {
    public var adapterID: String
    public var appName: String
    public var bundleID: String
    public var name: String?
    public var path: String?
    public var text: String
    public var selection: String?
    public var selectionRange: EditorTextRange?
    public var capturedAt: Date

    public init(
        adapterID: String,
        appName: String,
        bundleID: String,
        name: String?,
        path: String?,
        text: String,
        selection: String? = nil,
        selectionRange: EditorTextRange? = nil,
        capturedAt: Date = Date()
    ) {
        self.adapterID = adapterID
        self.appName = appName
        self.bundleID = bundleID
        self.name = name
        self.path = path
        self.text = text
        self.selection = selection
        self.selectionRange = selectionRange
        self.capturedAt = capturedAt
    }
}

public struct EditorTextRange: Codable, Equatable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }
}

public struct EditorSnapshot: Codable, Equatable, Sendable {
    public var id: String
    public var document: EditorDocument
    public var createdAt: Date

    public init(id: String = UUID().uuidString, document: EditorDocument, createdAt: Date = Date()) {
        self.id = id
        self.document = document
        self.createdAt = createdAt
    }
}

public struct EditorMutationResult: Codable, Equatable, Sendable {
    public var adapterID: String
    public var documentName: String?
    public var path: String?
    public var snapshotID: String?
    public var verified: Bool
    public var warning: String?

    public init(
        adapterID: String,
        documentName: String?,
        path: String?,
        snapshotID: String?,
        verified: Bool,
        warning: String? = nil
    ) {
        self.adapterID = adapterID
        self.documentName = documentName
        self.path = path
        self.snapshotID = snapshotID
        self.verified = verified
        self.warning = warning
    }
}

public struct EditorCommandResult: Codable, Equatable, Sendable {
    public var adapterID: String
    public var documentName: String?
    public var path: String?
    public var command: String
    public var verified: Bool
    public var warning: String?

    public init(
        adapterID: String,
        documentName: String?,
        path: String?,
        command: String,
        verified: Bool,
        warning: String? = nil
    ) {
        self.adapterID = adapterID
        self.documentName = documentName
        self.path = path
        self.command = command
        self.verified = verified
        self.warning = warning
    }
}

public struct EditorPatchHunk: Codable, Equatable, Sendable {
    public var find: String
    public var replace: String
    public var expectedOccurrences: Int?

    public init(find: String, replace: String, expectedOccurrences: Int? = 1) {
        self.find = find
        self.replace = replace
        self.expectedOccurrences = expectedOccurrences
    }
}

public struct EditorPatch: Codable, Equatable, Sendable {
    public var hunks: [EditorPatchHunk]

    public init(hunks: [EditorPatchHunk]) {
        self.hunks = hunks
    }
}

public struct EditorPatchPreview: Codable, Equatable, Sendable {
    public var snapshotID: String
    public var originalText: String
    public var patchedText: String
    public var changed: Bool
    public var hunkCount: Int

    public init(snapshotID: String, originalText: String, patchedText: String, hunkCount: Int) {
        self.snapshotID = snapshotID
        self.originalText = originalText
        self.patchedText = patchedText
        self.changed = originalText != patchedText
        self.hunkCount = hunkCount
    }
}

public enum EditorBridgeError: Error, LocalizedError, Sendable {
    case unsupportedAdapter(String)
    case activeEditorUnavailable
    case unsupportedOperation(String)
    case missingSnapshot
    case staleSnapshot(expected: String, actual: String)
    case invalidPatch(String)
    case patchContextMismatch(String)
    case scriptFailed(String)
    case malformedScriptOutput(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedAdapter(let adapterID):
            return "Unsupported editor adapter: \(adapterID)"
        case .activeEditorUnavailable:
            return "Could not determine an active supported editor"
        case .unsupportedOperation(let operation):
            return "Unsupported editor operation: \(operation)"
        case .missingSnapshot:
            return "A snapshot is required before this mutation"
        case .staleSnapshot:
            return "The document has changed since the supplied snapshot"
        case .invalidPatch(let message):
            return "Invalid editor patch: \(message)"
        case .patchContextMismatch(let message):
            return "Patch context mismatch: \(message)"
        case .scriptFailed(let message):
            return "Editor script failed: \(message)"
        case .malformedScriptOutput(let output):
            return "Could not parse editor script output: \(output)"
        }
    }
}

public protocol EditorAdapter: Sendable {
    var capabilities: EditorCapabilities { get }

    func readDocument() async throws -> EditorDocument
    func readSelection() async throws -> String
    func replaceSelection(with text: String) async throws -> EditorMutationResult
    func selectRange(_ range: EditorTextRange) async throws -> EditorMutationResult
    func applyWholeText(_ text: String, snapshot: EditorSnapshot?) async throws -> EditorMutationResult
    func restoreSnapshot(_ snapshot: EditorSnapshot) async throws -> EditorMutationResult
    func save() async throws -> EditorCommandResult
    func undo() async throws -> EditorCommandResult
}
