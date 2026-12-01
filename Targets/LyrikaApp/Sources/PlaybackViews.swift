import SwiftUI
import LyricsEngineKit
import MusicKit

@MainActor
struct PlaybackHomeView: View {
    let state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("lyrika.v1.skippedAppleMusicOnboarding") private var skippedAppleMusicOnboarding = false
    @State private var showsFullscreen = false
    @State private var showsOfflinePreview = false

    private var showsOnboarding: Bool {
        state.selectedSource == .appleMusic && state.appleMusic.authorization == .notDetermined
            && !skippedAppleMusicOnboarding
    }

    var body: some View {
        NavigationStack {
            Form {
                OpenedLyricsFileControls(state: state)
                if showsOnboarding {
                    Section("连接音乐") {
                        AppleMusicAccessRow(source: state.appleMusic)
                        NavigationLink("Spotify") {
                            SpotifyConnectionSettingsView(state: state)
                        }
                        Button("暂时跳过") { skippedAppleMusicOnboarding = true }
                    }
                    Section("实时活动") {
                        LiveActivityPermissionRow(enabled: state.appleMusic.activitiesEnabled)
                    }
                } else {
                    homeSections
                }
            }
            .navigationTitle(showsOnboarding ? "连接音乐" : "Lyrika")
            .toolbar {
                NavigationLink {
                    AppleMusicSettingsView(state: state)
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
            }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            state.setSceneActive(phase == .active)
        }
        .onChange(of: state.appleMusic.isAuthorized) { _, _ in
            state.refreshAppleMusicObservation()
        }
        .task(id: samplesAppleMusicProgress) {
            if samplesAppleMusicProgress {
                await state.appleMusic.sampleForegroundProgress()
            }
        }
        .fullScreenCover(isPresented: $showsFullscreen) {
            FullscreenPlaybackView(state: state)
        }
        .sheet(isPresented: $showsOfflinePreview) {
            if let track = OfflineTrack.load() {
                OfflineLyricsView(track: track)
            } else {
                ContentUnavailableView("离线歌词加载失败", systemImage: "music.note")
            }
        }
    }

    private var samplesAppleMusicProgress: Bool {
        scenePhase == .active && state.selectedSource == .appleMusic && state.appleMusic.isAuthorized
    }

    @ViewBuilder
    private var homeSections: some View {
        if state.selectedSource == .appleMusic && !state.appleMusic.isAuthorized {
            Section("Apple Music") {
                AppleMusicAccessRow(source: state.appleMusic)
            }
        } else if state.selectedSource == .spotifyAppRemote {
            Section("Spotify") {
                SpotifyQuickModeStatusRow(playback: state.spotifyQuick)
            }
        } else if let message = state.spotifyWeb.statusMessage, state.playback.phase != .active {
            Section("Spotify") {
                Text(message).foregroundStyle(.secondary)
            }
        }
        if !state.appleMusic.activitiesEnabled {
            NavigationLink("实时活动未开启") {
                AppleMusicSettingsView(state: state)
            }
        }
        Section("当前播放") {
            PlaybackTrackHeading(state: state)
            PlaybackControlRow(state: state)
        }
        Button("全屏歌词", systemImage: "arrow.up.left.and.arrow.down.right") {
            showsFullscreen = true
        }
        Button("离线歌词预览", systemImage: "music.note") {
            showsOfflinePreview = true
        }
    }
}

@MainActor
private struct PlaybackControlRow: View {
    let state: AppState

    var body: some View {
        if let playback = state.playback.playback, let track = state.playback.track,
           let round = state.playback.round {
            if state.selectedSource == .appleMusic && state.appleMusic.isCurrent(track) {
                AppleMusicControls(source: state.appleMusic, playback: playback, track: track)
                    .id(round)
            } else if state.selectedSource == .spotifyWeb && track.platform == .spotify {
                SpotifyWebPlaybackControls(playback: state.spotifyWeb, state: playback, track: track)
                    .id(round)
            }
        }
    }
}

@MainActor
private struct PlaybackTrackHeading: View {
    let state: AppState
    var showsRating = false

