// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SimpleMacAI",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "SimpleMacAI", path: "Sources/SimpleMacAI"),
        .testTarget(name: "SimpleMacAITests", dependencies: ["SimpleMacAI"], path: "Tests/SimpleMacAITests"),
    ]
)
