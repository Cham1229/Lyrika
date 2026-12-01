import Foundation

public enum LRCParser {
    private static let timestamp = #/\[([0-9]{2,}):([0-5][0-9])(?:\.([0-9]{2,3}))?\]/#

    public static func parse(_ source: String) -> Lyrics {
        var timedLines: [(time: TimeInterval, text: String)] = []

        for rawLine in source.split(whereSeparator: \.isNewline) {
            var line = rawLine.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            var timestamps: [TimeInterval] = []

            while let match = line.prefixMatch(of: timestamp) {
                let (_, minutes, seconds, fraction) = match.output
                if let minutes = Double(minutes), let seconds = Double(seconds) {
                    let fractionalSeconds = fraction.flatMap { Double("0.\($0)") } ?? 0
                    let time = minutes * 60 + seconds + fractionalSeconds
                    if time.isFinite { timestamps.append(time) }
                }
                line = line[match.range.upperBound...]
            }

            let text = line.trimmingCharacters(in: .whitespaces)
            timedLines.append(contentsOf: timestamps.map { (time: $0, text: text) })
        }

        let lines = timedLines.sorted { $0.time < $1.time }.enumerated().map { index, line in
            LyricsLine(index: index, startTime: line.time, text: line.text)
        }
        return Lyrics(lines: lines)
    }
}