    var body: some View {
        if state.selectedSource == .appleMusic && !state.appleMusic.isAuthorized {
            Text("Apple Music 未连接").foregroundStyle(.secondary)
        } else {
            heading
        }
    }

    @ViewBuilder
    private var heading: some View {
        let projection = state.playback
        if state.selectedSource == .appleMusic && state.appleMusic.waitingForEntry {
            Text("等待 Apple Music 同步").foregroundStyle(.secondary)
        } else {
            switch projection.phase {
            case .coldSyncing:
                ProgressView("正在同步播放状态")
            case .idle:
                Text("未在播放")
            case .active:
                if let track = projection.track {
                    HStack(spacing: 12) {
                        PlaybackArtwork(url: track.artworkURL, localImage: state.appleMusic.localArtwork(for: track))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.title).font(.headline)
                            Text(track.artist).foregroundStyle(.secondary)
                        }
                        if showsRating, state.appleMusic.isCurrent(track), let round = projection.round {
                            Spacer()
                            AppleMusicRatingButton(source: state.appleMusic, track: track).id(round)
                        } else if showsRating, state.selectedSource == .spotifyWeb,
                                  track.platform == .spotify, let round = projection.round {
                            Spacer()
                            SpotifyWebFavoriteButton(playback: state.spotifyWeb, track: track).id(round)
                        }
                    }
                }
            }
        }
    }
}

@MainActor
private struct FullscreenPlaybackView: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var lyricSearch: ManualLyricsSearchContext?

    var body: some View {
        NavigationStack {
            let projection = state.playback
            VStack(alignment: .leading, spacing: 24) {
                PlaybackTrackHeading(state: state, showsRating: true)
                OpenedLyricsFileControls(state: state)
                if state.selectedSource == .spotifyAppRemote && projection.isReconnecting {
                    Text("Spotify 重连中").font(.footnote).foregroundStyle(.secondary)
                }
                if canShowLyrics && projection.phase == .active {
                    lyricContent(for: projection)
                }
                PlaybackControlRow(state: state)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(24)
            .navigationTitle("全屏歌词")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if let round = projection.round {
                    ToolbarItem(placement: .primaryAction) {
                        ManualLyricsTrackMenu(state: state, round: round)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, alignment: .trailing) {
                if let round = projection.round, let track = projection.track {
                    Button("搜索歌词", systemImage: "magnifyingglass") {
                        lyricSearch = ManualLyricsSearchContext(round: round, track: track)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
                }
            }
            .sheet(item: $lyricSearch) { context in
                ManualLyricsSearchView(state: state, context: context)
            }
            .onChange(of: projection.round) { _, round in
                if lyricSearch?.round != round { lyricSearch = nil }
            }
        }
    }

    private var canShowLyrics: Bool {
        state.selectedSource != .appleMusic || (state.appleMusic.isAuthorized && !state.appleMusic.waitingForEntry)
    }

    @ViewBuilder
    private func lyricContent(for projection: PlaybackProjection) -> some View {
        switch projection.lyrics {
        case .loading:
            ProgressView("歌词加载中…")
        case let .timeline(lyrics):
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: projection.playback?.isPlaying != true)) { context in
                if let position = projection.effectiveLyricPosition(at: context.date),
                   let line = lyrics.currentLine(at: position), let round = projection.round {
                    FullScreenLyricsView(lyrics: lyrics, effectiveTime: position)
                        .onChange(of: line, initial: true) { _, line in
                            state.reportFullscreenLine(line, round: round, evaluatedAt: context.date)
                        }
                        .id(round)
                } else if projection.playback?.position == nil {
                    ProgressView("等待播放进度")
                } else {
                    Text("等待歌词开始").foregroundStyle(.secondary)
                }
            }
        case let .plain(lyrics):
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("仅找到无时间轴歌词")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(verbatim: lyrics.lines.filter { !$0.isFilteredOut }.map(\.text).joined(separator: "\n"))
                        .font(.title2.weight(.bold))
                        .lineSpacing(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 12)
            }
            .id(projection.round)
        case .noMatch:
            Text("未找到歌词")
        case .instrumental:
            Text("纯音乐，请欣赏")
        case .failed:
            Text("歌词加载失败")
        }
    }
}
