// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LyricsEngineKit",
    platforms: [.iOS(.v17)],
    products: [.library(name: "LyricsEngineKit", targets: ["LyricsEngineKit"])],
    targets: [
        .systemLibrary(name: "CZlib"),
        .target(name: "LyricsEngineKit", dependencies: ["CZlib"], resources: [.copy("Resources/lyrics-config.v1.json")]),
        .testTarget(
            name: "LyricsEngineKitTests",
            dependencies: ["LyricsEngineKit"],
            resources: [.copy("Fixtures/remote-policy.json")]
        )
    ]
)
