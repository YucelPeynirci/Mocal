// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mocal",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Mocal", path: "Sources/Mocal"),
        .testTarget(name: "MocalTests", dependencies: ["Mocal"], path: "Tests/MocalTests"),
    ]
)
