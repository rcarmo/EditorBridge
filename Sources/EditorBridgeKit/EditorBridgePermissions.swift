import Foundation
#if os(macOS)
import AppKit
@preconcurrency import ApplicationServices
#endif

// Serializable permission snapshot returned by MCP/Pi/UI. It is intentionally
// small and avoids embedding platform-specific objects in agent-visible output.
public struct EditorBridgePermissionStatus: Codable, Equatable, Sendable {
    public var accessibilityTrusted: Bool
    public var canPromptForAccessibility: Bool
    public var settingsURL: String?
    public var notes: [String]

    public init(
        accessibilityTrusted: Bool,
        canPromptForAccessibility: Bool,
        settingsURL: String?,
        notes: [String] = []
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.canPromptForAccessibility = canPromptForAccessibility
        self.settingsURL = settingsURL
        self.notes = notes
    }
}

public struct EditorBridgePermissionRequestResult: Codable, Equatable, Sendable {
    public var status: EditorBridgePermissionStatus
    public var openedSettings: Bool

    public init(status: EditorBridgePermissionStatus, openedSettings: Bool) {
        self.status = status
        self.openedSettings = openedSettings
    }
}

public enum EditorBridgePermissions {
    // Deep link used by the app and MCP tool as a fallback to send the user to
    // Privacy & Security > Accessibility, not the general Accessibility pane.
    public static let accessibilitySettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    public static func status(prompt: Bool = false) -> EditorBridgePermissionStatus {
#if os(macOS)
        let trusted: Bool
        if prompt {
            // AXIsProcessTrustedWithOptions is the only supported way to trigger
            // the system Accessibility prompt. Callers choose prompt=true only
            // from explicit user/tool actions.
            let options = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true,
            ] as CFDictionary
            trusted = AXIsProcessTrustedWithOptions(options)
        } else {
            trusted = AXIsProcessTrusted()
        }

        return EditorBridgePermissionStatus(
            accessibilityTrusted: trusted,
            canPromptForAccessibility: true,
            settingsURL: accessibilitySettingsURL,
            // The note is agent-facing: it tells an MCP caller why AX-backed
            // operations such as Textastic reads might fail.
            notes: trusted ? [] : ["Grant Accessibility permission to the hosting process before using AX-backed editor operations."]
        )
#else
        _ = prompt
        return EditorBridgePermissionStatus(
            accessibilityTrusted: false,
            canPromptForAccessibility: false,
            settingsURL: nil,
            notes: ["EditorBridge editor automation requires macOS Accessibility APIs."]
        )
#endif
    }

    public static func openAccessibilitySettings() -> Bool {
#if os(macOS)
        // Prefer the supported System Settings URL scheme first because it does
        // not require Automation permission. Some macOS releases open only the
        // parent Privacy & Security pane from this URL, so we then try the
        // native AppleScript `reveal anchor` route as a precision fallback. This
        // still uses NSAppleScript in-process; it never launches a helper tool.
        guard let url = URL(string: accessibilitySettingsURL) else {
            return false
        }
        let openedURL = NSWorkspace.shared.open(url)
        let revealedAnchor = revealSecurityAccessibilityPane()
        return openedURL || revealedAnchor
#else
        return false
#endif
    }

    public static func requestAccessibility(openSettings: Bool = true) -> EditorBridgePermissionRequestResult {
#if os(macOS)
        // This is the user-initiated path. First ask the Accessibility server to
        // prompt for the current hosting process; then, if trust is still not
        // granted, send the user to the exact Privacy & Security > Accessibility
        // list where they can enable the app/binary manually.
        let promptedStatus = status(prompt: true)
        let openedSettings = openSettings && !promptedStatus.accessibilityTrusted
            ? openAccessibilitySettings()
            : false
        let refreshedStatus = status(prompt: false)
        return EditorBridgePermissionRequestResult(status: refreshedStatus, openedSettings: openedSettings)
#else
        _ = openSettings
        return EditorBridgePermissionRequestResult(status: status(prompt: false), openedSettings: false)
#endif
    }

#if os(macOS)
    private static func revealSecurityAccessibilityPane() -> Bool {
        let source = """
        tell application "System Settings"
            activate
            reveal anchor "Privacy_Accessibility" of pane id "com.apple.preference.security"
        end tell
        """

        do {
            _ = try AppleScriptRunner.runSynchronously(source)
            return true
        } catch {
            return false
        }
    }
#endif
}
