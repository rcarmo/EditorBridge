import Foundation

// Small async wrapper around native AppleScript execution. Keeping script
// execution in one place makes it easier to normalize AppleScript errors and
// keep adapters from launching external script interpreters.
public struct AppleScriptRunner: Sendable {
    public init() {}

    public func run(_ source: String) async throws -> String {
        try Self.runSynchronously(source)
    }

    static func runSynchronously(_ source: String) throws -> String {
#if os(macOS)
        guard let script = NSAppleScript(source: source) else {
            throw EditorBridgeError.scriptFailed("Could not compile AppleScript")
        }

        var errorInfo: NSDictionary?
        let result = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            throw EditorBridgeError.scriptFailed(Self.errorMessage(from: errorInfo))
        }

        return result.stringValue?.trimmingCharacters(in: .newlines) ?? ""
#else
        _ = source
        throw EditorBridgeError.scriptFailed("AppleScript is only available on macOS")
#endif
    }

#if os(macOS)
    private static func errorMessage(from errorInfo: NSDictionary) -> String {
        if let message = errorInfo[NSAppleScript.errorMessage] as? String,
           !message.isEmpty {
            return message
        }
        if let number = errorInfo[NSAppleScript.errorNumber] {
            return "AppleScript failed with error \(number)"
        }
        return errorInfo.description
    }
#endif
}

public func appleScriptStringLiteral(_ text: String) -> String {
    // AppleScript string escaping is awkward around quotes. Split on quotes and
    // rejoin with AppleScript's quote constant so arbitrary editor text can be
    // assigned without terminating the generated script.
    if text.isEmpty {
        return "\"\""
    }

    let pieces = text.split(separator: "\"", omittingEmptySubsequences: false).map { piece in
        "\"\(piece.replacingOccurrences(of: "\\", with: "\\\\"))\""
    }

    return pieces.joined(separator: " & quote & ")
}
