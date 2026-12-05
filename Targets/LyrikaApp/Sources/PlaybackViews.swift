import LyricsEngineKit
import LyrikaPlatformKit
import MusicKit
import SwiftUI
import UIKit

@MainActor
struct PlaybackHomeView: View {
    let state: AppState
    var observesSystemPlayback = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage(LyrikaSettingsStore.skippedAppleMusicOnboardingKey, store: LyrikaSettingsStore.current.defaults)
    private var skippedAppleMusicOnboarding = false
    @AppStorage(FullscreenLyricsPreferences.launchKey, store: FullscreenLyricsPreferences.store)
    private var opensFullscreenOnLaunch = false
    @State private var pendingFullscreenOnLaunch: Bool?
    @State private var showsFullscreen = false
    @State private var pendingLyricsSearch = false
    @State private var showsOfflinePreview = false
    @State private var navigation: [PlaybackRoute] = []
    private let offlineTrack = OfflineTrack.load()

    private enum PlaybackRoute: Hashable { case settings, appleMusic, spotify, help }

    private var showsOnboarding: Bool {
        state.selectedSource == .appleMusic && state.appleMusicStatus.authorization == .notDetermined
            && !skippedAppleMusicOnboarding
    }

    private var samplesAppleMusicProgress: Bool {
        observesSystemPlayback && scenePhase == .active
            && state.selectedSource == .appleMusic && state.appleMusicStatus.isAuthorized
    }

