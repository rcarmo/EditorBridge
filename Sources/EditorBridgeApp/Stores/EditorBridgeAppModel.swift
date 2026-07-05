#if os(macOS)
@preconcurrency import AppKit
import EditorBridgeKit
import EditorBridgeMCPKit
import Foundation

@MainActor
final class EditorBridgeAppModel: ObservableObject {
    @Published var capabilities: [EditorCapabilities] = []
    @Published var activeDocument: EditorDocument?
    @Published var snapshots: [EditorSnapshot] = []
    @Published var selectedSection: EditorBridgeSelection = .status
    @Published var statusMessage = EditorBridgeStatusMessage(kind: .info, text: "Ready")
    @Published var isBusy = false
    @Published var lastSelection = ""
    @Published var mcpEndpoint: String?
    @Published var mcpServerRunning = false
    @Published var accessibilityTrusted: Bool
    @Published var recentEvents: [EditorBridgeEvent] = []
    @Published var lastActiveEditorAdapterID: String?
    @Published var lastActiveEditorName: String?
    @Published var startMCPServerOnLaunch: Bool {
        didSet {
            defaults.set(startMCPServerOnLaunch, forKey: Self.startMCPServerOnLaunchKey)
        }
    }
    @Published var mcpHost: String {
        didSet {
            defaults.set(mcpHost, forKey: Self.mcpHostKey)
        }
    }
    @Published var mcpPort: Int {
        didSet {
            defaults.set(mcpPort, forKey: Self.mcpPortKey)
        }
    }
    @Published var skillsFolderPath: String {
        didSet {
            defaults.set(skillsFolderPath, forKey: Self.skillsFolderPathKey)
        }
    }
    @Published var enabledToolNames: Set<String> {
        didSet {
            defaults.set(Array(enabledToolNames).sorted(), forKey: Self.enabledToolNamesKey)
        }
    }

    let bridge: EditorBridgeService
    let availableMCPTools = EditorBridgeMCPServer.defaultToolSummaries
    private let defaults: UserDefaults
    private var mcpTask: Task<Void, Never>?
    private var mcpHandle: TCPServerHandle?
    private var activationObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var permissionRefreshTask: Task<Void, Never>?

    init(bridge: EditorBridgeService = EditorBridgeService(), defaults: UserDefaults = .standard) {
        self.bridge = bridge
        self.defaults = defaults
        self.startMCPServerOnLaunch = defaults.object(forKey: Self.startMCPServerOnLaunchKey) as? Bool ?? true
        self.mcpHost = defaults.string(forKey: Self.mcpHostKey) ?? "127.0.0.1"
        self.mcpPort = defaults.object(forKey: Self.mcpPortKey) as? Int ?? 0
        self.skillsFolderPath = defaults.string(forKey: Self.skillsFolderPathKey) ?? Self.defaultSkillsFolderPath
        self.accessibilityTrusted = PermissionSupport.accessibilityTrusted
        if let savedToolNames = defaults.stringArray(forKey: Self.enabledToolNamesKey) {
            self.enabledToolNames = Set(savedToolNames)
        } else {
            self.enabledToolNames = Set(EditorBridgeMCPServer.defaultToolSummaries.map(\.name))
        }
        ensureSkillsFolderExists()
        installActivationObserver()
    }

    deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        if let appActivationObserver {
            NotificationCenter.default.removeObserver(appActivationObserver)
        }
        permissionRefreshTask?.cancel()
    }

    func refreshAll() {
        runTask("Refresh") { [self] in
            self.refreshAccessibilityStatus()
            self.capabilities = await self.bridge.discover()
            self.activeDocument = try? await self.bridge.read(adapterID: self.preferredAdapterID)
            if let document = self.activeDocument {
                self.rememberActiveEditor(adapterID: document.adapterID)
            }
            self.snapshots = await self.bridge.listSnapshots()
            self.recentEvents = await self.bridge.listEvents()
            self.statusMessage = EditorBridgeStatusMessage(kind: .success, text: "EditorBridge refreshed")
        }
    }

    func refreshDocument() {
        runTask("Refresh") { [self] in
            let document = try await self.bridge.read(adapterID: self.preferredAdapterID)
            self.activeDocument = document
            self.rememberActiveEditor(adapterID: document.adapterID)
            self.statusMessage = EditorBridgeStatusMessage(kind: .success, text: "\(document.appName) refreshed")
        }
    }

    func refreshSnapshots() {
        Task { @MainActor [self] in
            self.snapshots = await self.bridge.listSnapshots()
            self.recentEvents = await self.bridge.listEvents()
        }
    }

    func captureSnapshot() {
        runTask("Snapshot") { [self] in
            let snapshot = try await self.bridge.snapshot(adapterID: self.preferredAdapterID)
            self.snapshots = await self.bridge.listSnapshots()
            self.activeDocument = snapshot.document
            self.rememberActiveEditor(adapterID: snapshot.document.adapterID)
            self.statusMessage = EditorBridgeStatusMessage(kind: .success, text: "Snapshot captured")
        }
    }

    func readSelection() {
        runTask("Selection") { [self] in
            self.lastSelection = try await self.bridge.readSelection(adapterID: self.preferredAdapterID)
            self.statusMessage = EditorBridgeStatusMessage(kind: .success, text: self.lastSelection.isEmpty ? "No selected text" : "Selection read")
        }
    }

    func save() {
        runTask("Save") { [self] in
            let result = try await self.bridge.save(adapterID: self.preferredAdapterID)
            self.statusMessage = EditorBridgeStatusMessage(
                kind: result.verified ? .success : .warning,
                text: result.verified ? "Saved" : (result.warning ?? "Save could not be verified")
            )
        }
    }

    func undo() {
        runTask("Undo") { [self] in
            let result = try await self.bridge.undo(adapterID: self.preferredAdapterID)
            self.activeDocument = try? await self.bridge.read(adapterID: result.adapterID)
            self.rememberActiveEditor(adapterID: result.adapterID)
            self.statusMessage = EditorBridgeStatusMessage(
                kind: result.verified ? .success : .warning,
                text: result.verified ? "Undo completed" : (result.warning ?? "Undo could not be verified")
            )
        }
    }

    func restoreSnapshot(_ snapshot: EditorSnapshot) {
        runTask("Restore") { [self] in
            let result = try await self.bridge.restoreSnapshot(id: snapshot.id)
            self.activeDocument = try? await self.bridge.activeDocument()
            self.statusMessage = EditorBridgeStatusMessage(
                kind: result.verified ? .success : .warning,
                text: result.verified ? "Snapshot restored" : "Snapshot restore could not be verified"
            )
        }
    }

    func requestAccessibility() {
        let result = PermissionSupport.requestAccessibility()
        refreshAccessibilityStatus()
        if result.status.accessibilityTrusted {
            statusMessage = EditorBridgeStatusMessage(kind: .success, text: "Accessibility permission granted")
        } else if result.openedSettings {
            statusMessage = EditorBridgeStatusMessage(kind: .info, text: "Opened Privacy & Security > Accessibility")
        } else {
            statusMessage = EditorBridgeStatusMessage(kind: .warning, text: "Enable EditorBridge in Privacy & Security > Accessibility")
        }
        monitorAccessibilityTrust()
    }

    func openPrivacySettings() {
        if PermissionSupport.openPrivacySettings() {
            statusMessage = EditorBridgeStatusMessage(kind: .info, text: "Opened Privacy & Security")
        } else {
            statusMessage = EditorBridgeStatusMessage(kind: .error, text: "Could not open Privacy & Security")
        }
        refreshAccessibilityStatus()
        monitorAccessibilityTrust()
    }

    func refreshAccessibilityStatus() {
        accessibilityTrusted = PermissionSupport.accessibilityTrusted
    }

    func monitorAccessibilityTrust() {
        permissionRefreshTask?.cancel()
        permissionRefreshTask = Task { @MainActor [weak self] in
            for _ in 0..<60 {
                guard let self, !Task.isCancelled else { return }
                self.refreshAccessibilityStatus()
                if self.accessibilityTrusted {
                    self.statusMessage = EditorBridgeStatusMessage(kind: .success, text: "Accessibility permission granted")
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func startMCPServerIfNeeded() {
        guard startMCPServerOnLaunch else { return }
        startMCPServer()
    }

    func startMCPServer(host: String = "127.0.0.1", port: UInt16 = 0) {
        guard mcpTask == nil else { return }
        let resolvedHost = host == "127.0.0.1" ? mcpHost : host
        let resolvedPort: UInt16
        if port == 0 {
            guard (0...65_535).contains(mcpPort) else {
                statusMessage = EditorBridgeStatusMessage(kind: .error, text: "MCP port must be between 0 and 65535")
                return
            }
            resolvedPort = UInt16(mcpPort)
        } else {
            resolvedPort = port
        }

        let server = makeMCPServer()

        let handle: TCPServerHandle
        do {
            handle = try server.makeTCPHandle(host: resolvedHost, port: resolvedPort)
        } catch {
            statusMessage = EditorBridgeStatusMessage(kind: .error, text: error.localizedDescription)
            return
        }

        mcpHandle = handle
        mcpEndpoint = "tcp://\(handle.host):\(handle.port)"
        mcpServerRunning = true
        statusMessage = EditorBridgeStatusMessage(kind: .success, text: "MCP server listening on \(handle.host):\(handle.port)")

        mcpTask = Task.detached(priority: .background) { [weak self] in
            do {
                try await server.runTCP(handle: handle)
            } catch {
                Task { @MainActor [weak self] in
                    self?.mcpServerRunning = false
                    self?.mcpEndpoint = nil
                    self?.mcpHandle = nil
                    self?.mcpTask = nil
                    self?.statusMessage = EditorBridgeStatusMessage(kind: .error, text: error.localizedDescription)
                }
            }
        }
    }

    func stopMCPServer() {
        mcpHandle?.close()
        mcpTask?.cancel()
        mcpHandle = nil
        mcpTask = nil
        mcpEndpoint = nil
        mcpServerRunning = false
        statusMessage = EditorBridgeStatusMessage(kind: .info, text: "MCP server stopped")
    }

    func restartMCPServer() {
        let wasRunning = mcpServerRunning
        stopMCPServer()
        if wasRunning || startMCPServerOnLaunch {
            startMCPServer()
        }
    }

    func setTool(_ toolName: String, enabled: Bool) {
        if enabled {
            enabledToolNames.insert(toolName)
        } else {
            enabledToolNames.remove(toolName)
        }
        restartMCPServer()
    }

    func enableAllTools() {
        enabledToolNames = Set(availableMCPTools.map(\.name))
        restartMCPServer()
    }

    func disableDestructiveTools() {
        enabledToolNames = Set(availableMCPTools.filter { !$0.destructive }.map(\.name))
        restartMCPServer()
    }

    func chooseSkillsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: skillsFolderPath, isDirectory: true)
        panel.prompt = "Choose"

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        skillsFolderPath = url.path
        ensureSkillsFolderExists()
        restartMCPServer()
    }

    func revealSkillsFolder() {
        ensureSkillsFolderExists()
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: skillsFolderPath, isDirectory: true)])
    }

    func copyCodexMCPConfig() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(codexMCPConfigSnippet, forType: .string)
        statusMessage = EditorBridgeStatusMessage(kind: .success, text: "Codex MCP config copied")
    }

    func copyMCPEndpoint() {
        guard let mcpEndpoint else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(mcpEndpoint, forType: .string)
        statusMessage = EditorBridgeStatusMessage(kind: .success, text: "MCP endpoint copied")
    }

    var codexMCPConfigSnippet: String {
        """
        [mcp_servers.editorbridge]
        command = "\(inferredMCPExecutablePath)"
        args = []
        startup_timeout_sec = 30

        [mcp_servers.editorbridge.env]
        EDITORBRIDGE_ENABLED_TOOLS = "\(tomlEscaped(enabledToolNames.sorted().joined(separator: ",")))"
        EDITORBRIDGE_SKILLS_DIR = "\(tomlEscaped(skillsFolderPath))"
        # Optional: set to "*" or a comma-separated subset to promote direct concrete tools.
        # EDITORBRIDGE_DIRECT_TOOLS = "editor_read,editor_snapshot"
        """
    }

    private func makeMCPServer() -> EditorBridgeMCPServer {
        EditorBridgeMCPServer(
            bridge: bridge,
            enabledToolNames: enabledToolNames,
            skillsDirectory: URL(fileURLWithPath: skillsFolderPath, isDirectory: true)
        )
    }

    private func ensureSkillsFolderExists() {
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: skillsFolderPath, isDirectory: true),
            withIntermediateDirectories: true
        )
    }

    private var preferredAdapterID: String? {
        lastActiveEditorAdapterID
    }

    private func installActivationObserver() {
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let bundleID = application.bundleIdentifier else {
                return
            }

            Task { @MainActor [weak self] in
                if self?.capabilities.isEmpty == true {
                    self?.capabilities = await self?.bridge.discover() ?? []
                }
                self?.rememberActiveEditor(bundleID: bundleID)
            }
        }

        appActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAccessibilityStatus()
            }
        }
    }

    private func rememberActiveEditor(bundleID: String) {
        guard let capability = capabilities.first(where: { $0.bundleID == bundleID }) else {
            return
        }
        rememberActiveEditor(adapterID: capability.adapterID)
    }

    private func rememberActiveEditor(adapterID: String) {
        guard let capability = capabilities.first(where: { $0.adapterID == adapterID }) else {
            lastActiveEditorAdapterID = adapterID
            lastActiveEditorName = adapterID
            return
        }
        lastActiveEditorAdapterID = capability.adapterID
        lastActiveEditorName = capability.appName
    }

    private var inferredMCPExecutablePath: String {
        let bundlePath = Bundle.main.bundleURL.path
        if let range = bundlePath.range(of: "/.build/editorbridge/EditorBridge.app") {
            let rootPath = String(bundlePath[..<range.lowerBound])
            return "\(rootPath)/.build/debug/editorbridge-mcp"
        }
        return "/path/to/editorbridge-mcp"
    }

    private func tomlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func runTask(_ label: String, operation: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        statusMessage = EditorBridgeStatusMessage(kind: .info, text: "\(label)...")

        Task { @MainActor [self] in
            do {
                try await operation()
                self.recentEvents = await self.bridge.listEvents()
            } catch {
                self.statusMessage = EditorBridgeStatusMessage(kind: .error, text: error.localizedDescription)
                self.recentEvents = await self.bridge.listEvents()
            }
            self.isBusy = false
        }
    }
}

private extension EditorBridgeAppModel {
    static let startMCPServerOnLaunchKey = "startMCPServerOnLaunch"
    static let mcpHostKey = "mcpHost"
    static let mcpPortKey = "mcpPort"
    static let skillsFolderPathKey = "skillsFolderPath"
    static let enabledToolNamesKey = "enabledToolNames"

    static var defaultSkillsFolderPath: String {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        return (applicationSupport ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support"))
            .appendingPathComponent("EditorBridge/Skills", isDirectory: true)
            .path
    }
}
#endif
