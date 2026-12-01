import Foundation
import Observation
import LyricsEngineKit

@MainActor
@Observable
final class AppState {
    private let coordinator: PlaybackCoordinator
    private(set) var playback = PlaybackProjection()

    init(coordinator: PlaybackCoordinator) {
        self.coordinator = coordinator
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
