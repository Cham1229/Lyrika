import LyrikaPlatformKit
import MusicKit
import SwiftUI
import UIKit

@MainActor
struct AppleMusicAccessRow: View {
    let state: AppState
    @Environment(\.openURL) private var openURL

    var body: some View {
        switch state.appleMusicStatus.authorization {
        case .authorized:
            LabeledContent("Apple Music", value: String(localized: "已授权"))
        case .notDetermined:
            Button("连接 Apple Music") {
                Task { await state.requestAppleMusicAuthorization() }
            }
            .disabled(state.appleMusicStatus.requestingAuthorization)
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
struct PlaybackSettingsView: View {
    let state: AppState

    var body: some View {
        Form {
            FullscreenLyricsSettingsSection()
            LyricsLanguageSettingsSection()
            Section {
                NavigationLink {
                    AppleMusicConnectionSettingsView(state: state)
                } label: {
                    sourceRow("Apple Music", icon: "music.note", selected: state.selectedSource == .appleMusic,
                              detail: state.appleMusicStatus.isAuthorized ? String(localized: "已授权") : String(localized: "待连接"))
                }
                NavigationLink {
                    SpotifyConnectionSettingsView(state: state)
                } label: {
                    let selected = state.selectedSource != .appleMusic
                    sourceRow("Spotify", icon: "speaker.wave.2", selected: selected,
                              detail: selected ? state.selectedSource.title : String(localized: "选择连接方式"))
                }
            } header: {
                Text("连接音乐")
            }
            Section("歌词载体") {
                LiveActivityPermissionRow(enabled: state.surfaces.liveActivity.systemAllowsActivities)
                NavigationLink("实时活动与灵动岛") {
                    LyricsLiveActivitySettingsView(service: state.surfaces.liveActivity)
                }
                NavigationLink("悬浮歌词") {
                    FloatingLyricsPiPSettingsView(manager: state.surfaces.floatingLyrics)
                }
            }
            Section("歌词来源") {
                NavigationLink("自定义 HTTPS 歌词源") {
                    CustomHTTPProviderSettingsView()
                }
            }
            RemoteLyricsPolicySettingsSection()
            GlobalLyricsDelaySettingsSection(state: state)
            LyricsSearchSettingsSection(state: state)
            LyricsReportSettingsSection(featureEnabled: state.lyricsReportingEnabled)
            AcceptanceDiagnosticsSection(state: state)
            Section("帮助与关于") {
                NavigationLink("使用帮助") { PlaybackHelpView() }
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    LabeledContent("Lyrika", value: version)
                }
            }
        }
        .defaultAppStorage(FullscreenLyricsPreferences.store)
        .navigationTitle("设置")
    }

    private func sourceRow(_ title: String, icon: String, selected: Bool, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 22)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("当前音源")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor
private struct RemoteLyricsPolicySettingsSection: View {
    @State private var endpoint = LyrikaSettingsStore.current.remoteLyricsPolicyURL ?? ""
    @State private var isRefreshing = false
    @State private var status: LocalizedStringKey?

    var body: some View {
        Section("远程歌词配置") {
            TextField("配置地址（留空使用默认地址）", text: $endpoint)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(isRefreshing)
                .onChange(of: endpoint) { _, _ in status = nil }
            Button("保存并立即刷新") {
                isRefreshing = true
                status = nil
                Task { await refresh() }
            }
            .disabled(isRefreshing)
            if isRefreshing { ProgressView() }
            if let status { Text(status).foregroundStyle(.secondary) }
        }
    }

    private func refresh() async {
        defer { isRefreshing = false }
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, (try? LyrikaRuntime.policyURL(from: text)) == nil {
            status = "请输入有效的 HTTPS 配置地址。"
            return
        }
        do {
            try await LyrikaRuntime.shared.refreshLyricsPolicy(applying: text)
            status = "歌词配置已更新。"
        } catch {
            status = "刷新失败，继续使用当前歌词配置。"
        }
    }
}

@MainActor
struct AppleMusicConnectionSettingsView: View {
    let state: AppState

    var body: some View {
        Form {
            Section("访问权限") {
                AppleMusicAccessRow(state: state)
            }
            Section("当前音源") {
                if state.selectedSource == .appleMusic {
                    Label("正在使用 Apple Music", systemImage: "checkmark.circle.fill")
                } else {
                    Button("使用 Apple Music", systemImage: "music.note") {
                        Task { await state.selectPlaybackSource(.appleMusic) }
                    }
                    .disabled(state.isSwitchingSource)
                }
            }
        }
        .navigationTitle("Apple Music")
    }
}

struct PlaybackHelpView: View {
    var body: some View {
        List {
            Section("播放与同步") {
                Text("在已连接的音乐 App 中播放，Lyrika 会同步曲目并匹配歌词。点击首页底部的曲目信息可打开全屏歌词。")
                Text("Spotify 快捷模式请在 Spotify 中控制播放。完整模式的播控需要 Premium。")
            }
            Section("载体预览") {
                Text("首页展示实时活动、小组件和悬浮歌词窗在 App 内的预览。没有当前曲目时，卡片显示离线示例。")
            }
            Section("歌词搜索") {
                Text("点击全屏页的放大镜可选择歌词版本。单曲菜单提供本地歌词、偏移和纯音乐标记。")
            }
        }
        .navigationTitle("使用帮助")
    }
}

@MainActor
struct SpotifyConnectionSettingsView: View {
    let state: AppState

    var body: some View {
        SpotifyQuickModeSettingsView(
            state: state,
            isSelected: state.selectedSource == .spotifyAppRemote,
            selectQuickMode: {
                Task { await state.selectPlaybackSource(.spotifyAppRemote) }
            }
        ) {
            SpotifyWebSettingsView(state: state)
        }
    }
}

struct LiveActivityPermissionRow: View {
    let enabled: Bool
    @Environment(\.openURL) private var openURL

    var body: some View {
        LabeledContent(String(localized: "实时活动权限"), value: enabled ? String(localized: "已开启") : String(localized: "未开启"))
        if !enabled {
            Button("打开系统设置") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        }
    }
}
