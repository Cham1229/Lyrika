import LyrikaAppleMusic
import LyricsEngineKit
import SwiftUI

@MainActor
struct AppleMusicRatingButton: View {
    let source: AppleMusicPlayback
    let track: MusicTrack
    @State private var isFavorite: Bool?
    @State private var updating = false

    var body: some View {
        Group {
            if let isFavorite, !source.ratingsUnavailable {
                Button {
                    Task { await update(wasFavorite: isFavorite) }
                } label: {
                    Label(isFavorite ? "取消收藏" : "收藏", systemImage: isFavorite ? "heart.fill" : "heart")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(updating)
            }
        }
        .task(id: track.stableKey) {
            isFavorite = nil
            let value = await source.favoriteStatus(for: track)
            guard !Task.isCancelled else { return }
            isFavorite = value
        }
    }

    private func update(wasFavorite: Bool) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        isFavorite = await source.setFavorite(!wasFavorite, for: track)
    }
}
