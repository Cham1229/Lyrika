import LyricsEngineKit
import LyrikaPlatformKit
import MusicKit
import SwiftUI
import UIKit

@MainActor
struct PlaybackHomeView: View {
    let state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage("lyrika.v1.skippedAppleMusicOnboarding") private var skippedAppleMusicOnboarding = false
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
        state.selectedSource == .appleMusic && state.appleMusic.authorization == .notDetermined
            && !skippedAppleMusicOnboarding
    }

    private var samplesAppleMusicProgress: Bool {
        scenePhase == .active && state.selectedSource == .appleMusic && state.appleMusic.isAuthorized
    }

    var body: some View {
        playbackNavigation
        #if DEBUG
        .modifier(AcceptanceTimestampOverlay(projection: state.playback))
        #endif
        .onChange(of: showsOnboarding, initial: true) { _, needsOnboarding in
            if pendingFullscreenOnLaunch == nil { pendingFullscreenOnLaunch = opensFullscreenOnLaunch }
            if pendingFullscreenOnLaunch == true && !needsOnboarding {
                pendingFullscreenOnLaunch = false
                showsFullscreen = true
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            state.setSceneActive(phase == .active)
        }
        .onChange(of: showsFullscreen) { _, visible in
            state.surfaces.liveActivity.setFullscreenVisible(visible)
        }
        .onChange(of: state.appleMusic.isAuthorized) { _, _ in
            state.refreshAppleMusicObservation()
        }
        .task(id: samplesAppleMusicProgress) {
            if samplesAppleMusicProgress {
                await state.appleMusic.sampleForegroundProgress()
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
            state.spotifyWeb.handleOpenURL(url)
        case .fullscreen, .lyricsSearch:
            pendingFullscreenOnLaunch = false
            showsOfflinePreview = false
            pendingLyricsSearch = route == .lyricsSearch
            showsFullscreen = true
        case let .reconnect(source):
            openSourceSettings(source)
            Task { await reconnect(source) }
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

    private func reconnect(_ source: LyrikaURLRoute.ReconnectSource) async {
        await state.startPlayback()
        switch (source, state.selectedSource) {
        case (.appleMusic, .appleMusic) where state.appleMusic.isAuthorized:
            try? await state.resampleCurrentSource()
        case (.spotify, .spotifyWeb):
            try? await state.resampleCurrentSource()
        case (.spotify, .spotifyAppRemote) where state.spotifyQuick.status != .connected:
            state.spotifyQuick.retry()
        default: break
        }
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
        return PlaybackArtworkReader(
            url: track?.artworkURL, localImage: track.flatMap { state.appleMusic.localArtwork(for: $0) }
        ) { image, _ in
            dashboard(image: image)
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
        state.playback.phase == .idle ? "未在播放" : state.selectedSource.title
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
            switch state.appleMusic.authorization {
            case .notDetermined where !state.appleMusic.requestingAuthorization:
                return ("连接 Apple Music", { Task { await state.appleMusic.requestAuthorization() } })
            case .denied:
                return ("打开系统设置", {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                })
            default:
                return state.appleMusic.isAuthorized ? nil : ("连接设置", { navigation.append(.appleMusic) })
            }
        case .spotifyAppRemote:
            if state.spotifyQuick.availability == .available {
                switch state.spotifyQuick.status {
                case .reconnecting: return ("重连 Spotify", { state.spotifyQuick.retry() })
                case .needsAuthorization: return ("重新授权", { state.spotifyQuick.retry() })
                default: break
                }
            }
            return state.displayedTrack == nil ? ("连接设置", { navigation.append(.spotify) }) : nil
        case .spotifyWeb:
            if state.spotifyWeb.statusMessage != nil {
                return ("连接设置", { navigation.append(.spotify) })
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
                line: offlineTrack?.lyrics.currentLine(at: 0)?.text ?? "离线歌词不可用",
                detail: offlineTrack?.lyrics.currentLine(at: 4.25)?.text,
                image: nil, isOffline: true,
                activitiesEnabled: state.surfaces.liveActivity.systemAllowsActivities,
                floatingLyrics: state.surfaces.floatingLyrics
            )
        }
    }

    private func surfaceStatus(_ projection: PlaybackProjection) -> String {
        switch projection.lyrics {
        case .loading: "正在匹配歌词"
        case .timeline: projection.playback?.position == nil ? "等待播放进度" : "等待歌词开始"
        case .plain: "全屏可查看纯文本歌词"
        case .noMatch: "未找到歌词"
        case .instrumental: "纯音乐，请欣赏"
        case .failed: "歌词加载失败"
        }
    }
}

extension PlaybackSource {
    var title: String {
        switch self {
        case .appleMusic: "Apple Music"
        case .spotifyAppRemote: "Spotify 快捷模式"
        case .spotifyWeb: "Spotify 完整模式"
        }
    }
}

@MainActor
extension AppState {
    var displayedTrack: LyricsEngineKit.MusicTrack? {
        guard !isSwitchingSource, playback.phase == .active,
              let track = playback.track, track.platform == selectedSource.platform else { return nil }
        if selectedSource == .appleMusic && !appleMusic.isCurrent(track) { return nil }
        return track
    }

    var sourceStatus: (message: String, symbol: String) {
        if isSwitchingSource { return ("正在切换音乐源", "arrow.left.arrow.right") }
        switch selectedSource {
        case .appleMusic:
            switch appleMusic.authorization {
            case .authorized: break
            case .notDetermined:
                return appleMusic.requestingAuthorization
                    ? ("正在等待授权", "hourglass")
                    : ("连接后即可同步当前曲目", "link.badge.plus")
            case .denied: return ("Apple Music 访问权限已关闭", "exclamationmark.circle")
            case .restricted: return ("此设备限制了 Apple Music 访问", "exclamationmark.circle")
            @unknown default: return ("Apple Music 权限不可用", "exclamationmark.circle")
            }
            if appleMusic.waitingForEntry { return ("等待 Apple Music 同步", "arrow.clockwise") }
            if appleMusic.commandFailed { return ("Apple Music 未能完成播放操作", "exclamationmark.circle") }
        case .spotifyAppRemote:
            switch spotifyQuick.availability {
            case .missingClientID: return ("此版本未配置快捷模式，请使用完整模式", "exclamationmark.circle")
            case .spotifyNotInstalled: return ("未安装 Spotify，可使用完整模式", "exclamationmark.circle")
            case .available: break
            }
            switch spotifyQuick.status {
            case .idle: return ("Spotify 未连接", "link.badge.plus")
            case .authorizing: return ("正在授权 Spotify", "hourglass")
            case .connecting: return ("正在连接 Spotify", "arrow.clockwise")
            case .reconnecting: return ("Spotify 重连中", "arrow.clockwise")
            case .needsAuthorization: return ("需要重新授权 Spotify", "person.crop.circle.badge.exclamationmark")
            case .connected: break
            }
        case .spotifyWeb:
            if let message = spotifyWeb.statusMessage { return (message, "exclamationmark.circle") }
        }

        switch playback.phase {
        case .coldSyncing: return ("正在同步播放状态", "arrow.clockwise")
        case .idle: return ("未在播放", "pause.circle")
        case .active:
            switch playback.playback?.status {
            case .playing: return ("正在播放", "waveform")
            case .paused: return ("播放已暂停", "pause.circle")
            default: return ("等待播放状态更新", "arrow.clockwise")
            }
        }
    }
}
