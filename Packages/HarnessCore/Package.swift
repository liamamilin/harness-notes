// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HarnessCore",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "HarnessCore",
            targets: ["HarnessCore"]
        ),
        .executable(
            name: "harness-mcp",
            targets: ["HarnessMCPServer"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "HarnessCore",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "HarnessMCPServer",
            dependencies: ["HarnessCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "HarnessCoreTests",
            dependencies: ["HarnessCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
