// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Loft",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "LoftCore",
            targets: ["LoftCore"]
        ),
        .executable(
            name: "LoftApp",
            targets: ["LoftApp"]
        ),
        .executable(
            name: "loft",
            targets: ["LoftCLI"]
        )
    ],
    targets: [
        .target(
            name: "LoftCore",
            path: "Sources/LoftCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "LoftApp",
            dependencies: ["LoftCore"],
            path: "Sources/LoftApp",
            exclude: ["Resources"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "LoftCLI",
            dependencies: ["LoftCore"],
            path: "Sources/LoftCLI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "LoftCoreTests",
            dependencies: ["LoftCore"],
            path: "Tests/LoftCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "LoftIntegrationTests",
            dependencies: ["LoftCore"],
            path: "Tests/LoftIntegrationTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "LoftE2ETests",
            dependencies: ["LoftCore"],
            path: "Tests/LoftE2ETests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
