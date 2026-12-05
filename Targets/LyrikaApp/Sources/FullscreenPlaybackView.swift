import LyricsEngineKit
import SwiftUI
import UIKit

@MainActor
struct FullscreenPlaybackView: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var lyricSearch: ManualLyricsSearchContext?
    @Binding private var pendingLyricsSearch: Bool
    private var preferences = FullscreenLyricsPreferences()

    init(state: AppState, pendingLyricsSearch: Binding<Bool> = .constant(false)) {
        self.state = state
        _pendingLyricsSearch = pendingLyricsSearch
    }

    var body: some View {
        let projection = state.playback
        let currentTrack = state.displayedTrack
        let isAwaitingAppleMusic = projection.isPendingSync && state.selectedSource == .appleMusic
            && state.appleMusicStatus.isAuthorized && !state.isSwitchingSource
        let track = currentTrack ?? (isAwaitingAppleMusic ? projection.track : nil)
        let actionTrack = isAwaitingAppleMusic ? nil : currentTrack
        let searchContext = actionTrack.flatMap { track in
            projection.round.map { ManualLyricsSearchContext(round: $0, track: track) }
        }

        let cover = track == nil ? nil : state.artwork(for: projection)
        let palette = cover?.palette ?? .fallback
        FullscreenPlaybackLayout(
            title: track?.title ?? state.selectedSource.title, artist: track?.artist,
            image: cover?.image, palette: palette,
            showsTranslations: preferences.$showsTranslations, close: { dismiss() },
            search: searchContext.map { context in { lyricSearch = context } }
        ) {
            if let context = searchContext {
                trackActions(context).id(context.round)
            }
        } lyrics: {
            if track != nil {
                lyricContent(for: projection, accent: palette.accent)
                    .id(projection.round)
            } else {
                let status = state.sourceStatus
                Label(status.message, systemImage: status.symbol)
                    .foregroundStyle(.white.opacity(0.82))
                    .accessibilityIdentifier("fullscreen-playback-status")
            }
        } transport: {
            PlaybackControls(state: state, prominent: true)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if state.openedLyricsFile != nil || state.lyricsFileOpenProblem != nil {
                OpenedLyricsFileControls(state: state)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .foregroundStyle(.white)
                    .environment(\.colorScheme, .dark)
                    .background(.black)
            } else if track != nil, let detail = playbackNotice {
                Text(detail)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 5)
                    .background(Color.black)
            }
        }
        .sheet(item: $lyricSearch) { context in
            ManualLyricsSearchView(state: state, context: context)
        }
        .onChange(of: searchContext?.round, initial: true) { _, round in
            if lyricSearch?.round != round { lyricSearch = nil }
            presentPendingSearch(searchContext)
        }
        .onChange(of: pendingLyricsSearch) { _, _ in
            presentPendingSearch(searchContext)
        }
    }

    private func presentPendingSearch(_ context: ManualLyricsSearchContext?) {
        guard pendingLyricsSearch, let context else { return }
        pendingLyricsSearch = false
        lyricSearch = context
    }

    private var playbackNotice: String? {
        if state.playback.isPendingSync { return String(localized: "待同步") }
        if state.playback.isReconnecting { return String(localized: "Spotify 重连中") }
        switch state.selectedSource {
        case .appleMusic:
            return state.appleMusicStatus.commandFailed ? String(localized: "Apple Music 未能完成播放操作。") : nil
        case .spotifyWeb:
            return state.spotifyWebStatus.statusMessage
        case .spotifyAppRemote:
            return String(localized: "请在 Spotify 中控制播放")
        }
    }

    @ViewBuilder
    private func trackActions(_ context: ManualLyricsSearchContext) -> some View {
        switch state.selectedSource {
        case .appleMusic:
            AppleMusicRatingButton(state: state, track: context.track)
        case .spotifyWeb:
            SpotifyWebFavoriteButton(state: state, track: context.track)
        case .spotifyAppRemote:
            EmptyView()
        }

        ManualLyricsTrackMenu(state: state, round: context.round)
            .frame(minWidth: 44, minHeight: 44)
    }

    @ViewBuilder
    private func lyricContent(for projection: PlaybackProjection, accent: Color) -> some View {
        switch projection.lyrics {
        case .loading:
            ProgressView("歌词加载中…")
        case let .timeline(lyrics):
            if projection.playback?.position != nil {
                TimelineView(.animation(
                    minimumInterval: 1.0 / 60, paused: scenePhase != .active || projection.playback?.isPlaying != true
                )) { context in
                    let time = projection.effectiveLyricPosition(at: context.date) ?? -1
                    let activeLine = lyrics.currentLine(at: time)
                    lyricView(lyrics, time: time, accent: accent)
                        .onChange(of: activeLine, initial: true) { _, activeLine in
                            if let activeLine, let round = projection.round {
                                state.reportFullscreenLine(activeLine, round: round, evaluatedAt: context.date)
                            }
                        }
                }
            } else {
                ProgressView("等待播放进度")
            }
        case let .plain(lyrics):
            lyricView(lyrics, time: -1, accent: accent)
        case .noMatch:
            Label("未找到歌词", systemImage: "text.magnifyingglass")
        case .instrumental:
            Label("纯音乐，请欣赏", systemImage: "waveform")
        case .failed:
            Label("歌词加载失败", systemImage: "exclamationmark.circle")
        }
    }

    private func lyricView(_ lyrics: Lyrics, time: TimeInterval, accent: Color) -> some View {
        FullScreenLyricsView(
            lyrics: lyrics, effectiveTime: time, size: preferences.size, alignment: preferences.alignment,
            showsTranslations: preferences.showsTranslations, highlightsWords: preferences.highlightsWords,
            usesSoftFocus: preferences.usesSoftFocus, accent: accent, foreground: .white
        )
    }
}

