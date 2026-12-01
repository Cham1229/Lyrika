import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Looks up LRCLIB lyrics using one remote policy snapshot.
public struct LRCLIBProvider: LyricsProviderProtocol {
    public let id: LyricProviderID = .lrclib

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

    public func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        let result: LookupResult
        do {
            result = try await lookup(
                title: query.title, artist: query.artist, album: query.track.album,
                duration: query.track.duration, config: config, fuzzyMatch: query.fuzzyMatch,
                timeout: timeout
            )
        } catch let LookupError.httpStatus(status, _) {
            throw LyricsProviderError.httpStatus(status)
        }
        switch result {
        case let .synced(lyrics), let .plain(lyrics):
            let metadata = lyrics.metadata
            return [LyricsCandidate(
                provider: id, serviceToken: metadata.serviceToken ?? "",
                title: metadata.title ?? query.title, artist: metadata.artist ?? query.artist,
                duration: metadata.duration ?? query.track.duration, inlineLyrics: lyrics
            )]
        case .instrumental:
            throw LyricsProviderError.instrumental
        case .noMatch:
            return []
        }
    }

    public func searchForSelection(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        guard let settings = config.providers.first(where: { $0.id == id.rawValue }), settings.enabled else { return [] }
        let (data, response) = try await request(path: "/api/search", query: [
            URLQueryItem(name: "track_name", value: query.title),
            URLQueryItem(name: "artist_name", value: query.artist.isEmpty ? nil : query.artist)
        ], timeout: timeout)
        guard response.statusCode == 200 else { return [] }
        let filter = LyricsLineFilter(policy: config.filter)
        return try JSONDecoder().decode([Record].self, from: data).compactMap { record in
            guard let title = record.title, let token = record.id else { return nil }
            switch record.result(allowPlain: true, filter: filter, score: 0, remoteURL: response.url) {
            case let .synced(lyrics), let .plain(lyrics):
                return LyricsCandidate(provider: id, serviceToken: String(token), title: title,
                                       artist: record.artistName ?? "", duration: record.duration, inlineLyrics: lyrics)
            case .instrumental, .noMatch:
                return nil
            }
        }
    }

    public func fetchLyrics(
        token: String, query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics {
        guard let id = Int(token), id > 0 else { throw LyricsProviderError.notFound }
        let (data, response) = try await request(path: "/api/get/\(id)", query: [], timeout: timeout)
        guard response.statusCode == 200 else { throw LyricsProviderError.notFound }
        let record = try JSONDecoder().decode(Record.self, from: data)
        switch record.result(allowPlain: true, filter: LyricsLineFilter(policy: config.filter), score: 0,
                             remoteURL: response.url) {
        case let .synced(lyrics), let .plain(lyrics): return lyrics
        case .instrumental: throw LyricsProviderError.instrumental
        case .noMatch: throw LyricsProviderError.notFound
        }
    }

    public func lookup(
        title: String,
        artist: String,
        album: String? = nil,
        duration: TimeInterval? = nil,
        config: LyricsRemoteConfig,
        fuzzyMatch: Bool = false,
        timeout: TimeInterval? = nil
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
        let filter = LyricsLineFilter(policy: config.filter)
        let sourceTimeout = Double(settings.timeoutMS) / 1_000
        let requestTimeout = min(timeout ?? sourceTimeout, sourceTimeout)
        guard requestTimeout.isFinite, requestTimeout > 0 else { throw LyricsProviderError.timedOut }
        if let seconds = duration?.rounded(), (1...3600).contains(seconds) {
            let signature = query + [
                URLQueryItem(name: "album_name", value: album ?? ""),
                URLQueryItem(name: "duration", value: String(Int(seconds))),
            ]
            let (data, response) = try await request(path: "/api/get", query: signature, timeout: requestTimeout)
            if response.statusCode == 200 {
                let record = try JSONDecoder().decode(Record.self, from: data)
                let result = record.result(allowPlain: allowPlain, filter: filter, score: 1, remoteURL: response.url)
                if result != .noMatch { return result }
            }
        }

        guard settings.maxCandidates > 0 else { return .noMatch }
        let (data, response) = try await request(path: "/api/search", query: query, timeout: requestTimeout)
        guard response.statusCode == 200 else { return .noMatch }

        let scorer = LyricsQualityScorer(
            titles: [title, aliasedTitle].compactMap { $0 },
            artists: [artist, alias?.canonicalArtist].compactMap { $0 },
            duration: duration,
            fuzzyMatch: fuzzyMatch,
            policy: config.scoring
        )
        let records = try JSONDecoder().decode([Record].self, from: data)
        let candidates = records.compactMap { record -> (record: Record, score: Double)? in
            guard let title = record.title, let artist = record.artistName,
                  let score = scorer.match(title: title, artist: artist, duration: record.duration) else {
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
        path: String, query: [URLQueryItem], timeout: TimeInterval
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

        var request = URLRequest(url: url, timeoutInterval: timeout)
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

        func result(allowPlain: Bool, filter: LyricsLineFilter, score: Double, remoteURL: URL?) -> LookupResult {
            if instrumental == true { return .instrumental }

            if let syncedLyrics {
                let parsed = LRCParser.parse(syncedLyrics)
                if parsed.lines.contains(where: { !$0.text.isEmpty }) {
                    return .synced(Lyrics(
                        format: parsed.format, lines: filter.markCredits(in: parsed.lines), lrcOffsetMS: parsed.lrcOffsetMS,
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
                format: .plain, lines: filter.markCredits(in: lines),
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

    private static let defaultHTTPClient = URLSessionHTTPClient(session: URLSession(
        configuration: .ephemeral,
        delegate: HTTPSRedirectDelegate(),
        delegateQueue: nil
    ))
}
