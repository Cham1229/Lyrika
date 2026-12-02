import Foundation
import LyricsEngineKit

/// The display state captured when WidgetKit asks for a new timeline entry.
public struct WidgetPlaybackContent: Sendable {
    private static let predictionWindow: TimeInterval = 30
    private static let maxTimelineEntries = 24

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
        let positionDate = snapshot.flatMap(Self.predictionDeadline(for:)).map { min($0, date) } ?? date
        self.init(snapshot: snapshot, positionDate: positionDate, lyricRows: lyricRows, showsTranslation: showsTranslation)
    }

    /// Builds the initial clip and any line transitions supported by the latest confirmed playback sample.
    public static func timeline(
        snapshot: CurrentPlaybackSnapshot?, startingAt date: Date, lyricRows: Int, showsTranslation: Bool
    ) -> (entries: [(date: Date, content: Self)], reloadAfter: Date?) {
        let current = Self(snapshot: snapshot, at: date, lyricRows: lyricRows, showsTranslation: showsTranslation)
        var entries = [(date: date, content: current)]
        guard let snapshot, let playback = snapshot.playback, let deadline = predictionDeadline(for: snapshot),
              deadline > date, !snapshot.isPendingSync, !snapshot.isReconnecting,
              case let .timeline(lyrics) = snapshot.lyrics,
              let position = snapshot.effectiveLyricPosition(in: lyrics, at: date),
              let endPosition = snapshot.effectiveLyricPosition(in: lyrics, at: deadline) else {
            return (entries, nil)
        }

        let anchor = max(date, playback.observedAt)
        var previousStart: TimeInterval?
        for line in lyrics.lines where !line.isFilteredOut && line.startTime > position && line.startTime <= endPosition {
            guard line.startTime != previousStart else { continue }
            previousStart = line.startTime
            let transition = anchor.addingTimeInterval((line.startTime - position) / playback.playbackRate)
            guard transition > date, transition <= deadline else { continue }
            if entries.count == maxTimelineEntries { return (entries, transition) }
            let content = Self(
                snapshot: snapshot, positionDate: transition, lyricRows: lyricRows, showsTranslation: showsTranslation,
                lyricPosition: line.startTime
            )
            if content.lyrics != entries.last?.content.lyrics { entries.append((transition, content)) }
        }
        return (entries, deadline)
    }

    private init(
        snapshot: CurrentPlaybackSnapshot?, positionDate: Date, lyricRows: Int, showsTranslation: Bool,
        lyricPosition: TimeInterval? = nil
    ) {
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
            let position = lyricPosition ?? snapshot.effectiveLyricPosition(in: timeline, at: positionDate)
            guard let position, let index = timeline.activeLineIndex(at: position),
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

    private static func predictionDeadline(for snapshot: CurrentPlaybackSnapshot) -> Date? {
        guard snapshot.playback?.isPlaying == true else { return nil }
        return snapshot.lastConfirmedAt?.addingTimeInterval(predictionWindow)
    }

    private static func translation(of line: LyricsLine) -> String? {
        if let text = line.translations["default"], !text.isEmpty { return text }
        return line.translations.sorted { $0.key < $1.key }.first { !$0.value.isEmpty }?.value
    }
}
