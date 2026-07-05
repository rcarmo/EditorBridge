import Foundation

public enum EditorBridgeEventOperation: String, Codable, Sendable {
    case activeDocument
    case read
    case readSelection
    case snapshot
    case previewPatch
    case replaceSelection
    case selectRange
    case applyText
    case applyPatch
    case save
    case undo
    case restoreSnapshot
}

public struct EditorBridgeEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var operation: EditorBridgeEventOperation
    public var createdAt: Date
    public var adapterID: String?
    public var documentName: String?
    public var path: String?
    public var snapshotID: String?
    public var verified: Bool?
    public var message: String?

    public init(
        id: String = UUID().uuidString,
        operation: EditorBridgeEventOperation,
        createdAt: Date = Date(),
        adapterID: String? = nil,
        documentName: String? = nil,
        path: String? = nil,
        snapshotID: String? = nil,
        verified: Bool? = nil,
        message: String? = nil
    ) {
        self.id = id
        self.operation = operation
        self.createdAt = createdAt
        self.adapterID = adapterID
        self.documentName = documentName
        self.path = path
        self.snapshotID = snapshotID
        self.verified = verified
        self.message = message
    }
}

public actor EditorBridgeEventStore {
    private var events: [EditorBridgeEvent] = []
    private let limit: Int

    public init(limit: Int = 100) {
        self.limit = max(1, limit)
    }

    public func append(_ event: EditorBridgeEvent) {
        events.insert(event, at: 0)
        if events.count > limit {
            events.removeLast(events.count - limit)
        }
    }

    public func list() -> [EditorBridgeEvent] {
        events
    }
}
