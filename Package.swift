// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sade",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Sade"),
        .testTarget(name: "SadeTests", dependencies: ["Sade"])
    ]
)
