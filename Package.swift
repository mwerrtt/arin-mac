// swift-tools-version: 5.9
import PackageDescription

// Include approved designs during the interactive home preview.
let previews = ["scan", "results", "map", "protection", "history", "expert"]
    .map { Resource.copy("docs/concepts/\($0)-dark.png") }

let package = Package(
    name: "Arin",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Arin", path: ".",
            exclude: ["Sources/Sade", "Tests", "scripts", "dist", "LICENSE", "README.md",
                      "PLAN.md", "SECURITY.md", "CONTRIBUTING.md", "docs/preview.png", "docs/concepts/A.png", "docs/concepts/B.png",
                      "docs/concepts/C.png", "docs/concepts/A2.png", "docs/concepts/A2-dark.png",
                      "docs/concepts/biz-settings-dark.png", "docs/concepts/menu-dark.png", "docs/concepts/v0.2.0", "docs/architecture", "docs/readme"],
            sources: ["Sources/Arin"],
            resources: [.copy("Resources/Biz.png"), .copy("Resources/Bee"), .copy("Resources/Honey"), .copy("Resources/HistoryBee.png")] + previews
        ),
        .testTarget(name: "ArinTests", dependencies: ["Arin"]),
        .executableTarget(name: "Sade"),
        .testTarget(name: "SadeTests", dependencies: ["Sade"])
    ]
)
