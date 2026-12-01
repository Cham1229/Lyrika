import SwiftUI
import LyricsEngineKit

@main
struct LyrikaApp: App {
    private let track = OfflineTrack.load()

    var body: some Scene {
        WindowGroup {
            if let track {
                OfflineLyricsView(track: track)
            } else {
                ContentUnavailableView("离线歌词加载失败", systemImage: "music.note")
            }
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
