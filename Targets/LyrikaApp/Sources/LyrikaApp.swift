import SwiftUI
import LyricsEngineKit
import OSLog

private let playbackLogger = Logger(subsystem: "com.lyrika.app", category: "playback")

@main
@MainActor
struct LyrikaApp: App {
    @State private var state = AppState(
        coordinator: PlaybackCoordinator(log: { event in
            playbackLogger.info(
                "event=\(event.kind.rawValue, privacy: .public) generation=\(event.generation) source=\(event.source.rawValue, privacy: .public) track=\(event.trackKey, privacy: .private(mask: .hash)) timestamp_ms=\(event.timestampMilliseconds)"
            )
        })
    )

    var body: some Scene {
        WindowGroup {
            PlaybackHomeView(state: state)
                .task { await state.observePlayback() }
        }
    }
}

struct OfflineTrack {
    let lyrics: Lyrics
    let title = "晨光"
    let artist = "Lyrika"
    let duration: TimeInterval = 12

    static func load() -> Self? {
        guard let url = Bundle.main.url(forResource: "OfflineDemo", withExtension: "lrc"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return nil }

        let lyrics = LRCParser.parse(source)
        guard lyrics.isSynced else { return nil }
        return Self(lyrics: lyrics)
    }
}
