import SwiftUI
import LyricsEngineKit

@MainActor
struct PlaybackHomeView: View {
    let state: AppState
    @State private var showsFullscreen = false
    @State private var showsOfflinePreview = false

    var body: some View {
        NavigationStack {
            Form {
                Section("当前播放") {
                    PlaybackTrackHeading(projection: state.playback)
                }

                Button("全屏歌词", systemImage: "arrow.up.left.and.arrow.down.right") {
                    showsFullscreen = true
                }
                Button("离线歌词预览", systemImage: "music.note") {
                    showsOfflinePreview = true
                }
            }
            .navigationTitle("Lyrika")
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
}

private struct PlaybackTrackHeading: View {
    let projection: PlaybackProjection

    var body: some View {
        switch projection.phase {
        case .coldSyncing:
            ProgressView("正在同步播放状态")
        case .idle:
            Text("未在播放")
        case .active:
            if let track = projection.track {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.title).font(.headline)
                    Text(track.artist).foregroundStyle(.secondary)
                }
            }
        }
    }
}

@MainActor
private struct FullscreenPlaybackView: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            let projection = state.playback
            VStack(alignment: .leading, spacing: 24) {
                PlaybackTrackHeading(projection: projection)
                if projection.phase == .active {
                    lyricContent(for: projection)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(24)
            .navigationTitle("全屏歌词")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func lyricContent(for projection: PlaybackProjection) -> some View {
        switch projection.lyrics {
        case .loading:
            ProgressView("歌词加载中…")
        case let .timeline(lyrics):
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: projection.playback?.isPlaying != true)) { context in
                if let position = projection.playback?.extrapolatedPosition(at: context.date),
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
