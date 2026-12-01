import LyrikaSpotifyAppRemote
import SwiftUI

@MainActor
struct SpotifyQuickModeSettingsView<FullMode: View>: View {
    let playback: SpotifyAppRemotePlayback
    let isSelected: Bool
    let selectQuickMode: () -> Void
    @ViewBuilder let fullMode: () -> FullMode

    var body: some View {
        Form {
            Section("客户端连接") {
                Button("快捷模式", systemImage: "bolt") { selectQuickMode() }
                    .disabled(isSelected || playback.availability != .available)
                if isSelected || playback.availability != .available {
                    SpotifyQuickModeStatusRow(playback: playback)
                }
            }
            Section {
                NavigationLink("完整模式") { fullMode() }
            }
        }
        .navigationTitle("Spotify")
    }
}

@MainActor
struct SpotifyQuickModeStatusRow: View {
    let playback: SpotifyAppRemotePlayback

    var body: some View {
        switch playback.availability {
        case .spotifyNotInstalled:
            Text("未安装 Spotify，可使用完整模式").foregroundStyle(.secondary)
        case .missingClientID:
            Text("此版本未配置 Spotify 快捷模式的 Client ID").foregroundStyle(.secondary)
        case .available:
            switch playback.status {
            case .idle:
                Text("Spotify 未连接").foregroundStyle(.secondary)
            case .authorizing:
                ProgressView("正在授权 Spotify")
            case .connecting:
                ProgressView("正在连接 Spotify")
            case .connected:
                Label("Spotify 已连接", systemImage: "checkmark.circle")
            case .reconnecting:
                HStack {
                    Text("Spotify 重连中").foregroundStyle(.secondary)
                    Spacer()
                    Button("重连") { playback.retry() }
                }
            case .needsAuthorization:
                Button("重新授权 Spotify") { playback.retry() }
            }
        }
    }
}
