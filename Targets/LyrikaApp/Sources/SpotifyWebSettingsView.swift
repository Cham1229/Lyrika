import LyrikaSpotifyWeb
import SwiftUI

@MainActor
struct SpotifyWebSettingsView: View {
    let state: AppState
    @State private var clientID = ""

    var body: some View {
        let playback = state.spotifyWebStatus
        Form {
            Section {
                TextField("Client ID", text: $clientID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                LabeledContent("Redirect URI") {
                    Text(SpotifyWebSession.redirectURI)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                Link("打开 Spotify 开发者控制台", destination: URL(string: "https://developer.spotify.com/dashboard")!)
            } header: {
                Text("Spotify 开发者应用")
            } footer: {
                Text("在个人 Spotify 应用中登记此 Redirect URI，再用 Client ID 连接。开发模式要求应用所有者拥有 Spotify Premium。")
            }
            Section("连接状态") {
                if let connectedClientID = playback.clientID {
                    LabeledContent("已授权") {
                        Text(connectedClientID).lineLimit(1).truncationMode(.middle)
                    }
                    Button("使用完整模式") { Task { await state.selectPlaybackSource(.spotifyWeb) } }
                    Button("断开授权", role: .destructive) { Task { await state.disconnectSpotifyWeb() } }
                }
                Button(playback.clientID == nil ? "连接 Spotify" : "重新授权") {
                    Task { await state.authorizeSpotifyWeb(clientID: clientID) }
                }
                .disabled(clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || playback.isAuthorizing)
                if playback.isAuthorizing { ProgressView("正在等待 Spotify 授权") }
                if let status = playback.settingsMessage ?? playback.statusMessage {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Spotify 完整模式")
        .task {
            await state.loadSpotifyWebConnection()
            if clientID.isEmpty, let saved = state.spotifyWebStatus.clientID { clientID = saved }
        }
    }
}
