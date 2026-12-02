import Foundation

public enum LRCXParser {
    public static func parse(_ source: String) -> Lyrics {
        LRCParser.parse(source, format: .lrcx)
    }

    private static let track = #/^\[(tt|tr|fu|rb|ro)(?::([^\]]*))?\]/#
    private static let wordTime = #/<([0-9]+),([0-9]+)>/#
    private static let range = #/<([^,<>]+),([0-9]+),([0-9]+)>/#

    static func attachment(in line: Substring) -> (key: String, language: String, body: String)? {
        guard let tag = line.prefixMatch(of: track) else { return nil }
        let language = tag.2.map(String.init).flatMap { $0.isEmpty ? nil : $0 } ?? "default"
        return (String(tag.1), language, line[tag.range.upperBound...].trimmingCharacters(in: .whitespaces))
    }

    struct Attachments {
        var translations: [String: String] = [:]
        var timing: [(offset: Int, index: Int)] = []
        var furigana: [RangeAnnotation] = []
        var romaji: String?

        mutating func add(_ track: (key: String, language: String, body: String)) {
            switch track.key {
            case "tr":
                if !track.body.isEmpty { translations[track.language] = track.body }
            case "tt":
                timing = Self.wordTimes(in: track.body)
            case "fu", "rb":
                let body = track.body.isEmpty ? track.language : track.body
                furigana = Self.ranges(in: body)
            case "ro":
                let rangeText = Self.ranges(in: track.body).map(\.content)
                romaji = rangeText.isEmpty ? track.body : rangeText.joined(separator: " ")
            default:
                break
            }
        }

        mutating func removeInlineTiming(from text: String) -> String {
            timing = Self.wordTimes(in: text)
            return text.replacing(wordTime, with: "")
        }

        func annotations(text: String) -> [RangeAnnotation] {
            furigana.filter { $0.charStart < $0.charEnd && $0.charEnd <= text.count }
        }

        func segments(text: String, start: Int, next: Int?) -> [InlineTimeSegment]? {
            let characterCount = text.count
            let points = timing.filter { $0.index <= characterCount }.sorted { $0.index < $1.index }
            var segments: [InlineTimeSegment] = []
            for (index, point) in points.enumerated() where point.index < characterCount {
                let nextPoint = index + 1 < points.count ? points[index + 1] : nil
                let endIndex = nextPoint?.index ?? characterCount
                let endOffset = Double(nextPoint?.offset ?? max(0, (next ?? start) - start))
                let duration = endOffset - Double(point.offset)
                // A final marker at the text's end gives the exact end. Otherwise use the next
                // lyric timestamp or give the final word a short highlight on a terminal line.
                let fallback = nextPoint == nil && duration <= 0 ? 500.0 : duration
                guard endIndex > point.index, fallback > 0 else { continue }
                segments.append(InlineTimeSegment(
                    charStart: point.index, charEnd: endIndex,
                    startTime: (Double(start) + Double(point.offset)) / 1_000, duration: fallback / 1_000
                ))
            }
            return segments.isEmpty ? nil : segments
        }

        private static func wordTimes(in body: String) -> [(offset: Int, index: Int)] {
            body.matches(of: wordTime).compactMap {
                guard let offset = Int($0.1), let index = Int($0.2) else { return nil }
                return (offset, index)
            }
        }

        private static func ranges(in body: String) -> [RangeAnnotation] {
            body.matches(of: range).compactMap {
                guard let start = Int($0.2), let end = Int($0.3) else { return nil }
                return RangeAnnotation(charStart: start, charEnd: end, content: String($0.1))
            }
        }
    }
}
