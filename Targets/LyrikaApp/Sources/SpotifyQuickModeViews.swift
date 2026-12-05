import LyrikaSpotifyAppRemote
import SwiftUI

@MainActor
struct SpotifyQuickModeSettingsView<FullMode: View>: View {
    let state: AppState
    let isSelected: Bool
    let selectQuickMode: () -> Void
    @ViewBuilder let fullMode: () -> FullMode

    var body: some View {
        Form {
            Section("客户端连接") {
                Button("快捷模式", systemImage: "bolt") { selectQuickMode() }
                    .disabled(isSelected || state.spotifyQuickStatus.availability != .available)
                if isSelected || state.spotifyQuickStatus.availability != .available {
                    SpotifyQuickModeStatusRow(state: state)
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
    let state: AppState

    var body: some View {
        let connection = state.spotifyQuickStatus
        switch connection.availability {
        case .spotifyNotInstalled:
            Text("未安装 Spotify，可使用完整模式").foregroundStyle(.secondary)
        case .missingClientID:
            Text("此版本未配置 Spotify 快捷模式的 Client ID").foregroundStyle(.secondary)
        case .available:
            switch connection.status {
            case .idle:
                Text("Spotify 未连接").foregroundStyle(.secondary)
            case .authorizing:
                ProgressView("等待 Spotify 返回授权结果")
            case .connecting:
                ProgressView("正在连接 Spotify")
            case .connected:
                Label("Spotify 已连接", systemImage: "checkmark.circle")
            case .reconnecting:
                HStack {
                    Text("Spotify 重连中").foregroundStyle(.secondary)
                    Spacer()
                    Button("重连", action: state.retrySpotifyQuickMode)
                }
            case .needsAuthorization, .authorizationTimedOut:
                if connection.status == .authorizationTimedOut {
                    Text("等待 Spotify 授权回调超时。请确认快捷模式回调地址已登记：lyrika-spotify-sdk://callback")
                } else {
                    Text("未取得 Spotify 授权，请重试。")
                }
                Button("重新授权 Spotify", action: state.retrySpotifyQuickMode)
            }
        }
    }
}
