import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

enum QRCParser {
    private static let lineHeader = #/\[([0-9]+),([0-9]+)\]/#
    private static let wordMarker = #/\(([0-9]+),([0-9]+)\)/#
    private static let lyricAttribute = #/\bLyricContent\s*=\s*(?:"[^"]*"|'[^']*')/#

    static func lyricContent(in source: String) -> String? {
        let source = source.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
        guard source.first == "<" else { return String(source) }

        // XML normalizes literal newlines in attributes. QRC uses them to delimit cues.
        let xml = source.replacing(lyricAttribute) { attribute in
            attribute.0.replacingOccurrences(of: "\r\n", with: "&#10;")
                .replacingOccurrences(of: "\r", with: "&#10;")
                .replacingOccurrences(of: "\n", with: "&#10;")
        }
        let parser = XMLParser(data: Data(xml.utf8))
        let delegate = LyricContentDelegate()
        parser.delegate = delegate
        return parser.parse() ? delegate.content : nil
    }

    static func parse(_ source: String) -> [LyricsLine] {
        let lines = source.split(whereSeparator: \.isNewline).compactMap(parseLine)
        return lines.sorted { $0.startTime < $1.startTime }.enumerated().map { index, line in
            LyricsLine(index: index, startTime: line.startTime, endTime: line.endTime,
                       text: line.text, inlineSegments: line.segments)
        }
    }

    private struct TimedLine {
        let startTime: TimeInterval
        let endTime: TimeInterval
        let text: String
        let segments: [InlineTimeSegment]
    }

    private static func parseLine(_ rawLine: Substring) -> TimedLine? {
        let line = rawLine.drop(while: { $0.isWhitespace })
        guard let header = line.prefixMatch(of: lineHeader),
              let lineStart = Int64(header.output.1), let lineDuration = Int64(header.output.2),
              lineDuration > 0 else { return nil }

        let content = line[header.range.upperBound...]
        var wordStart = content.startIndex
        var text = ""
        var segments: [InlineTimeSegment] = []
        for marker in content.matches(of: wordMarker) {
            let charStart = text.count
            text.append(contentsOf: content[wordStart..<marker.range.lowerBound])
            wordStart = marker.range.upperBound
            let charEnd = text.count
            if charEnd > charStart, let start = Int64(marker.output.1),
               let duration = Int64(marker.output.2), duration > 0 {
                segments.append(InlineTimeSegment(
                    charStart: charStart, charEnd: charEnd,
                    startTime: TimeInterval(start) / 1_000, duration: TimeInterval(duration) / 1_000
                ))
            }
        }
        text.append(contentsOf: content[wordStart...])
        guard !segments.isEmpty, text.contains(where: { !$0.isWhitespace }) else { return nil }
        return TimedLine(
            startTime: TimeInterval(lineStart) / 1_000,
            endTime: (TimeInterval(lineStart) + TimeInterval(lineDuration)) / 1_000,
            text: text, segments: segments
        )
    }
}

private final class LyricContentDelegate: NSObject, XMLParserDelegate {
    var content: String?

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName: String?, attributes attributeDict: [String: String]
    ) {
        if elementName == "Lyric_1", content == nil { content = attributeDict["LyricContent"] }
    }
}
