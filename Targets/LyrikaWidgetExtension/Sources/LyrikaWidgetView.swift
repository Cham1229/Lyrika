import AppIntents
import Foundation
import LyricsEngineKit
import LyrikaPlatformKit
import SwiftUI
import UIKit
import WidgetKit

struct LyrikaWidgetView: View {
    let entry: LyrikaWidgetEntry
    let showsPlaybackControls: Bool

    @Environment(\.widgetFamily) private var family
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var content: WidgetPlaybackContent { entry.content }
    private var options: LyrikaWidgetOptions { entry.options }
    private var artwork: UIImage? { content.artworkJPEG.flatMap { UIImage(data: $0) } }
    private var trackMotion: Animation? { options.animatesTrackChanges && !reduceMotion ? .easeInOut(duration: 0.28) : nil }

    var body: some View {
        let image = artwork
        let palette = WidgetThemePalette(theme: options.theme)
        GeometryReader { container in
            let size = container.size
            if family == .systemMedium || family == .systemExtraLarge {
                HStack(spacing: 14) {
                    cover(image, available: min(size.width * 0.42, size.height))
                    details
                }
            } else {
                VStack(spacing: 7) {
                    cover(image, available: min(size.width, max(24, size.height - reservedHeight)))
                    details
                }
            }
        }
        .foregroundStyle(showsBackground ? palette.foreground : Color.primary)
        .containerBackground(for: .widget) {
            WidgetBackdrop(palette: palette, artwork: image)
        }
        .widgetURL(destination)
    }

    private var reservedHeight: CGFloat {
        if showsPlaybackControls {
            let base: CGFloat = family == .systemSmall ? 72 : 96
            return base + (content.isReconnecting || entry.showsPremiumNotice ? 17 : 0)
        }
        let lyricsHeight: CGFloat = family == .systemSmall ? 59 : 152
        let base: CGFloat = options.showsLyrics ? lyricsHeight : 43
        let translation: CGFloat = options.showsLyrics && options.showsTranslation ? 14 : 0
        return base + translation + (content.isReconnecting ? 14 : 0)
    }

    private var destination: URL? {
        if content.isReconnecting {
            let source = content.track?.platform == .appleMusic ? "apple_music" : "spotify"
            return URL(string: "lyrika://player/reconnect?source=\(source)")
        }
        return URL(string: "lyrika://fullscreen")
    }

    private func cover(_ image: UIImage?, available: CGFloat) -> some View {
        let artwork = WidgetArtwork(image: image, style: options.artworkStyle, available: available)
            .id(content.playbackGeneration)
            .transition(trackMotion == nil ? .identity : .opacity)
            .animation(trackMotion, value: content.playbackGeneration)

        return Group {
            if content.isReconnecting {
                artwork
                    .accessibilityLabel("点击重新连接")
            } else {
                Button(intent: refreshIntent) { artwork }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新当前曲目")
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                trackHeading
                    .id(content.playbackGeneration)
                    .transition(trackMotion == nil ? .identity : .opacity)
                    .animation(trackMotion, value: content.playbackGeneration)
                Spacer(minLength: 0)
                if options.showsRefreshButton {
                    Button(intent: refreshIntent) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 29, height: 29)
                            .background(Color.primary.opacity(0.09), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新")
                }
            }
            if content.isReconnecting {
                status(String(localized: "重连中 · 点击重新连接"))
            } else if entry.showsPremiumNotice && showsPlaybackControls {
                status(String(localized: "Spotify 播控需要 Premium"))
            }
            if options.showsLyrics {
                lyricDisplay
            }
            if showsPlaybackControls {
                Spacer(minLength: 0)
                transport
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: showsPlaybackControls ? .topLeading : .center)
    }

    private var trackHeading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(content.track?.title ?? "Lyrika")
                .font(family == .systemSmall ? .subheadline.weight(.semibold) : .headline)
                .lineLimit(1)
            if let artist = content.track?.artist, !artist.isEmpty {
                Text(artist)
                    .font(.caption2)
                    .opacity(0.74)
                    .lineLimit(1)
            } else if !options.showsLyrics {
                status(content.lyrics == .idle ? String(localized: "未在播放") : String(localized: "打开 Lyrika 同步"))
            }
        }
    }

    @ViewBuilder
    private var lyricDisplay: some View {
        switch content.lyrics {
        case let .lines(lines):
            VStack(alignment: .leading, spacing: family == .systemSmall ? 1 : 3) {
                ForEach(lines.indices, id: \.self) { index in
                    let line = lines[index]
                    Text(line.text)
                        .font(index == 0 ? .subheadline.weight(.semibold) : .caption)
                        .opacity(index == 0 ? 1 : 0.72)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let translation = line.translation {
                        status(translation)
                    }
                }
            }
        case .noSnapshot: status(String(localized: "打开 Lyrika 同步歌词"))
        case .idle: status(String(localized: "未在播放"))
        case .loading: status(String(localized: "歌词加载中"))
        case .waitingForLyrics: status(String(localized: "等待歌词开始"))
        case .noSynchronizedLyrics: status(String(localized: "暂无匹配歌词"))
        case .instrumental: status(String(localized: "纯音乐"))
        case .unavailableLyrics: status(String(localized: "歌词加载失败"))
        }
    }

    private func status(_ message: String) -> some View {
        Text(message)
            .font(.caption2)
            .opacity(0.76)
            .lineLimit(1)
    }

    private var transport: some View {
        HStack(spacing: family == .systemSmall ? 4 : 14) {
            transportButton(.prev, symbol: "backward.fill", title: String(localized: "上一曲"))
            transportButton(.playPause, symbol: content.isPlaying ? "pause.fill" : "play.fill",
                            title: content.isPlaying ? String(localized: "暂停") : String(localized: "播放"))
            transportButton(.next, symbol: "forward.fill", title: String(localized: "下一曲"))
        }
        .frame(maxWidth: .infinity)
        .disabled(content.track == nil || content.isReconnecting)
        .opacity(content.track == nil || content.isReconnecting ? 0.45 : 1)
    }

    private func transportButton(_ action: ButtonAction, symbol: String, title: String) -> some View {
        Button(intent: MusicActionAppIntent(action: action, fromLiveActivity: false)) {
            Image(systemName: symbol)
                .font(.system(size: family == .systemSmall ? 12 : 16, weight: .semibold))
                .frame(maxWidth: family == .systemSmall ? 34 : 44)
                .frame(height: family == .systemSmall ? 28 : 36)
                .background(Color.primary.opacity(0.09), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var refreshIntent: WidgetRefreshAppIntent {
        WidgetRefreshAppIntent(random: Int.random(in: 0...Int(Int32.max)))
    }
}
