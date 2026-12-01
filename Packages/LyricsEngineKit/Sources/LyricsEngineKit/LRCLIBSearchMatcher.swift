import Foundation

/// Metadata matching for LRCLIB fallback search results.
struct LRCLIBSearchMatcher {
    private let titles: [String]
    private let artists: [Set<String>]
    private let duration: TimeInterval?
    private let minScore: Double
    private let minTitleScore: Double
    private let fuzzyMatch: Bool

    init(
        titles: [String], artists: [String], duration: TimeInterval?,
        thresholds: LyricsRemoteConfig.Scoring, fuzzyMatch: Bool
    ) {
        self.titles = titles.map { Self.normalizedTitle($0, fuzzyMatch: fuzzyMatch) }
        self.artists = artists.map(Self.artistNames)
        self.duration = duration
        minScore = fuzzyMatch ? thresholds.fuzzyMinScore : thresholds.strictMinScore
        minTitleScore = fuzzyMatch ? thresholds.fuzzyMinTitleScore : thresholds.strictMinTitleScore
        self.fuzzyMatch = fuzzyMatch
    }

    func score(title: String, artist: String, duration candidateDuration: TimeInterval?) -> Double? {
        let title = Self.normalizedTitle(title, fuzzyMatch: fuzzyMatch)
        let titleScore = titles.map { Self.titleSimilarity($0, title) }.max() ?? 0
        guard titleScore >= minTitleScore else { return nil }

        let candidateArtists = Self.artistNames(artist)
        let artistScore = artists.map { names in
            let union = names.union(candidateArtists)
            return union.isEmpty ? 0 : Double(names.intersection(candidateArtists).count) / Double(union.count)
        }.max() ?? 0

        var durationScore = 0.75
        if let duration, duration.isFinite, duration > 0,
           let candidateDuration, candidateDuration.isFinite, candidateDuration > 0 {
            let delta = abs(duration - candidateDuration)
            durationScore = min(1, max(0, 1 - (delta - 2) / 18))
        }
        let score = 0.50 * titleScore + 0.30 * artistScore + 0.20 * durationScore
        return score >= minScore ? score : nil
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func normalizedTitle(_ title: String, fuzzyMatch: Bool) -> String {
        let title = normalize(title)
        guard fuzzyMatch else { return title }
        return title.replacingOccurrences(
            of: #"\s*[\(\[]\s*(?:remaster\w*|feat\.?|ft\.?)\b[^\)\]]*[\)\]]"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespaces)
    }

    private static func artistNames(_ artist: String) -> Set<String> {
        Set(normalize(artist).split(whereSeparator: { "&,/".contains($0) }).map { normalize(String($0)) }
            .filter { !$0.isEmpty })
    }

    private static func titleSimilarity(_ lhs: String, _ rhs: String) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        if lhs == rhs { return 1 }
        if lhs.contains(rhs) || rhs.contains(lhs) { return 0.82 }

        let target = Array(rhs)
        var previous = Array(0...target.count)
        var current = previous
        for (row, character) in lhs.enumerated() {
            current[0] = row + 1
            for (column, compared) in target.enumerated() {
                let substitution = previous[column] + (character == compared ? 0 : 1)
                current[column + 1] = min(current[column] + 1, previous[column + 1] + 1, substitution)
            }
            swap(&previous, &current)
        }
        return 1 - Double(previous[target.count]) / Double(max(lhs.count, target.count))
    }
}
