import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Looks up LRCLIB lyrics using one remote policy snapshot.
public struct LRCLIBProvider: Sendable {
    public enum LookupResult: Equatable, Sendable {
        case synced(Lyrics)
        case plain(Lyrics)
        case instrumental
        case noMatch
    }

    public enum LookupError: Error, Equatable, Sendable {
        case invalidURL
        case invalidResponse
        case httpStatus(Int, retryAfter: String?)
    }

    private let httpClient: any HTTPClientProtocol

    public init(httpClient: (any HTTPClientProtocol)? = nil) {
        self.httpClient = httpClient ?? Self.defaultHTTPClient
    }

    public func lookup(
        title: String,
        artist: String,
        album: String? = nil,
        duration: TimeInterval? = nil,
        config: LyricsRemoteConfig,
        fuzzyMatch: Bool = false
    ) async throws -> LookupResult {
        guard let settings = config.providers.first(where: { $0.id == LyricProviderID.lrclib.rawValue }),
              settings.enabled,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .noMatch
        }

        let alias = config.singerAliases[artist]
        let aliasedTitle = alias?.tracks[title]
        let query = [
            URLQueryItem(name: "track_name", value: settings.preferAliasedQuery ? (aliasedTitle ?? title) : title),
            URLQueryItem(name: "artist_name", value: settings.preferAliasedQuery ? (alias?.canonicalArtist ?? artist) : artist),
        ]
        let allowPlain = config.featureFlags.enablePlainLyricsFallback
        let filter = try LineFilter(config.filter)
        if let seconds = duration?.rounded(), (1...3600).contains(seconds) {
            let signature = query + [
                URLQueryItem(name: "album_name", value: album ?? ""),
                URLQueryItem(name: "duration", value: String(Int(seconds))),
            ]
            let (data, response) = try await request(path: "/api/get", query: signature, timeoutMS: settings.timeoutMS)
            if response.statusCode == 200 {
                let record = try JSONDecoder().decode(Record.self, from: data)
                let result = record.result(allowPlain: allowPlain, filter: filter, score: 1, remoteURL: response.url)
                if result != .noMatch { return result }
            }
        }

        guard settings.maxCandidates > 0 else { return .noMatch }
        let (data, response) = try await request(path: "/api/search", query: query, timeoutMS: settings.timeoutMS)
        guard response.statusCode == 200 else { return .noMatch }

        let matcher = LRCLIBSearchMatcher(
            titles: [title, aliasedTitle].compactMap { $0 },
            artists: [artist, alias?.canonicalArtist].compactMap { $0 },
            duration: duration,
            thresholds: config.scoring,
            fuzzyMatch: fuzzyMatch
        )
        let records = try JSONDecoder().decode([Record].self, from: data)
        let candidates = records.compactMap { record -> (record: Record, score: Double)? in
            guard let title = record.title, let artist = record.artistName,
                  let score = matcher.score(title: title, artist: artist, duration: record.duration) else {
                return nil
            }
            return (record, score)
        }.sorted { $0.score > $1.score }

        var fallback: LookupResult = .noMatch
        for (record, score) in candidates.prefix(settings.maxCandidates) {
            let result = record.result(allowPlain: allowPlain, filter: filter, score: score, remoteURL: response.url)
            switch (result, fallback) {
            case (.synced, _): return result
            case (.plain, .noMatch), (.plain, .instrumental), (.instrumental, .noMatch): fallback = result
            default: break
            }
        }
        return fallback
    }

    private func request(
        path: String, query: [URLQueryItem], timeoutMS: Int
    ) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lrclib.net"
        components.path = path
        components.queryItems = query
        // LRCLIB interprets an unescaped plus as a space in query values.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw LookupError.invalidURL }

        var request = URLRequest(url: url, timeoutInterval: Double(timeoutMS) / 1_000)
        request.httpMethod = "GET"
        request.setValue("Lyrika/1.0 (https://github.com/Cham1229/Lyrika)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await httpClient.data(for: request)
        try Task.checkCancellation()
        guard response.url?.isHTTPS == true else { throw LookupError.invalidResponse }
        switch response.statusCode {
        case 200, 204, 404:
            return (data, response)
        default:
            throw LookupError.httpStatus(response.statusCode, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
        }
    }

    private struct Record: Decodable {
        let id: Int?
        let trackName: String?
        let name: String?
        let artistName: String?
        let albumName: String?
        let duration: TimeInterval?
        let instrumental: Bool?
        let syncedLyrics: String?
        let plainLyrics: String?

        var title: String? { trackName ?? name }

        func result(allowPlain: Bool, filter: LineFilter, score: Double, remoteURL: URL?) -> LookupResult {
            if instrumental == true { return .instrumental }

            if let syncedLyrics {
                let parsed = LRCParser.parse(syncedLyrics)
                if parsed.lines.contains(where: { !$0.text.isEmpty }) {
                    return .synced(Lyrics(
                        format: parsed.format, lines: filter.clean(parsed.lines), lrcOffsetMS: parsed.lrcOffsetMS,
                        metadata: metadata(score: score, remoteURL: remoteURL)
                    ))
                }
            }

            guard allowPlain, let plainLyrics else { return .noMatch }
            let text = plainLyrics.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return .noMatch }
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .enumerated().map { index, line in
                    LyricsLine(index: index, startTime: 0, text: String(line))
                }
            return .plain(Lyrics(
                format: .plain, lines: filter.clean(lines),
                metadata: metadata(score: max(0, score - 0.5), remoteURL: remoteURL)
            ))
        }

        private func metadata(score: Double, remoteURL: URL?) -> LyricsMetadata {
            LyricsMetadata(
                provider: .lrclib, serviceToken: id.map(String.init), title: title, artist: artistName,
                album: albumName, duration: duration, qualityScore: score, remoteURL: remoteURL
            )
        }
    }

    private struct LineFilter {
        private let expressions: [NSRegularExpression]

        init(_ policy: LyricsRemoteConfig.Filter) throws {
            expressions = policy.enabledByDefault
                ? try policy.patterns.map { try NSRegularExpression(pattern: $0, options: .caseInsensitive) }
                : []
        }

        func clean(_ lines: [LyricsLine]) -> [LyricsLine] {
            guard !expressions.isEmpty else { return lines }
            let filtered = lines.map { original in
                var line = original
                let text = line.text.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    let range = NSRange(text.startIndex..., in: text)
                    line.isFilteredOut = expressions.contains { $0.firstMatch(in: text, range: range) != nil }
                }
                return line
            }
            // An empty pause does not make an otherwise hidden song usable.
            let hasVisibleText = filtered.contains { line in
                !line.isFilteredOut && !line.text.trimmingCharacters(in: .whitespaces).isEmpty
            }
            return hasVisibleText ? filtered : lines
        }
    }

    private static let defaultHTTPClient = URLSessionHTTPClient(session: URLSession(
        configuration: .ephemeral,
        delegate: HTTPSRedirectDelegate(),
        delegateQueue: nil
    ))
}
