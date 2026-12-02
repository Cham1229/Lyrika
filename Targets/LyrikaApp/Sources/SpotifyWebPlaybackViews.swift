import LyricsEngineKit
import SwiftUI

@MainActor
struct SpotifyWebFavoriteButton: View {
    let state: AppState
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
                        Button {
                            Task { await update(!saved) }
                        } label: {
                            Image(systemName: saved ? "heart.fill" : "heart")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(saved ? "取消收藏" : "收藏")
                    } else if problem != nil {
                        Button {
                            requestedRetry += 1
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("重试读取收藏")
                    } else {
                        ProgressView().accessibilityLabel("读取收藏")
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .disabled(pending)
                if let problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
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
        do { saved = try await state.spotifyWebFavoriteStatus(for: track) }
        catch is CancellationError { return }
        catch { problem = SpotifyWebPlayback.message(for: error) }
    }

    private func update(_ value: Bool) async {
        guard !pending else { return }
        pending = true
        problem = nil
        defer { pending = false }
        do {
            try await state.setSpotifyWebFavorite(value, for: track)
            saved = value
        } catch is CancellationError {
            return
        } catch {
            problem = SpotifyWebPlayback.message(for: error)
        }
    }
}
