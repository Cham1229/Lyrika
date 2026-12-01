import Foundation

enum LRCExporter {
    static func encode(_ lyrics: Lyrics, trackOffsetSeconds: TimeInterval) throws -> Data {
        // Playback adds offsets to its clock. Solve for the playback position of each
        // line and leave the app-wide delay to be applied again after importing.
        let advance = trackOffsetSeconds + Double(lyrics.lrcOffsetMS) / 1_000
        var cues: [(milliseconds: Int, line: LyricsLine)] = []
        for line in lyrics.lines where !line.isFilteredOut {
            let start = line.startTime - advance
            guard start.isFinite, let milliseconds = Int(exactly: (max(0, start) * 1_000).rounded()) else {
                throw ManualLyricsError.invalidLyrics
            }
            if cues.last?.milliseconds == milliseconds { cues.removeLast() }
            cues.append((milliseconds, line))
        }

        var rows: [String] = []
        for (tag, value) in [("ti", lyrics.metadata.title), ("ar", lyrics.metadata.artist), ("al", lyrics.metadata.album)] {
            if let value {
                let text = singleLine(value).replacingOccurrences(of: "]", with: "")
                if !text.isEmpty { rows.append("[\(tag):\(text)]") }
            }
        }
        for cue in cues {
            let time = cue.milliseconds
            let stamp = String(format: "[%02lld:%02lld.%03lld]", Int64(time / 60_000), Int64(time / 1_000 % 60), Int64(time % 1_000))
            // Blank rows keep closely spaced independent lyrics distinct when parsed again.
            if !rows.isEmpty { rows.append("") }
            rows.append(stamp + singleLine(cue.line.text))
            for language in cue.line.translations.keys.sorted() {
                if let translation = cue.line.translations[language], !translation.isEmpty {
                    rows.append(stamp + singleLine(translation))
                }
            }
        }
        return Data((rows.joined(separator: "\n") + "\n").utf8)
    }

    private static func singleLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        // Ensure a timestamp-shaped lyric prefix is parsed as text.
        return line.hasPrefix("[") ? " " + line : line
    }
}
