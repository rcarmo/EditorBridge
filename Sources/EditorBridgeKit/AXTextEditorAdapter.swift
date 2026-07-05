import AppKit
import ApplicationServices
import Foundation

// Accessibility-backed adapter for editors whose main text surface exposes AX
// text attributes but not a useful AppleScript document model. This is the path
// used for Textastic today.
public struct AXTextEditorAdapter: EditorAdapter {
    // AX calls can hang when an app is busy or the traversal reaches menu/app
    // objects. Keep per-element messaging bounded so refresh/probe operations
    // fail closed instead of wedging the agent.
    private static let messagingTimeout: Float = 2.0

    public let capabilities: EditorCapabilities

    public init(capabilities: EditorCapabilities) {
        self.capabilities = capabilities
    }

    public func readDocument() async throws -> EditorDocument {
        // AX gives us the text area, current value, selected text, and selected
        // CFRange. It generally does not give us a trustworthy file path, so the
        // window title is recorded as a display name only.
        let element = try focusedTextElement()
        let text = try stringAttribute(kAXValueAttribute, from: element) ?? ""
        let selection = try stringAttribute(kAXSelectedTextAttribute, from: element)
        let range = try selectedTextRange(from: element)
        let windowTitle = try focusedWindowTitle()

        return EditorDocument(
            adapterID: capabilities.adapterID,
            appName: capabilities.appName,
            bundleID: capabilities.bundleID,
            name: windowTitle,
            path: nil,
            text: text,
            selection: selection,
            selectionRange: range
        )
    }

    public func readSelection() async throws -> String {
        let element = try focusedTextElement()
        return try stringAttribute(kAXSelectedTextAttribute, from: element) ?? ""
    }

