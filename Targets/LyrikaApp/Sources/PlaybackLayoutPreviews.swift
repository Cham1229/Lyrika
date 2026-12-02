#if DEBUG
import LyricsEngineKit
import LyrikaPlatformKit
import SwiftUI
import UIKit

private let sampleLyrics = Lyrics(format: .ttml, lines: [
    LyricsLine(index: 0, startTime: 0, text: "晨光落在窗边"),
    LyricsLine(
        index: 1, startTime: 4, endTime: 8, text: "风从街角经过",
        inlineSegments: [
            InlineTimeSegment(charStart: 0, charEnd: 1, startTime: 4, duration: 1),
            InlineTimeSegment(charStart: 1, charEnd: 4, startTime: 5, duration: 1.5),
            InlineTimeSegment(charStart: 4, charEnd: 6, startTime: 6.5, duration: 1.5),
        ],
        translations: ["en": "A breeze drifts past the corner."]
    ),
    LyricsLine(index: 2, startTime: 8, text: "脚步跟着天亮"),
])

#Preview("首页 · 离线示例") {
    OfflinePlaybackPreview()
}

@MainActor
private struct OfflinePlaybackPreview: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    PlaybackSourceBanner(source: "Apple Music", status: "未在播放", symbol: "pause.circle")
                    HomeSurfacePreviews(
                        title: "晨光", line: "风从街角经过", detail: "脚步跟着天亮",
                        image: nil, isOffline: true, activitiesEnabled: false
                    )
                }
                .padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Lyrika")
            .safeAreaInset(edge: .bottom) {
                MiniPlaybackBar(title: "未在播放", artist: nil, image: nil, openLyrics: {}) {
                    PlaybackTransportButtons(isPlaying: false, command: nil)
                } source: {
                    Image(systemName: "music.note").frame(width: 44, height: 44)
                }
            }
        }
    }
}

#Preview("全屏 · 逐字与译文") {
    FullscreenLyricsPreview()
}

#Preview("全屏 · 大字") {
    FullscreenLyricsPreview()
        .dynamicTypeSize(.accessibility2)
}

#Preview("全屏 · 等待同步") {
    FullscreenPlaybackLayout(
        title: "Apple Music", artist: nil, image: nil, palette: .fallback,
        showsTranslations: .constant(true), close: {}, search: nil
    ) {
        EmptyView()
    } lyrics: {
        ProgressView("正在同步播放状态")
    } transport: {
        PlaybackTransportButtons(isPlaying: false, prominent: true, command: nil)
    }
}

#Preview("设置 · 全屏歌词") {
    FullscreenSettingsPreview()
}

@MainActor
private struct FullscreenSettingsPreview: View {
    @State private var defaults = previewDefaults()

    var body: some View {
        NavigationStack {
            Form {
                FullscreenLyricsSettingsSection()
            }
            .navigationTitle("设置")
        }
        .defaultAppStorage(defaults)
    }
}

@MainActor
enum PlaybackLayoutFixture: String, View {
    case home, fullscreen, settings

    static var launchFixture: Self? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--playback-layout-fixture"),
              arguments.indices.contains(index + 1) else { return nil }
        return Self(rawValue: arguments[index + 1])
    }

    var body: some View {
        switch self {
        case .home: OfflinePlaybackPreview()
        case .fullscreen: FullscreenLyricsPreview()
        case .settings: FullscreenSettingsPreview()
        }
    }
}

@MainActor
struct PlaybackStateFixture: View {
    @State private var state = AppState(
        coordinator: PlaybackCoordinator(), acceptanceLogger: AcceptanceLogger(), initialSource: .spotifyWeb
    )

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains("--playback-state-fixture")
    }

    var body: some View {
        PlaybackHomeView(state: state, observesSystemPlayback: false)
            .safeAreaInset(edge: .top) {
                Button("报告空闲播放器") {
                    Task {
                        let connection = await state.coordinator.connection
                        await state.coordinator.receive(.idle(observedAt: Date()), from: connection)
                    }
                }
                .accessibilityIdentifier("report-idle-playback")
            }
            .task {
                await state.coordinator.selectSource(.spotifyWeb)
                await state.observePlayback()
            }
    }
}

@MainActor
private struct FullscreenLyricsPreview: View {
    @State private var translations = true
    private static let artwork = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48)).image { context in
        UIColor(red: 0.50, green: 0.20, blue: 0.33, alpha: 1).setFill()
        context.cgContext.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
        UIColor(red: 0.92, green: 0.44, blue: 0.30, alpha: 1).setFill()
        context.cgContext.fillEllipse(in: CGRect(x: 9, y: 9, width: 30, height: 30))
    }
    private static let palette = PlaybackPalette.from(artwork)

    var body: some View {
        FullscreenPlaybackLayout(
            title: "晨光", artist: "Lyrika", image: Self.artwork, palette: Self.palette,
            showsTranslations: $translations, close: {}, search: {}
        ) {
            Image(systemName: "heart")
            Image(systemName: "ellipsis.circle")
        } lyrics: {
            FullScreenLyricsView(
                lyrics: sampleLyrics, effectiveTime: 5.5, showsTranslations: translations,
                accent: Self.palette.accent, foreground: .white
            )
        } transport: {
            PlaybackTransportButtons(isPlaying: true, prominent: true, command: { _ in })
        }
    }
}

private func previewDefaults() -> UserDefaults {
    UserDefaults(suiteName: "lyrika.preview.\(UUID().uuidString)") ?? .standard
}
#endif
