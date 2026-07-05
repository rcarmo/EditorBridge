import EditorBridgeMCPKit
import Foundation

do {
    let options = try EditorBridgeMCPCommandLineOptions(arguments: Array(CommandLine.arguments.dropFirst()))
    let environment = ProcessInfo.processInfo.environment
    let enabledToolNames = environment["EDITORBRIDGE_ENABLED_TOOLS"].flatMap(EditorBridgeMCPEnvironment.toolNameSet)
    let directToolNames = environment["EDITORBRIDGE_DIRECT_TOOLS"].flatMap(EditorBridgeMCPEnvironment.toolNameSet)
    let skillsDirectory = environment["EDITORBRIDGE_SKILLS_DIR"].flatMap { value in
        value.isEmpty ? nil : URL(fileURLWithPath: value, isDirectory: true)
    }
    let server = EditorBridgeMCPServer(
        enabledToolNames: enabledToolNames,
        skillsDirectory: skillsDirectory,
        directToolNames: directToolNames
    )

    if let port = options.port {
        try await server.runTCP(host: options.host, port: port)
    } else {
        await server.run()
    }
} catch {
    FileHandle.standardError.write(Data("editorbridge-mcp: \(error.localizedDescription)\n".utf8))
    Foundation.exit(1)
}

private enum EditorBridgeMCPEnvironment {
    static func toolNameSet(_ value: String) -> Set<String>? {
        let names = value
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return names.isEmpty ? nil : Set(names)
    }
}

private struct EditorBridgeMCPCommandLineOptions {
    var host = "127.0.0.1"
    var port: UInt16?

    init(arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--host":
                index += 1
                guard index < arguments.count else {
                    throw CommandLineError.missingValue("--host")
                }
                host = arguments[index]

            case "--port", "-p":
                index += 1
                guard index < arguments.count else {
                    throw CommandLineError.missingValue(arguments[index - 1])
                }
                guard let parsed = UInt16(arguments[index]) else {
                    throw CommandLineError.invalidPort(arguments[index])
                }
                port = parsed

            case "--tcp":
                break

            default:
                throw CommandLineError.unknownArgument(arguments[index])
            }
            index += 1
        }
    }
}

private enum CommandLineError: Error, LocalizedError {
    case missingValue(String)
    case invalidPort(String)
    case unknownArgument(String)

    var errorDescription: String? {
        switch self {
        case .missingValue(let argument):
            return "missing value for \(argument)"
        case .invalidPort(let value):
            return "invalid port: \(value)"
        case .unknownArgument(let argument):
            return "unknown argument: \(argument)"
        }
    }
}
