// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LyricsEngineKit",
    platforms: [.iOS(.v17)],
    products: [.library(name: "LyricsEngineKit", targets: ["LyricsEngineKit"])],
    targets: [
        .target(name: "LyricsEngineKit"),
        .testTarget(name: "LyricsEngineKitTests", dependencies: ["LyricsEngineKit"])
    ]
)
