// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tether",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic: task model, Claude hook event handling, hook installer.
        .target(name: "TetherCore", path: "Sources/TetherCore"),
        // The always-on-top overlay app.
        .executableTarget(name: "Tether", dependencies: ["TetherCore"], path: "Sources/Tether"),
        .testTarget(name: "TetherCoreTests", dependencies: ["TetherCore"], path: "Tests/TetherCoreTests"),
    ]
)