    var body: some View {
        playbackNavigation
        #if DEBUG
        .modifier(AcceptanceTimestampOverlay(projection: state.playback))
        #endif
        .onChange(of: showsOnboarding, initial: true) { _, needsOnboarding in
            guard observesSystemPlayback else { return }
            if pendingFullscreenOnLaunch == nil { pendingFullscreenOnLaunch = opensFullscreenOnLaunch }
            if pendingFullscreenOnLaunch == true && !needsOnboarding {
                pendingFullscreenOnLaunch = false
                showsFullscreen = true
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard observesSystemPlayback else { return }
            state.setSceneActive(phase == .active)
        }
        .onChange(of: showsFullscreen) { _, visible in
            guard observesSystemPlayback else { return }
            state.surfaces.liveActivity.setFullscreenVisible(visible)
        }
        .onChange(of: state.appleMusicStatus.isAuthorized) { _, _ in
            guard observesSystemPlayback else { return }
            state.refreshAppleMusicObservation()
        }
        .task(id: samplesAppleMusicProgress) {
            if samplesAppleMusicProgress {
                await state.sampleAppleMusicForegroundProgress()
            }
        }
        .onOpenURL(perform: handleOpenURL)
        .fullScreenCover(isPresented: $showsFullscreen, onDismiss: { pendingLyricsSearch = false }) {
            FullscreenPlaybackView(state: state, pendingLyricsSearch: $pendingLyricsSearch)
                .defaultAppStorage(FullscreenLyricsPreferences.store)
                #if DEBUG
                .modifier(AcceptanceTimestampOverlay(projection: state.playback))
                #endif
        }
        .sheet(isPresented: $showsOfflinePreview) {
            if let offlineTrack {
                OfflineLyricsView(track: offlineTrack)
            } else {
                ContentUnavailableView("离线歌词加载失败", systemImage: "music.note")
            }
        }
    }

    private func handleOpenURL(_ url: URL) {
        guard let route = LyrikaURLRoute(url: url) else { return }
        switch route {
        case .file:
            Task { await state.openLyricsFile(url) }
        case .spotifySDKCallback:
            state.handleSpotifySDKCallback(url)
        case .spotifyWebCallback:
            state.handleSpotifyWebCallback(url)
        case .fullscreen, .lyricsSearch:
            pendingFullscreenOnLaunch = false
            showsOfflinePreview = false
            pendingLyricsSearch = route == .lyricsSearch
            showsFullscreen = true
        case let .reconnect(source):
            openSourceSettings(source)
            Task { await state.reconnectFromLink(source) }
        case .spotifySettings:
            openSourceSettings(.spotify)
        }
    }

    private func openSourceSettings(_ source: LyrikaURLRoute.ReconnectSource) {
        pendingFullscreenOnLaunch = false
        showsOfflinePreview = false
        showsFullscreen = false
        navigation = [.settings, source == .spotify ? .spotify : .appleMusic]
    }


    private var playbackNavigation: some View {
        NavigationStack(path: $navigation) {
            dashboardScreen
                .navigationTitle("Lyrika")
                .toolbar(content: dashboardToolbar)
                .navigationDestination(for: PlaybackRoute.self, destination: destination)
        }
    }

    private var dashboardScreen: some View {
        let track = state.displayedTrack
        let image = track == nil ? nil : state.artwork(for: state.playback)?.image
        return dashboard(image: image)
            .safeAreaInset(edge: .bottom) {
                MiniPlaybackBar(title: track?.title ?? miniStatus, artist: track?.artist, image: image) {
                    showsFullscreen = true
                } controls: {
                    PlaybackControls(state: state)
                } source: {
                    musicAppButton
                }
            }
    }

    private func dashboardToolbar() -> some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button {
                navigation.append(.help)
            } label: {
                Label("使用帮助", systemImage: "questionmark.circle")
            }
            NavigationLink(value: PlaybackRoute.settings) {
                Label("设置", systemImage: "gearshape")
            }
        }
    }

    @ViewBuilder
    private func destination(_ route: PlaybackRoute) -> some View {
        switch route {
        case .settings: PlaybackSettingsView(state: state)
        case .appleMusic: AppleMusicConnectionSettingsView(state: state)
        case .spotify: SpotifyConnectionSettingsView(state: state)
        case .help: PlaybackHelpView()
        }
    }

    private func dashboard(image: UIImage?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if state.openedLyricsFile != nil || state.lyricsFileOpenProblem != nil {
                    OpenedLyricsFileControls(state: state)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 18))
                }
                sourceBanner
                surfacePreviews(image: image)
                Button("打开离线歌词演示", systemImage: "music.note.list") {
                    showsOfflinePreview = true
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var miniStatus: String {
        state.playback.phase == .idle ? String(localized: "未在播放") : state.selectedSource.title
    }

    private var sourceBanner: some View {
        let status = state.sourceStatus
        let action = sourceAction
        return PlaybackSourceBanner(
            source: state.selectedSource.title, status: status.message, symbol: status.symbol,
            actionTitle: action?.title, action: action?.run,
            chooseSpotify: showsOnboarding ? { navigation.append(.spotify) } : nil,
            skip: showsOnboarding ? { skippedAppleMusicOnboarding = true } : nil
        )
    }

    private var sourceAction: (title: String, run: () -> Void)? {
        guard !state.isSwitchingSource else { return nil }
        switch state.selectedSource {
        case .appleMusic:
            let status = state.appleMusicStatus
            switch status.authorization {
            case .notDetermined where !status.requestingAuthorization:
                return (String(localized: "连接 Apple Music"), { Task { await state.requestAppleMusicAuthorization() } })
            case .denied:
                return (String(localized: "打开系统设置"), {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                })
            default:
                return status.isAuthorized ? nil : (String(localized: "连接设置"), { navigation.append(.appleMusic) })
            }
        case .spotifyAppRemote:
            let connection = state.spotifyQuickStatus
            if connection.availability == .available {
                switch connection.status {
                case .reconnecting: return (String(localized: "重连 Spotify"), state.retrySpotifyQuickMode)
                case .needsAuthorization, .authorizationTimedOut: return (String(localized: "重新授权"), state.retrySpotifyQuickMode)
                default: break
                }
            }
            return state.displayedTrack == nil ? (String(localized: "连接设置"), { navigation.append(.spotify) }) : nil
        case .spotifyWeb:
            if state.spotifyWebStatus.statusMessage != nil {
                return (String(localized: "连接设置"), { navigation.append(.spotify) })
            }
            return nil
        }
    }

    private var musicAppButton: some View {
        let isApple = state.selectedSource == .appleMusic
        return Button {
            let appLink = isApple ? "music://" : "spotify:"
            let webLink = isApple ? "https://music.apple.com/" : "https://open.spotify.com/"
            if let appURL = URL(string: appLink) {
                openURL(appURL) { opened in
                    if !opened, let webURL = URL(string: webLink) { openURL(webURL) }
                }
            }
        } label: {
            Image(systemName: isApple ? "music.note" : "speaker.wave.2")
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(.primary.opacity(0.08), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isApple ? "打开 Apple Music" : "打开 Spotify")
    }

    @ViewBuilder
    private func surfacePreviews(image: UIImage?) -> some View {
        let projection = state.playback
        if let track = state.displayedTrack {
            TimelineView(.animation(minimumInterval: 0.25, paused: scenePhase != .active || projection.playback?.isPlaying != true)) {
                context in
                let liveLine = projection.currentLine(at: context.date)
                HomeSurfacePreviews(
                    title: track.title,
                    line: liveLine?.text ?? surfaceStatus(projection),
                    detail: liveLine?.translations.sorted(by: { $0.key < $1.key }).first?.value,
                    image: image, isOffline: false,
                    activitiesEnabled: state.surfaces.liveActivity.systemAllowsActivities,
                    floatingLyrics: state.surfaces.floatingLyrics
                )
            }
        } else {
            HomeSurfacePreviews(
                title: offlineTrack?.title ?? "Lyrika",
                line: offlineTrack?.lyrics.currentLine(at: 0)?.text ?? String(localized: "离线歌词不可用"),
                detail: offlineTrack?.lyrics.currentLine(at: 4.25)?.text,
                image: nil, isOffline: true,
                activitiesEnabled: state.surfaces.liveActivity.systemAllowsActivities,
                floatingLyrics: state.surfaces.floatingLyrics
            )
        }
    }

    private func surfaceStatus(_ projection: PlaybackProjection) -> String {
        switch projection.lyrics {
        case .loading: String(localized: "正在匹配歌词")
        case .timeline: projection.playback?.position == nil ? String(localized: "等待播放进度") : String(localized: "等待歌词开始")
        case .plain: String(localized: "全屏可查看纯文本歌词")
        case .noMatch: String(localized: "未找到歌词")
        case .instrumental: String(localized: "纯音乐，请欣赏")
        case .failed: String(localized: "歌词加载失败")
        }
    }
}

extension PlaybackSource {
    var title: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotifyAppRemote: String(localized: "Spotify 快捷模式")
        case .spotifyWeb: String(localized: "Spotify 完整模式")
        }
    }
}

