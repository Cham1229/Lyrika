import Foundation

public enum LRCParser {
    private static let timestamp = #/\[(?:([0-9]+):)?([0-9]+):([0-5][0-9])(?:\.([0-9]{1,3}))?\]/#
    private static let secondsOnly = #/\[([0-9]+)(?:\.([0-9]{1,3}))?\]/#
    private static let metadata = #/^\[(ti|ar|al|offset):([^\]]*)\]$/#

    public static func parse(_ source: String) -> Lyrics {
        parse(source, format: .lrc)
    }

    static func parse(_ source: String, format: LyricsFormat) -> Lyrics {
        var entries: [Entry] = []
        var previousRow: [Int] = []
        var metadataValues: [String: String] = [:]
        var attachments: [Int: LRCXParser.Attachments] = [:]

        for rawLine in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = rawLine.drop(while: { $0.isWhitespace || $0 == "\u{FEFF}" })
            if line.isEmpty {
                previousRow = []
                continue
            }
            if let tag = line.trimmingCharacters(in: .whitespaces).wholeMatch(of: metadata) {
                previousRow = []
                metadataValues[String(tag.1)] = tag.2.trimmingCharacters(in: .whitespaces)
                continue
            }

            var times: [Int] = []
            while let match = readTime(in: line, extended: format == .lrcx) {
                times.append(match.milliseconds)
                line = line[match.end...]
            }
            guard !times.isEmpty else {
                previousRow = []
                continue
            }

            if format == .lrcx, let attachment = LRCXParser.attachment(in: line) {
                for time in times { attachments[time, default: .init()].add(attachment) }
                continue
            }
            let text = format == .lrcx ? String(line) : line.trimmingCharacters(in: .whitespaces)
            var inlineTiming = LRCXParser.Attachments()
            let lyric = format == .lrcx ? inlineTiming.removeInlineTiming(from: text) : text
            var row: [Int] = []
            var matched: Set<Int> = []
            for time in times {
                if !lyric.trimmingCharacters(in: .whitespaces).isEmpty,
                   let index = previousRow.filter({
                       !matched.contains($0) && !entries[$0].text.trimmingCharacters(in: .whitespaces).isEmpty
                   }).min(by: { abs(entries[$0].time - time) < abs(entries[$1].time - time) }),
                   abs(entries[index].time - time) <= 50 {
                    entries[index].translations.append(lyric)
                    matched.insert(index)
                    row.append(index)
                } else {
                    row.append(entries.count)
                    entries.append(Entry(time: time, text: lyric, inlineTiming: inlineTiming))
                }
            }
            previousRow = row
        }

        let ordered = entries.sorted { $0.time < $1.time }
        let lines = ordered.enumerated().map { index, entry in
            let nextTime = index + 1 < ordered.count ? ordered[index + 1].time : nil
            let details = attachments[entry.time] ?? .init()
            var translations = details.translations
            if !entry.translations.isEmpty {
                translations["default"] = entry.translations.joined(separator: " / ")
            }
            let timing = details.timing.isEmpty ? entry.inlineTiming : details
            return LyricsLine(
                index: index, startTime: Double(entry.time) / 1_000, text: entry.text,
                inlineSegments: timing.segments(text: entry.text, start: entry.time, next: nextTime),
                translations: translations, furigana: details.annotations(text: entry.text),
                romaji: details.romaji
            )
        }
        return Lyrics(
            format: format, lines: lines, lrcOffsetMS: metadataValues["offset"].flatMap(Int.init) ?? 0,
            metadata: LyricsMetadata(
                provider: .localFile, title: metadataValues["ti"], artist: metadataValues["ar"],
                album: metadataValues["al"],
                hasWordByWord: lines.contains { $0.inlineSegments != nil },
                hasTranslation: lines.contains { !$0.translations.isEmpty }
            )
        )
    }

    private struct Entry {
        let time: Int
        let text: String
        let inlineTiming: LRCXParser.Attachments
        var translations: [String] = []
    }

    private static func readTime(in line: Substring, extended: Bool) -> (milliseconds: Int, end: String.Index)? {
        let seconds: Double
        let end: String.Index
        if let match = line.prefixMatch(of: timestamp) {
            let hours = match.1.flatMap { Double($0) } ?? 0
            guard let minutes = Double(match.2), let wholeSeconds = Double(match.3) else { return nil }
            seconds = hours * 3_600 + minutes * 60 + wholeSeconds + fraction(match.4)
            end = match.range.upperBound
        } else if extended, let match = line.prefixMatch(of: secondsOnly), let wholeSeconds = Double(match.1) {
            seconds = wholeSeconds + fraction(match.2)
            end = match.range.upperBound
        } else {
            return nil
        }
        guard let milliseconds = Int(exactly: (seconds * 1_000).rounded()) else { return nil }
        return (milliseconds, end)
    }

    private static func fraction(_ digits: Substring?) -> Double {
        digits.flatMap { Double("0.\($0)") } ?? 0
    }
}
