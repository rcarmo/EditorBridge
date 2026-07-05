#if os(macOS)
import EditorBridgeKit
import Foundation

enum PermissionSupport {
    static var accessibilityTrusted: Bool {
        EditorBridgePermissions.status().accessibilityTrusted
    }

    static func requestAccessibility() {
        _ = EditorBridgePermissions.status(prompt: true)
    }

    static func openPrivacySettings() {
        _ = EditorBridgePermissions.openAccessibilitySettings()
    }
}
#endif
