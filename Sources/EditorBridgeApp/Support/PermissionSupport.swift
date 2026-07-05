#if os(macOS)
import EditorBridgeKit
import Foundation

enum PermissionSupport {
    static var accessibilityTrusted: Bool {
        EditorBridgePermissions.status().accessibilityTrusted
    }

    static func requestAccessibility() -> EditorBridgePermissionRequestResult {
        EditorBridgePermissions.requestAccessibility(openSettings: true)
    }

    static func openPrivacySettings() -> Bool {
        EditorBridgePermissions.openAccessibilitySettings()
    }
}
#endif
