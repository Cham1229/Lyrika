import Foundation

struct LyricsQualityScorer {
    private let titles: [String]
    private let artists: [String]
    private let expectedDuration: TimeInterval?
    private let fuzzyMatch: Bool
    private let policy: LyricsRemoteConfig.Scoring

    init(queries: [LyricsSearchQuery], policy: LyricsRemoteConfig.Scoring) {
        self.init(
            titles: queries.map(\.title), artists: queries.map(\.artist), duration: queries.first?.track.duration,
            fuzzyMatch: queries.first?.fuzzyMatch ?? false, policy: policy
        )
    }

    init(
        titles: [String], artists: [String], duration: TimeInterval?, fuzzyMatch: Bool, policy: LyricsRemoteConfig.Scoring
    ) {
        self.titles = titles
        self.artists = artists
        expectedDuration = duration
        self.fuzzyMatch = fuzzyMatch
        self.policy = policy
    }

    func match(_ candidate: LyricsCandidate, enforceThresholds: Bool = true) -> Double? {
        match(title: candidate.title, artist: candidate.artist, duration: candidate.duration,
              enforceThresholds: enforceThresholds)
    }

    func match(
        title candidateTitle: String, artist candidateArtist: String, duration: TimeInterval?,
        enforceThresholds: Bool = true
    ) -> Double? {
        let title = Self.title(candidateTitle, fuzzy: fuzzyMatch)
        let referenceTitles = titles.map { Self.title($0, fuzzy: fuzzyMatch) }
        let titleScore = referenceTitles
            .filter { Self.versionTags($0) == Self.versionTags(title) }
            .map { Self.titleSimilarity(title, $0) }
            .max() ?? 0
        let artist = Self.artists(candidateArtist)
        let artistScore = artists.map { name -> Double in
            let reference = Self.artists(name)
            let total = artist.union(reference).count
            return total == 0 ? 0 : Double(artist.intersection(reference).count) / Double(total)
        }.max() ?? 0

        let durationScore: Double
        if let expected = expectedDuration, expected.isFinite, expected > 0,
           let actual = duration, actual.isFinite, actual > 0 {
            durationScore = max(0, 1 - max(0, abs(expected - actual) - 2) / 18)
        } else {
            durationScore = 0.75
        }
        let match = 0.50 * titleScore + 0.30 * artistScore + 0.20 * durationScore
        let minimumTitle = fuzzyMatch ? policy.fuzzyMinTitleScore : policy.strictMinTitleScore
        let minimumMatch = fuzzyMatch ? policy.fuzzyMinScore : policy.strictMinScore
        guard !enforceThresholds || (titleScore > 0 && titleScore >= minimumTitle && match >= minimumMatch)
        else { return nil }
        return match
    }

    func quality(_ lyrics: Lyrics, match: Double) -> Double {
        guard lyrics.isSynced else { return match - 0.50 }
        return min(1.25, match
            + (lyrics.metadata.hasWordByWord ? policy.wordByWordBonus : 0)
            + (lyrics.metadata.hasTranslation ? policy.translationBonus : 0))
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func title(_ text: String, fuzzy: Bool) -> String {
        let text = normalized(text)
        guard fuzzy else { return text }
        return normalized(text.replacingOccurrences(
            of: #"\s*[\(\[]\s*(?:(?:\d{4}\s+)?remaster(?:ed)?\b|feat\.?\s|ft\.?\s)[^\)\]]*[\)\]]"#,
            with: "", options: .regularExpression
        ))
    }

    private static func versionTags(_ title: String) -> Set<String> {
        let suffixes = title.components(separatedBy: " - ").dropFirst()
        let modifiers = title.split { ")]".contains($0) }.compactMap { fragment in
            fragment.lastIndex(where: { "([".contains($0) }).map { String(fragment[fragment.index(after: $0)...]) }
        } + suffixes
        let versions = ["live", "acoustic", "remix", "instrumental", "demo", "radio edit", "sped up", "slowed"]
        return Set(versions.filter { version in
            modifiers.contains { $0.range(of: "\\b\(version)\\b", options: .regularExpression) != nil }
        })
    }

    private static func artists(_ text: String) -> Set<String> {
        let names = normalized(text).components(separatedBy: CharacterSet(charactersIn: "&,/"))
        return Set(names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    private static func titleSimilarity(_ left: String, _ right: String) -> Double {
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        if left == right { return 1 }
        if left.contains(right) || right.contains(left) { return 0.82 }
        let lhs = Array(left)
        let rhs = Array(right)
        var previous = Array(0...rhs.count)
        for (leftIndex, character) in lhs.enumerated() {
            var current = [leftIndex + 1]
            for (rightIndex, other) in rhs.enumerated() {
                current.append(min(
                    previous[rightIndex + 1] + 1,
                    current[rightIndex] + 1,
                    previous[rightIndex] + (character == other ? 0 : 1)
                ))
            }
            previous = current
        }
        return 1 - Double(previous[rhs.count]) / Double(max(lhs.count, rhs.count))
    }
}

extension LyricsSearchQuery {
    static func variants(
        for track: MusicTrack, aliases: [String: LyricsRemoteConfig.SingerAlias], fuzzyMatch: Bool,
        title searchTitle: String? = nil, artist searchArtist: String? = nil
    ) -> [Self] {
        let normalize = LyricsQualityScorer.normalized
        let original = Self(track: track, title: searchTitle ?? track.title, artist: searchArtist ?? track.artist,
                            fuzzyMatch: fuzzyMatch)
        let artist = normalize(original.artist)
        let title = normalize(original.title)
        var variants = [original]
        for (name, alias) in aliases.sorted(by: { $0.key < $1.key }) {
            let translations = alias.tracks.sorted(by: { $0.key < $1.key })
            if artist == normalize(name) {
                let translated = translations.first { normalize($0.key) == title }?.value ?? original.title
                variants.append(Self(track: track, title: translated, artist: alias.canonicalArtist, fuzzyMatch: fuzzyMatch))
            } else if artist == normalize(alias.canonicalArtist) {
                let translated = translations.first { normalize($0.value) == title }?.key ?? original.title
                variants.append(Self(track: track, title: translated, artist: name, fuzzyMatch: fuzzyMatch))
            }
        }
        var seen: Set<[String]> = []
        return variants.filter { seen.insert([normalize($0.title), normalize($0.artist)]).inserted }
    }
}
