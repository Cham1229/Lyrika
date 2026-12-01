import Foundation

enum YRCParser {
    private static let lineHeader = #/\[([0-9]+),([0-9]+)\]/#
    private static let wordMarker = #/\(([0-9]+),([0-9]+),[0-9]+\)/#

    static func parse(_ source: String) -> [LyricsLine] {
        let lines = source.split(whereSeparator: \.isNewline).compactMap(parseLine)
        return lines.sorted { $0.startTime < $1.startTime }.enumerated().map { index, line in
            LyricsLine(
                index: index, startTime: line.startTime, endTime: line.endTime, text: line.text,
                inlineSegments: line.segments
            )
        }
    }

    private struct TimedLine {
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
        let segments: [InlineTimeSegment]
    }

    private static func parseLine(_ rawLine: Substring) -> TimedLine? {
        let line = rawLine.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        guard let header = line.prefixMatch(of: lineHeader),
              let lineStart = Int64(header.output.1), let lineDuration = Int64(header.output.2),
              lineDuration > 0 else { return nil }

        let content = line[header.range.upperBound...]
        let markers = content.matches(of: wordMarker)
        guard markers.first?.range.lowerBound == content.startIndex else { return nil }
        var text = ""
        var segments: [InlineTimeSegment] = []
        for (index, marker) in markers.enumerated() {
            let nextStart = index + 1 < markers.count ? markers[index + 1].range.lowerBound : content.endIndex
            let word = content[marker.range.upperBound..<nextStart]
            let charStart = text.count
            text.append(contentsOf: word)
            let charEnd = text.count
            if charEnd > charStart, let start = Int64(marker.output.1),
               let duration = Int64(marker.output.2), duration > 0 {
                segments.append(InlineTimeSegment(
                    charStart: charStart, charEnd: charEnd,
                    startTime: TimeInterval(start) / 1_000, duration: TimeInterval(duration) / 1_000
                ))
            }
        }
        guard !segments.isEmpty, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return TimedLine(
            startTime: TimeInterval(lineStart) / 1_000,
            endTime: (TimeInterval(lineStart) + TimeInterval(lineDuration)) / 1_000,
            text: text, segments: segments
        )
    }
}
