// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LyrikaPlatformKit",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "LyrikaPlatformKit", targets: ["LyrikaPlatformKit"]),
        .library(name: "LyrikaAppleMusic", targets: ["LyrikaAppleMusic"]),
        .library(name: "LyrikaSpotifyAppRemote", targets: ["LyrikaSpotifyAppRemote"]),
        .library(name: "LyrikaSpotifyWeb", targets: ["LyrikaSpotifyWeb"]),
        .library(name: "LyrikaSnapshotWriter", targets: ["LyrikaSnapshotWriter"])
    ],
    dependencies: [.package(path: "../LyricsEngineKit")],
    targets: [
        .target(name: "LyrikaPlatformKit", dependencies: ["LyricsEngineKit"]),
        .target(name: "LyrikaAppleMusic", dependencies: ["LyricsEngineKit"]),
        .target(name: "LyrikaSpotifyAppRemote", dependencies: ["LyricsEngineKit"]),
        .target(name: "LyrikaSpotifyWeb", dependencies: ["LyricsEngineKit", "LyrikaPlatformKit"]),
        .target(name: "LyrikaSnapshotWriter", dependencies: ["LyrikaPlatformKit", "LyricsEngineKit"]),
        .testTarget(name: "LyrikaSpotifyWebTests", dependencies: ["LyrikaSpotifyWeb", "LyricsEngineKit"]),
        .testTarget(
            name: "LyrikaPlatformKitTests",
            dependencies: ["LyrikaPlatformKit", "LyrikaSnapshotWriter", "LyrikaSpotifyAppRemote", "LyricsEngineKit"]
        )
    ]
)
