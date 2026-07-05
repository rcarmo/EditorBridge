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
        // Prefer AppleScript's reveal-anchor behavior over a raw URL because it
        // is more explicit about the desired destination: System Settings /
        // Privacy & Security / Accessibility. The URL remains as a fallback for
        // hosts where AppleScript reveal is unavailable or denied.
        if revealSecurityAccessibilityPane() {
            return true
        }

        // Opening settings is best-effort. The caller gets a boolean rather than
        // an exception because failure is usually environmental, not actionable
        // inside the bridge.
        guard let url = URL(string: accessibilitySettingsURL) else {
            return false
        }
        return NSWorkspace.shared.open(url)
#else
        return false
#endif
    }

#if os(macOS)
    private static func revealSecurityAccessibilityPane() -> Bool {
        let script = """
        try
            tell application "System Settings"
                reveal anchor "Privacy_Accessibility" of pane id "com.apple.preference.security"
                activate
            end tell
        on error
            tell application "System Preferences"
                reveal anchor "Privacy_Accessibility" of pane id "com.apple.preference.security"
                activate
            end tell
        end try
        """
        return (try? AppleScriptRunner.runSynchronously(script)) != nil
    }
#endif
}
