import Foundation
import Observation
import LyricsEngineKit
import LyrikaAppleMusic

@MainActor
@Observable
final class AppState {
    private let coordinator: PlaybackCoordinator
    private let snapshotPublication: PlaybackSnapshotPublication
    let appleMusic: AppleMusicPlayback
    private(set) var playback = PlaybackProjection()

    init(coordinator: PlaybackCoordinator) {
        self.coordinator = coordinator
        snapshotPublication = PlaybackSnapshotPublication(coordinator: coordinator)
        appleMusic = AppleMusicPlayback(coordinator: coordinator)
    }

    func observePlayback() async {
        for await projection in await coordinator.projections() {
            guard !Task.isCancelled else { return }
            playback = projection
        }
    }

    func reportFullscreenLine(_ line: LyricsLine, round: PlaybackRound, evaluatedAt: Date) {
        let renderedAt = Date()
        Task {
            await coordinator.recordFullscreenRender(line, for: round, evaluatedAt: evaluatedAt, renderedAt: renderedAt)
        }
    }
}