    public func replaceSelection(with text: String) async throws -> EditorMutationResult {
        // Some AX text areas do not support setting kAXSelectedText directly.
        // Rebuild the full buffer using the selected UTF-16 range, then set the
        // whole value and reselect the replacement text.
        let before = try await readDocument()
        guard let range = before.selectionRange else {
            throw EditorBridgeError.unsupportedOperation("replaceSelection without selected range")
        }
        guard let stringRange = Range(range, in: before.text) else {
            throw EditorBridgeError.patchContextMismatch("selected range is outside the current buffer")
        }

        var nextText = before.text
        nextText.replaceSubrange(stringRange, with: text)

        let element = try focusedTextElement()
        try setStringAttribute(kAXValueAttribute, value: nextText, on: element)
        try setSelectedTextRange(EditorTextRange(location: range.location, length: text.utf16.count), on: element)

        let after = try await readDocument()
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            snapshotID: nil,
            verified: after.text == nextText,
            warning: nil
        )
    }

    public func selectRange(_ range: EditorTextRange) async throws -> EditorMutationResult {
        // Range offsets are UTF-16 because that is what AXSelectedTextRange uses.
        // The EditorTextRange model keeps that convention visible to callers.
        let element = try focusedTextElement()
        try setSelectedTextRange(range, on: element)

        let after = try await readDocument()
        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            snapshotID: nil,
            verified: after.selectionRange == range,
            warning: nil
        )
    }

    public func applyWholeText(_ text: String, snapshot: EditorSnapshot?) async throws -> EditorMutationResult {
        // Apply the same snapshot guard as the AppleScript adapter before
        // setting kAXValue. AX writes can be broad, so stale-buffer protection is
        // just as important here.
        let before = try await readDocument()
        if capabilities.requiresSnapshotBeforeWrite {
            guard let snapshot else {
                throw EditorBridgeError.missingSnapshot
            }
            guard snapshot.document.text == before.text else {
                throw EditorBridgeError.staleSnapshot(expected: snapshot.id, actual: before.name ?? before.adapterID)
            }
        }

        let element = try focusedTextElement()
        try setStringAttribute(kAXValueAttribute, value: text, on: element)
        let after = try await readDocument()

        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            snapshotID: snapshot?.id,
            verified: after.text == text,
            warning: nil
        )
    }

    public func restoreSnapshot(_ snapshot: EditorSnapshot) async throws -> EditorMutationResult {
        let text = snapshot.document.text
        let element = try focusedTextElement()
        try setStringAttribute(kAXValueAttribute, value: text, on: element)
        let after = try await readDocument()

        return EditorMutationResult(
            adapterID: capabilities.adapterID,
            documentName: after.name,
            path: after.path,
            snapshotID: snapshot.id,
            verified: after.text == text,
            warning: nil
        )
    }

    public func save() async throws -> EditorCommandResult {
        // Save is expressed as Cmd-S rather than an AX write. This uses the
        // editor's own command path and keeps document lifecycle with the app.
        guard capabilities.canSave else {
            throw EditorBridgeError.unsupportedOperation("save")
        }
        try await runCommandShortcut("s")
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
        // Like the scriptable adapter, use the visible menu command and verify
        // by observing a buffer or selection change afterward.
        guard capabilities.canUndo else {
            throw EditorBridgeError.unsupportedOperation("undo")
        }
        let before = try await readDocument()
        try await runMenuCommand(menu: "Edit", item: "Undo")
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

    private func focusedTextElement() throws -> AXUIElement {
        // Prefer the focused UI element, then the focused window, then visible
        // windows. Textastic can transiently expose only window/app/menu nodes,
        // so the traversal is bounded and role-filtered.
        let app = try runningApplication()
        app.activate()
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, Self.messagingTimeout)

        if let focused = try? copyAttribute(kAXFocusedUIElementAttribute, from: axApp) {
            let focusedElement = focused as! AXUIElement
            if try role(of: focusedElement) == kAXTextAreaRole as String {
                return focusedElement
            }
        }

        if let rawWindow = try? copyAttribute(kAXFocusedWindowAttribute, from: axApp) {
            let window = rawWindow as! AXUIElement
            AXUIElementSetMessagingTimeout(window, Self.messagingTimeout)
            if try role(of: window) == kAXWindowRole as String,
               let textArea = try firstTextArea(in: window) {
                return textArea
            }
        }

        if let windows = try? copyAttribute(kAXWindowsAttribute, from: axApp) as? [AXUIElement] {
            for window in windows where (try? role(of: window)) == kAXWindowRole as String {
                if let textArea = try firstTextArea(in: window) {
                    return textArea
                }
            }
        }

        throw EditorBridgeError.unsupportedOperation("focused AX text area unavailable")
    }

    private func focusedWindowTitle() throws -> String? {
        // Window title is metadata only. It is useful in UI and events, but the
        // service never treats it as a file identity.
        let app = try runningApplication()
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, Self.messagingTimeout)
        if let rawWindow = try? copyAttribute(kAXFocusedWindowAttribute, from: axApp) {
            let window = rawWindow as! AXUIElement
            AXUIElementSetMessagingTimeout(window, Self.messagingTimeout)
            if try role(of: window) == kAXWindowRole as String {
                return try stringAttribute(kAXTitleAttribute, from: window)
            }
        }

        if let windows = try? copyAttribute(kAXWindowsAttribute, from: axApp) as? [AXUIElement],
           let window = windows.first(where: { (try? role(of: $0)) == kAXWindowRole as String }) {
            return try stringAttribute(kAXTitleAttribute, from: window)
        }

        return nil
    }

    private func runningApplication() throws -> NSRunningApplication {
        // AX targets a process, so resolve the configured bundle ID to the live
        // NSRunningApplication before creating AXUIElement references.
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == capabilities.bundleID }) else {
            throw EditorBridgeError.activeEditorUnavailable
        }
        return app
    }

    private func runCommandShortcut(_ key: String) async throws {
        // Keystroke commands go through System Events so they operate exactly as
        // the user menu shortcut would after activating the target app.
        let runner = AppleScriptRunner()
        let script = """
        tell application id "\(capabilities.bundleID)" to activate
        tell application "System Events"
            keystroke "\(key)" using command down
        end tell
        """
        _ = try await runner.run(script)
    }

    private func runMenuCommand(menu: String, item: String) async throws {
        let runner = AppleScriptRunner()
        let script = """
        tell application id "\(capabilities.bundleID)" to activate
        tell application "System Events"
            tell process "\(capabilities.appName)"
                set targetMenu to menu "\(menu)" of menu bar 1
                set matchingItems to menu items of targetMenu whose name begins with "\(item)"
                if (count of matchingItems) is 0 then error "\(item) menu item unavailable"
                click item 1 of matchingItems
            end tell
        end tell
        delay 0.2
        """
        _ = try await runner.run(script)
    }

    private func firstTextArea(in element: AXUIElement, depth: Int = 0) throws -> AXUIElement? {
        // Recursively search for the first AXTextArea, but do not walk app/menu
        // hierarchies or unbounded depths. That keeps the adapter responsive
        // even when the accessibility tree is large or temporarily odd.
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        let currentRole = try role(of: element)
        if currentRole == kAXTextAreaRole as String {
            return element
        }
        if shouldSkipChildren(for: currentRole) {
            return nil
        }
        guard depth < 10 else { return nil }
        guard let children = try? copyAttribute(kAXChildrenAttribute, from: element) as? [AXUIElement] else {
            return nil
        }
        for child in children {
            if let match = try firstTextArea(in: child, depth: depth + 1) {
                return match
            }
        }
        return nil
    }

    private func shouldSkipChildren(for role: String?) -> Bool {
        let skippedRoles = Set([
            kAXApplicationRole as String,
            kAXMenuBarRole as String,
            kAXMenuRole as String,
            kAXMenuItemRole as String,
        ])
        return role.map(skippedRoles.contains) ?? false
    }

    private func role(of element: AXUIElement) throws -> String? {
        try stringAttribute(kAXRoleAttribute, from: element)
    }

    private func stringAttribute(_ attribute: String, from element: AXUIElement) throws -> String? {
        try copyAttribute(attribute, from: element) as? String
    }

    private func copyAttribute(_ attribute: String, from element: AXUIElement) throws -> CFTypeRef? {
        // Centralize AX error conversion so callers get EditorBridgeError rather
        // than raw AXError values sprinkled through the adapter.
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else {
            throw EditorBridgeError.unsupportedOperation("AX attribute \(attribute) unavailable: \(result.rawValue)")
        }
        return value
    }

    private func setStringAttribute(_ attribute: String, value: String, on element: AXUIElement) throws {
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        let result = AXUIElementSetAttributeValue(element, attribute as CFString, value as CFTypeRef)
        guard result == .success else {
            throw EditorBridgeError.unsupportedOperation("AX attribute \(attribute) could not be set: \(result.rawValue)")
        }
    }

    private func selectedTextRange(from element: AXUIElement) throws -> EditorTextRange? {
        // AX returns selected ranges as AXValue-wrapped CFRange. Convert that
        // into the EditorBridge UTF-16 range model used by tools and tests.
        guard let raw = try copyAttribute(kAXSelectedTextRangeAttribute, from: element) else {
            return nil
        }
        let axValue = raw as! AXValue
        guard AXValueGetType(axValue) == .cfRange else {
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else {
            return nil
        }
        return EditorTextRange(location: range.location, length: range.length)
    }

    private func setSelectedTextRange(_ range: EditorTextRange, on element: AXUIElement) throws {
        // Build the CFRange wrapper that AX expects when setting selection.
        AXUIElementSetMessagingTimeout(element, Self.messagingTimeout)
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let axRange = AXValueCreate(.cfRange, &cfRange) else {
            throw EditorBridgeError.unsupportedOperation("could not create AX selected text range")
        }
        let result = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange)
        guard result == .success else {
            throw EditorBridgeError.unsupportedOperation("AX selected text range could not be set: \(result.rawValue)")
        }
    }
}

private extension Range where Bound == String.Index {
    init?(_ editorRange: EditorTextRange, in text: String) {
        // Convert the AX/EditorBridge UTF-16 range into Swift String indices.
        // The initializer fails if the range splits an invalid scalar boundary
        // or lies outside the current text.
        guard let lower = String.Index(utf16Offset: editorRange.location, in: text, limitedBy: text.endIndex),
              let upper = String.Index(utf16Offset: editorRange.location + editorRange.length, in: text, limitedBy: text.endIndex),
              lower <= upper else {
            return nil
        }
        self = lower..<upper
    }
}

private extension String.Index {
    init?(utf16Offset offset: Int, in text: String, limitedBy limit: String.Index) {
        guard offset >= 0,
              let index = text.utf16.index(text.utf16.startIndex, offsetBy: offset, limitedBy: text.utf16.endIndex),
              let samePosition = String.Index(index, within: text),
              samePosition <= limit else {
            return nil
        }
        self = samePosition
    }
}
