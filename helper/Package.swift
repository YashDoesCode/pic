// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "pipHelper",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "PipCore", targets: ["PipCore"]),
        .executable(name: "pip Helper", targets: ["PipHelper"]),
    ],
    targets: [
        .target(
            name: "PipCore",
            path: "Sources/PipCore"
        ),
        .executableTarget(
            name: "PipHelper",
            dependencies: ["PipCore"],
            path: "Sources/PipHelper"
        ),
        .testTarget(
            name: "PipCoreTests",
            dependencies: ["PipCore"],
            path: "Tests/PipCoreTests"
        ),
    ]
)
