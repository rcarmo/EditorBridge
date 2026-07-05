// swift-tools-version: 6.2

import PackageDescription

let strictConcurrencySettings: [SwiftSetting] = [
    .unsafeFlags(["-strict-concurrency=complete"]),
]

let package = Package(
    name: "EditorBridge",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "EditorBridgeKit",
            targets: ["EditorBridgeKit"]
        ),
        .library(
            name: "EditorBridgeMCPKit",
            targets: ["EditorBridgeMCPKit"]
        ),
        .executable(
            name: "editorbridge-mcp",
            targets: ["EditorBridgeMCP"]
        ),
        .executable(
            name: "editorbridge-app",
            targets: ["EditorBridgeApp"]
        ),
    ],
    targets: [
        .target(
            name: "EditorBridgeKit",
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "EditorBridgeMCPKit",
            dependencies: [
                "EditorBridgeKit",
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .executableTarget(
            name: "EditorBridgeMCP",
            dependencies: [
                "EditorBridgeMCPKit",
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .executableTarget(
            name: "EditorBridgeApp",
            dependencies: [
                "EditorBridgeKit",
                "EditorBridgeMCPKit",
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "EditorBridgeKitTests",
            dependencies: ["EditorBridgeKit"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "EditorBridgeMCPKitTests",
            dependencies: ["EditorBridgeMCPKit", "EditorBridgeKit"],
            swiftSettings: strictConcurrencySettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
