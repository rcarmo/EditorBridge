// swift-tools-version: 6.2

import PackageDescription

let strictConcurrencySettings: [SwiftSetting] = [
    .unsafeFlags(["-strict-concurrency=complete"]),
]

let package = Package(
    name: "EditorBridgePiSwiftIntegration",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "EditorBridgePiSwiftTools",
            targets: ["EditorBridgePiSwiftTools"]
        ),
        .library(
            name: "EditorBridgePiSwiftToolPlugin",
            type: .dynamic,
            targets: ["EditorBridgePiSwiftToolPlugin"]
        ),
    ],
    dependencies: [
        .package(path: "../.."),
        .package(path: "../../../PiSwift"),
    ],
    targets: [
        .target(
            name: "EditorBridgePiSwiftTools",
            dependencies: [
                .product(name: "EditorBridgeKit", package: "EditorBridge"),
                .product(name: "PiExtensionSDK", package: "PiSwift"),
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "EditorBridgePiSwiftToolPlugin",
            dependencies: [
                "EditorBridgePiSwiftTools",
                .product(name: "PiExtensionSDK", package: "PiSwift"),
            ],
            swiftSettings: strictConcurrencySettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
