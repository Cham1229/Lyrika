import LyricsEngineKit
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class FloatingLyricsContent {
    var playback = PlaybackProjection()
    var localArtwork: UIImage?
    var preferences: FloatingLyricsPreferences

    init(preferences: FloatingLyricsPreferences) {
        self.preferences = preferences
    }
}

struct FloatingLyricsView: View {
    let content: FloatingLyricsContent

    var body: some View {
        let projection = content.playback
        let preferences = content.preferences
        PlaybackArtworkReader(
            url: preferences.useArtworkColor ? projection.track?.artworkURL : nil,
            localImage: preferences.useArtworkColor ? content.localArtwork : nil
        ) { artwork, palette in
            let hasArtworkColor = preferences.useArtworkColor && artwork != nil
            let accent = hasArtworkColor ? palette.accent : Color(red: 0.56, green: 0.88, blue: 0.96)
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: projection.playback?.isPlaying != true)) { context in
                VStack(spacing: 2) {
                    if case let .timeline(lyrics) = projection.lyrics,
                       let time = projection.effectiveLyricPosition(at: context.date),
                       let index = lyrics.activeLineIndex(at: time) {
                        let line = lyrics.lines[index]
                        currentText(line, at: time, accent: accent)
                            .font(.system(size: preferences.fontSize.points, weight: .semibold))
                            .foregroundStyle(hasArtworkColor ? palette.accent : .white)
                        if preferences.style != .strip1, preferences.lineCount == 2,
                           let detail = secondLine(for: line, in: lyrics, after: index, preferences: preferences) {
                            Text(verbatim: detail.label)
                                .font(.system(
                                    size: preferences.fontSize.points * (detail.isTranslation ? 0.78 : 1),
                                    weight: .medium
                                ))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    } else {
                        Text(status(for: projection))
                            .font(.system(size: preferences.fontSize.points, weight: .medium))
                            .foregroundStyle(.white)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(hasArtworkColor ? palette.backdrop : .black)
            }
        }
    }

    private func secondLine(
        for line: LyricsLine, in lyrics: Lyrics, after index: Int, preferences: FloatingLyricsPreferences
    ) -> (label: String, isTranslation: Bool)? {
        if preferences.showTrans,
           let translation = line.translations.sorted(by: { $0.key < $1.key }).first(where: {
               !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
           }) {
            return (translation.value, true)
        }
        return lyrics.lines.dropFirst(index + 1).first { !$0.isFilteredOut }.map { ($0.text, false) }
    }

    private func currentText(_ line: LyricsLine, at time: TimeInterval, accent: Color) -> Text {
        let text = line.text
        guard let segment = line.activeInlineSegment(at: time),
              segment.charStart >= 0, segment.charEnd > segment.charStart,
              let start = text.index(text.startIndex, offsetBy: segment.charStart, limitedBy: text.endIndex),
              let end = text.index(start, offsetBy: segment.charEnd - segment.charStart, limitedBy: text.endIndex)
        else { return Text(verbatim: text) }

        var formatted = AttributedString(String(text[..<start]))
        var active = AttributedString(String(text[start..<end]))
        active.foregroundColor = accent
        active.underlineStyle = .single
        formatted += active
        formatted += AttributedString(String(text[end...]))
        return Text(formatted)
    }

    private func status(for projection: PlaybackProjection) -> String {
        if projection.isReconnecting { return "重连中" }
        switch projection.phase {
        case .idle: return "暂无播放"
        case .coldSyncing: return "正在同步"
        case .active:
            switch projection.lyrics {
            case .loading: return "查找歌词中"
            case .timeline: return projection.playback?.position == nil ? "等待播放进度" : "等待歌词开始"
            case .instrumental: return "纯音乐，请欣赏"
            case .noMatch, .plain: return "暂无同步歌词"
            case .failed: return "歌词查找失败"
            }
        }
    }
}