struct FullscreenPlaybackLayout<Actions: View, LyricsBody: View, Transport: View>: View {
    let title: String
    let artist: String?
    let image: UIImage?
    let palette: PlaybackPalette
    @Binding var showsTranslations: Bool
    let close: () -> Void
    let search: (() -> Void)?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let lyrics: () -> LyricsBody
    @ViewBuilder let transport: () -> Transport
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            header
            lyrics().frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .tint(palette.accent)
        .preferredColorScheme(.dark)
        .background {
            LinearGradient(colors: [palette.backdrop, .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                .ignoresSafeArea()
        }
        .accessibilityAction(.escape, close)
    }

    private var header: some View {
        VStack(spacing: 0) {
            if typeSize.isAccessibilitySize {
                HStack(spacing: 4) {
                    closeButton
                    Spacer(minLength: 0)
                    actions()
                }
                trackDetails.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 4) {
                    closeButton
                    trackDetails.frame(maxWidth: .infinity, alignment: .leading)
                    actions()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.black.opacity(reduceTransparency ? 1 : 0.22))
        .overlay(alignment: .bottom) { Divider() }
    }

    private var closeButton: some View {
        iconButton("关闭全屏歌词", symbol: "chevron.down", action: close)
    }

    private var trackDetails: some View {
        HStack(spacing: 10) {
            PlaybackArtwork(image: image, size: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                if let artist, !artist.isEmpty {
                    Text(artist).font(.subheadline).foregroundStyle(.white.opacity(0.78)).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack {
            iconButton("译文", symbol: "character.bubble") { showsTranslations.toggle() }
                .foregroundStyle(showsTranslations ? palette.accent : .white)
                .accessibilityValue(showsTranslations ? "显示" : "隐藏")
                .accessibilityAddTraits(showsTranslations ? .isSelected : [])
            Spacer(minLength: 4)
            transport()
            Spacer(minLength: 4)
            iconButton("搜索歌词", symbol: "magnifyingglass") { search?() }
                .disabled(search == nil)
                .opacity(search == nil ? 0.48 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.black.opacity(reduceTransparency ? 1 : 0.36))
        .overlay(alignment: .top) { Divider() }
    }

    private func iconButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
