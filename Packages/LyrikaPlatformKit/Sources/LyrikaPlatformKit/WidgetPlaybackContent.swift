import Foundation
import LyricsEngineKit

/// The display state captured when WidgetKit asks for a new timeline entry.
public struct WidgetPlaybackContent: Sendable {
    public enum LyricsDisplay: Equatable, Sendable {
        case noSnapshot, idle, loading, waitingForLyrics
        case noSynchronizedLyrics, instrumental, unavailableLyrics
        case lines([Line])
    }

    public struct Line: Equatable, Sendable {
        public let text: String
        public let translation: String?

        public init(text: String, translation: String?) {
            self.text = text
            self.translation = translation
        }
    }

    public let track: MusicTrack?
    public let artworkJPEG: Data?
    public let playbackGeneration: UInt64?
    public let isPlaying: Bool
    public let isReconnecting: Bool
    public let lyrics: LyricsDisplay

    public init(snapshot: CurrentPlaybackSnapshot?, at date: Date, lyricRows: Int, showsTranslation: Bool) {
        track = snapshot?.track
        artworkJPEG = snapshot?.artworkJPEG
        playbackGeneration = snapshot?.playbackGeneration
        isPlaying = snapshot?.playback?.isPlaying == true
        isReconnecting = snapshot?.isReconnecting == true

        guard let snapshot, snapshot.track != nil else {
            lyrics = snapshot?.phase == .idle ? .idle : .noSnapshot
            return
        }

        switch snapshot.lyrics {
        case .loading: lyrics = .loading
        case let .timeline(timeline):
            guard let index = snapshot.lyricIndex(in: timeline, at: date),
                  !timeline.lines[index].text.isEmpty else {
                lyrics = .waitingForLyrics
                return
            }
            let lines = timeline.lines[index...].lazy
                .filter { !$0.isFilteredOut && !$0.text.isEmpty }
                .prefix(min(max(lyricRows, 1), 8))
            lyrics = .lines(lines.enumerated().map { offset, line in
                let translation = showsTranslation && offset == 0 ? Self.translation(of: line) : nil
                return Line(text: line.text, translation: translation)
            })
        case .plain, .noMatch: lyrics = .noSynchronizedLyrics
        case .instrumental: lyrics = .instrumental
        case .failed: lyrics = .unavailableLyrics
        }
    }

    private static func translation(of line: LyricsLine) -> String? {
        if let text = line.translations["default"], !text.isEmpty { return text }
        return line.translations.sorted { $0.key < $1.key }.first { !$0.value.isEmpty }?.value
    }
}
