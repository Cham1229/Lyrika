import LyricsEngineKit
import LyrikaSpotifyWeb
import SwiftUI

@MainActor
struct SpotifyWebPlaybackControls: View {
    let playback: SpotifyWebPlayback
    let state: PlaybackState
    let track: MusicTrack

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 28) {
                control("上一首", "backward.fill", .previous)
                control(state.isPlaying ? "暂停" : "播放", state.isPlaying ? "pause.fill" : "play.fill",
                        state.isPlaying ? .pause : .play)
                control("下一首", "forward.fill", .next)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(playback.isSendingControl || playback.requiresPremium)
            if let status = playback.statusMessage {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func control(_ label: String, _ symbol: String, _ command: SpotifyWebControl) -> some View {
        Button(label, systemImage: symbol) { Task { await playback.control(command, track: track) } }
    }
}

@MainActor
struct SpotifyWebFavoriteButton: View {
    let playback: SpotifyWebPlayback
    let track: MusicTrack
    @State private var saved: Bool?
    @State private var pending = false
    @State private var problem: String?
    @State private var requestedRetry = 0

    var body: some View {
        if let key = track.stableKey, key.rawExternalIDForAMLL?.isEmpty == false {
            VStack(alignment: .trailing, spacing: 4) {
                Group {
                    if let saved {
                        Button(saved ? "取消收藏" : "收藏", systemImage: saved ? "heart.fill" : "heart") {
                            Task { await update(!saved) }
                        }
                    } else if problem != nil {
                        Button("重试读取收藏", systemImage: "arrow.clockwise") { requestedRetry += 1 }
                    } else {
                        ProgressView().accessibilityLabel("读取收藏")
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(pending)
                if let problem {
                    Text(problem).font(.caption).foregroundStyle(.secondary)
                }
            }
            .task(id: requestedRetry) { await load() }
            .id(key)
        }
    }

    private func load() async {
        guard !pending else { return }
        pending = true
        problem = nil
        defer { pending = false }
        do { saved = try await playback.isSaved(track) }
        catch is CancellationError { return }
        catch { problem = SpotifyWebPlayback.message(for: error) }
    }

    private func update(_ value: Bool) async {
        guard !pending else { return }
        pending = true
        problem = nil
        defer { pending = false }
        do {
            try await playback.setSaved(value, track: track)
            saved = value
        } catch is CancellationError {
            return
        } catch {
            problem = SpotifyWebPlayback.message(for: error)
        }
    }
}
