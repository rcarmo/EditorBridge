import Foundation

#if canImport(AppKit)
import AppKit
import ApplicationServices
#endif

// Probe turns static adapter capabilities into host-specific readiness signals.
// It is safe to run from menus/MCP because it does not read document contents or
// perform editor mutations.
public enum EditorBridgeProbe {
    public static func probe(_ capabilities: [EditorCapabilities]) -> [EditorAdapterProbe] {
        // Highest-score first gives agents and UI a natural "best current
        // target" ordering, with stable adapterID sorting for ties.
        capabilities
            .map(probe)
            .sorted {
                if $0.automationScore != $1.automationScore {
                    return $0.automationScore > $1.automationScore
                }
                return $0.capabilities.adapterID < $1.capabilities.adapterID
            }
    }

    private static func probe(_ capabilities: EditorCapabilities) -> EditorAdapterProbe {
        // Start with static capability scoring, then degrade the score when the
        // local machine state makes the advertised automation path unavailable.
        let state = applicationState(bundleID: capabilities.bundleID)
        var notes = capabilities.notes
        var score = automationScore(for: capabilities, installed: state.installed)
        if !state.installed {
            notes.append("Application was not found by Launch Services.")
        }
        if state.running,
           isAXFirstAdapter(capabilities),
           axWindowCount(bundleID: capabilities.bundleID) == 0 {
            // AX-first adapters can be installed and running while still hiding
            // the editor surface behind startup, modal, or focus states.
            notes.append("Application is running but exposes no Accessibility windows; live editor automation is currently unavailable.")
            score = min(score, 20)
        }
        if state.running,
           isAXFirstAdapter(capabilities),
           !axTextAreaAvailable(bundleID: capabilities.bundleID) {
            notes.append("Application is running but no reachable Accessibility text area was found; live editor automation is currently unavailable.")
            score = min(score, 20)
        }
        if capabilities.writeTouchesDiskImmediately {
            notes.append("Writes may affect disk immediately.")
        }
        if capabilities.requiresSnapshotBeforeWrite {
            notes.append("Snapshot required before whole-buffer mutation.")
        }

        return EditorAdapterProbe(
            capabilities: capabilities,
            installed: state.installed,
            running: state.running,
            frontmost: state.frontmost,
            automationScore: score,
            notes: notes
        )
    }

    private static func isAXFirstAdapter(_ capabilities: EditorCapabilities) -> Bool {
        capabilities.notes.contains { $0.localizedCaseInsensitiveContains("AX-first") }
    }

    private static func automationScore(for capabilities: EditorCapabilities, installed: Bool) -> Int {
        // Score is deliberately heuristic. It communicates relative usefulness
        // to agents, not a formal guarantee that every operation will succeed.
        guard installed else { return 0 }
        var score = 0
        if capabilities.canReadWholeBuffer { score += 20 }
        if capabilities.canWriteWholeBuffer { score += 20 }
        if capabilities.canReadSelection { score += 10 }
        if capabilities.canWriteSelection { score += 10 }
        if capabilities.canSetSelectionRange { score += 10 }
        if capabilities.canSave { score += 5 }
        if capabilities.canUndo { score += 5 }
        switch capabilities.recommendedMode {
        case .agentic:
            score += 20
        case .surgical:
            score += 15
        case .document:
            score += 10
        case .selection:
            score += 5
        }
        return min(score, 100)
    }

    private static func applicationState(bundleID: String) -> (installed: Bool, running: Bool, frontmost: Bool) {
#if canImport(AppKit)
        // Launch Services answers "installed"; NSWorkspace answers "running"
        // and "frontmost". Keeping these separate helps diagnose "app exists
        // but is not currently a good automation target."
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
        let runningApplication = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }
        return (installed, runningApplication != nil, runningApplication?.isActive == true)
#else
        _ = bundleID
        return (false, false, false)
#endif
    }

    private static func axWindowCount(bundleID: String) -> Int {
#if canImport(AppKit)
        axWindows(bundleID: bundleID).filter { axRole(of: $0) == kAXWindowRole as String }.count
#else
        _ = bundleID
        return 0
#endif
    }

    private static func axTextAreaAvailable(bundleID: String) -> Bool {
#if canImport(AppKit)
        axWindows(bundleID: bundleID)
            .filter { axRole(of: $0) == kAXWindowRole as String }
            .contains { axContainsTextArea($0) }
#else
        _ = bundleID
        return false
#endif
    }

    private static func axWindows(bundleID: String) -> [AXUIElement] {
#if canImport(AppKit)
        // AX probing is bounded and best-effort. Failure returns no windows
        // rather than throwing because probe is advisory diagnostics.
        guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) else {
            return []
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 1.0)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value)
        guard result == .success,
              let windows = value as? [AXUIElement] else {
            return []
        }
        return windows
#else
        _ = bundleID
        return []
#endif
    }

    private static func axContainsTextArea(_ element: AXUIElement, depth: Int = 0) -> Bool {
#if canImport(AppKit)
        // Mirror AXTextEditorAdapter's bounded traversal so probe and actual
        // operations agree on what "reachable text area" means.
        guard depth <= 10 else { return false }
        let role = axRole(of: element)
        if role == kAXTextAreaRole as String {
            return true
        }
        if shouldSkipAXChildren(for: role) {
            return false
        }
        AXUIElementSetMessagingTimeout(element, 1.0)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
        guard result == .success,
              let children = value as? [AXUIElement] else {
            return false
        }
        return children.prefix(80).contains { axContainsTextArea($0, depth: depth + 1) }
#else
        _ = element
        _ = depth
        return false
#endif
    }

    private static func shouldSkipAXChildren(for role: String?) -> Bool {
#if canImport(AppKit)
        let skippedRoles = Set([
            kAXApplicationRole as String,
            kAXMenuBarRole as String,
            kAXMenuRole as String,
            kAXMenuItemRole as String,
        ])
        return role.map(skippedRoles.contains) ?? false
#else
        _ = role
        return false
#endif
    }

    private static func axRole(of element: AXUIElement) -> String? {
#if canImport(AppKit)
        AXUIElementSetMessagingTimeout(element, 1.0)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value)
        guard result == .success else {
            return nil
        }
        return value as? String
#else
        _ = element
        return nil
#endif
    }
}