@MainActor
extension AppState {
    var sourceStatus: (message: String, symbol: String) {
        if isSwitchingSource { return (String(localized: "正在切换音乐源"), "arrow.left.arrow.right") }
        switch selectedSource {
        case .appleMusic:
            let status = appleMusicStatus
            switch status.authorization {
            case .authorized: break
            case .notDetermined:
                return status.requestingAuthorization
                    ? (String(localized: "正在等待授权"), "hourglass")
                    : (String(localized: "连接后即可同步当前曲目"), "link.badge.plus")
            case .denied: return (String(localized: "Apple Music 访问权限已关闭"), "exclamationmark.circle")
            case .restricted: return (String(localized: "此设备限制了 Apple Music 访问"), "exclamationmark.circle")
            @unknown default: return (String(localized: "Apple Music 权限不可用"), "exclamationmark.circle")
            }
            if status.waitingForEntry { return (String(localized: "等待 Apple Music 同步"), "arrow.clockwise") }
            if status.commandFailed { return (String(localized: "Apple Music 未能完成播放操作"), "exclamationmark.circle") }
        case .spotifyAppRemote:
            let connection = spotifyQuickStatus
            switch connection.availability {
            case .missingClientID: return (String(localized: "此版本未配置快捷模式，请使用完整模式"), "exclamationmark.circle")
            case .spotifyNotInstalled: return (String(localized: "未安装 Spotify，可使用完整模式"), "exclamationmark.circle")
            case .available: break
            }
            switch connection.status {
            case .idle: return (String(localized: "Spotify 未连接"), "link.badge.plus")
            case .authorizing: return (String(localized: "等待 Spotify 返回授权结果"), "hourglass")
            case .connecting: return (String(localized: "正在连接 Spotify"), "arrow.clockwise")
            case .reconnecting: return (String(localized: "Spotify 重连中"), "arrow.clockwise")
            case .authorizationTimedOut: return (String(localized: "等待 Spotify 授权回调超时"), "clock.badge.exclamationmark")
            case .needsAuthorization: return (String(localized: "未取得 Spotify 授权"), "person.crop.circle.badge.exclamationmark")
            case .connected: break
            }
        case .spotifyWeb:
            if let message = spotifyWebStatus.statusMessage { return (message, "exclamationmark.circle") }
        }

        switch playback.phase {
        case .coldSyncing: return (String(localized: "正在同步播放状态"), "arrow.clockwise")
        case .idle: return (String(localized: "未在播放"), "pause.circle")
        case .active:
            switch playback.playback?.status {
            case .playing: return (String(localized: "正在播放"), "waveform")
            case .paused: return (String(localized: "播放已暂停"), "pause.circle")
            default: return (String(localized: "等待播放状态更新"), "arrow.clockwise")
            }
        }
    }
}
