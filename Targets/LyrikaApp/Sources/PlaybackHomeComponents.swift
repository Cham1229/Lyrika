import SwiftUI
import UIKit

struct PlaybackSourceBanner: View {
    let source: String
    let status: String
    let symbol: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var chooseSpotify: (() -> Void)? = nil
    var skip: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(.primary.opacity(0.07), in: .circle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(source).font(.headline)
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("home-playback-status")
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.bordered)
            }
            if let chooseSpotify {
                Button("连接 Spotify", action: chooseSpotify).buttonStyle(.bordered)
            }
            if let skip {
                Button("暂时跳过", action: skip)
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }
}

struct HomeSurfacePreviews: View {
    let title: String
    let line: String
    let detail: String?
    let image: UIImage?
    let isOffline: Bool
    let activitiesEnabled: Bool
    var floatingLyrics: FloatingLyricsPiPManager? = nil
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("载体预览").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(isOffline ? "离线示例" : "随当前播放更新")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            surface("实时活动", icon: "lock") {
                lockScreen
                if !activitiesEnabled {
                    Button("在系统设置中开启权限", systemImage: "arrow.up.right") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }
            surface("桌面小组件", icon: "square.grid.2x2") {
                widget
            }
            surface("悬浮歌词窗", icon: "pip") {
                floatingWindow
                if let floatingLyrics {
                    FloatingLyricsPiPToggle(manager: floatingLyrics)
                    if let message = floatingLyrics.statusMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func surface<Content: View>(
        _ name: String, icon: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(name, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
    }

    private var lockScreen: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "waveform")
                    .foregroundStyle(PlaybackPalette.fallback.accent)
                    .accessibilityHidden(true)
                Text(line).lineLimit(1)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.black, in: .capsule)
            .accessibilityHidden(true)

            HStack(alignment: .center, spacing: 10) {
                PlaybackArtwork(image: image, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.78))
                    Text(line).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(9)
            .background(.white.opacity(0.13), in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .combine)
        }
        .padding(12)
        .foregroundStyle(.white)
        .background {
            LinearGradient(
                colors: [Color(red: 0.12, green: 0.25, blue: 0.24), Color(red: 0.08, green: 0.11, blue: 0.16)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
        .clipShape(.rect(cornerRadius: 14))
    }

    private var widget: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(.black.opacity(0.30))
                Circle().strokeBorder(.white.opacity(0.20), lineWidth: 1).padding(6)
                Circle().strokeBorder(.white.opacity(0.20), lineWidth: 1).padding(12)
                PlaybackArtwork(image: image, size: 30).clipShape(.circle)
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.78))
                Text(line).font(.subheadline.weight(.semibold)).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .foregroundStyle(.white)
        .background(Color(red: 0.19, green: 0.19, blue: 0.32), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private var floatingWindow: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.title3.weight(.medium))
                .foregroundStyle(PlaybackPalette.fallback.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(line).font(.subheadline.weight(.semibold)).lineLimit(2)
                if let detail {
                    Text(detail).font(.caption).foregroundStyle(.white.opacity(0.78)).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .foregroundStyle(.white)
        .background(Color(red: 0.10, green: 0.12, blue: 0.15), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct MiniPlaybackBar<Transport: View, Source: View>: View {
    let title: String
    let artist: String?
    let image: UIImage?
    let openLyrics: () -> Void
    @ViewBuilder let controls: () -> Transport
    @ViewBuilder let source: () -> Source
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                stackedBar
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        trackButton.frame(minWidth: 120, idealWidth: 136)
                        controls()
                        source()
                    }
                    stackedBar
                }
            }
        }
        .padding(10)
        .background(.regularMaterial, in: .rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.10)) }
        .frame(maxWidth: 620)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }

    private var stackedBar: some View {
        VStack(alignment: .leading, spacing: 3) {
            trackButton
            HStack {
                Spacer(minLength: 0)
                controls()
                Spacer(minLength: 0)
                source()
            }
        }
    }

    private var trackButton: some View {
        Button(action: openLyrics) {
            HStack(spacing: 9) {
                PlaybackArtwork(image: image, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold)).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    HStack(spacing: 4) {
                        Text(artist ?? String(localized: "打开全屏歌词")).lineLimit(1)
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开全屏歌词")
        .accessibilityIdentifier("open-fullscreen-lyrics")
    }
}
