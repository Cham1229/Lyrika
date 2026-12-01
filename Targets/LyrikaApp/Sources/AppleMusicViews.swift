import LyrikaAppleMusic
import LyricsEngineKit
import MusicKit
import SwiftUI
import UIKit

@MainActor
struct AppleMusicAccessRow: View {
    let source: AppleMusicPlayback
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch source.authorization {
        case .authorized:
            LabeledContent("Apple Music", value: "已授权")
        case .notDetermined:
            Button("连接 Apple Music") {
                Task { await source.requestAuthorization() }
            }
            .disabled(source.requestingAuthorization)
        case .denied:
            Text("允许访问 Apple Music 后即可同步歌曲信息和歌词。")
                .foregroundStyle(.secondary)
            Button("打开系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .restricted:
            Text("此设备限制了 Apple Music 访问。")
                .foregroundStyle(.secondary)
        @unknown default:
            Text("Apple Music 权限不可用。")
                .foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct AppleMusicSettingsView: View {
    let state: AppState

    var body: some View {
        Form {
            Section("连接音乐") {
                AppleMusicAccessRow(source: state.appleMusic)
                if state.selectedSource != .appleMusic {
                    Button("使用 Apple Music", systemImage: "music.note") {
                        Task { await state.selectPlaybackSource(.appleMusic) }
                    }
                    .disabled(state.isSwitchingSource)
                }
                NavigationLink("Spotify") {
                    SpotifyConnectionSettingsView(state: state)
                }
            }
            Section("实时活动") {
                LiveActivityPermissionRow(enabled: state.appleMusic.activitiesEnabled)
            }
            Section("歌词来源") {
                NavigationLink("自定义 HTTPS 歌词源") {
                    CustomHTTPProviderSettingsView()
                }
            }
            GlobalLyricsDelaySettingsSection(state: state)
            LyricsSearchSettingsSection(state: state)
        }
        .navigationTitle("设置")
    }
}

@MainActor
struct SpotifyConnectionSettingsView: View {
    let state: AppState

    var body: some View {
        SpotifyQuickModeSettingsView(
            playback: state.spotifyQuick,
            isSelected: state.selectedSource == .spotifyAppRemote,
            selectQuickMode: {
                Task { await state.selectPlaybackSource(.spotifyAppRemote) }
            }
        ) {
            SpotifyWebSettingsView(playback: state.spotifyWeb) {
                await state.selectPlaybackSource(.spotifyWeb)
            }
        }
    }
}

struct LiveActivityPermissionRow: View {
    let enabled: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        LabeledContent("实时活动权限", value: enabled ? "已开启" : "未开启")
        if !enabled {
            Button("打开系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }
}

@MainActor
struct AppleMusicControls: View {
    let source: AppleMusicPlayback
    let playback: PlaybackState
    let track: LyricsEngineKit.MusicTrack

    var body: some View {
        HStack(spacing: 24) {
            control("上一首", icon: "backward.fill", command: .previous)
            control(
                playback.isPlaying ? "暂停" : "播放",
                icon: playback.isPlaying ? "pause.fill" : "play.fill", command: .togglePlayback
            )
            .disabled(playback.status != .playing && playback.status != .paused)
            control("下一首", icon: "forward.fill", command: .next)
        }
        .buttonStyle(.borderless)
        .disabled(source.runningCommand)
        if source.commandFailed {
            Text("Apple Music 未能完成播放操作。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func control(_ title: String, icon: String, command: AppleMusicPlayback.Command) -> some View {
        Button {
            Task { await source.run(command, for: track) }
        } label: {
            Label(title, systemImage: icon).labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
    }
}

struct PlaybackArtwork: View {
    let url: URL?
    let localImage: UIImage?

    var body: some View {
        Group {
            if let localImage {
                Image(uiImage: localImage).resizable().scaledToFill()
            } else if let url {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    placeholder
                }
            } else {
                placeholder
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private var placeholder: some View {
        Color.secondary.opacity(0.12).overlay {
            Image(systemName: "music.note").foregroundStyle(.secondary)
        }
    }
}
