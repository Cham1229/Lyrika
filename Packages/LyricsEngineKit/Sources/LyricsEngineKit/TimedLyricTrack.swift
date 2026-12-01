import Foundation

enum TimedLyricTrack {
    /// Assign each auxiliary cue to its closest original line within 250 ms.
    static func align(
        _ source: String?, to lines: [LyricsLine], excluding isFiltered: (String) -> Bool
    ) -> [Int: String] {
        guard let source, !lines.isEmpty else { return [:] }
        var matches: [Int: (text: String, distanceMS: Double)] = [:]
        for cue in LRCParser.parse(source).lines where !cue.text.isEmpty && !isFiltered(cue.text) {
            guard let index = lines.indices.min(by: {
                distanceMS(cue, lines[$0]) < distanceMS(cue, lines[$1])
            }) else { continue }
            let distance = distanceMS(cue, lines[index])
            guard distance <= 250, matches[index].map({ distance < $0.distanceMS }) ?? true else { continue }
            matches[index] = (cue.text, distance)
        }
        return matches.mapValues(\.text)
    }

    private static func distanceMS(_ lhs: LyricsLine, _ rhs: LyricsLine) -> Double {
        (abs(lhs.startTime - rhs.startTime) * 1_000).rounded()
    }
}
