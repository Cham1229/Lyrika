import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct NetEaseLyricsProvider: LyricsProviderProtocol {
    public let id: LyricProviderID = .netease
    private let httpClient: any HTTPClientProtocol

    public init(httpClient: any HTTPClientProtocol = URLSessionHTTPClient()) {
        self.httpClient = httpClient
    }

    public func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        guard let policy = config.providers.first(where: { $0.id == id.rawValue }),
              policy.enabled, policy.maxCandidates > 0 else { return [] }
        let keyword = [query.title, query.artist].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !keyword.isEmpty else { return [] }

        var request = URLRequest(url: URL(string: "https://music.163.com/api/search/get")!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._* ")
        let encoded = keyword.addingPercentEncoding(withAllowedCharacters: allowed)?
            .replacingOccurrences(of: " ", with: "+")
        guard let encoded else { throw LyricsProviderError.invalidResponse }
        request.httpBody = Data("s=\(encoded)&type=1&offset=0&limit=\(policy.maxCandidates)".utf8)

        let payload = try await response(SearchResponse.self, for: request)
        try Self.validate(code: payload.code)
        guard let result = payload.result else { throw LyricsProviderError.invalidResponse }
        return (result.songs ?? []).prefix(policy.maxCandidates).compactMap { song in
            guard song.id > 0, !song.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return LyricsCandidate(
                provider: id,
                serviceToken: String(song.id),
                title: song.name,
                artist: song.artists.map(\.name).joined(separator: " / "),
                duration: song.duration.flatMap { $0 > 0 ? TimeInterval($0) / 1_000 : nil }
            )
        }
    }

    public func fetchLyrics(
        token: String, query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics {
        guard !token.isEmpty, token.utf8.allSatisfy({ (48...57).contains($0) }),
              let songID = Int64(token), songID > 0 else { throw LyricsProviderError.notFound }
        let (payload, url) = try await lyricResponse(token: token, timeout: timeout)
        guard payload.nolyric != true, payload.uncollected != true else { throw LyricsProviderError.notFound }

        let yrc = payload.yrc?.lyric ?? ""
        let lrc = payload.lrc?.lyric ?? ""
        guard yrc.contains(where: { !$0.isWhitespace }) || lrc.contains(where: { !$0.isWhitespace }) else {
            throw LyricsProviderError.notFound
        }
        let wordTimed = YRCParser.parse(yrc)
        let format: LyricsFormat = wordTimed.isEmpty ? .lrc : .yrc
        let lines = wordTimed.isEmpty ? LRCParser.parse(lrc).lines : wordTimed
        guard lines.contains(where: { $0.text.contains { !$0.isWhitespace } }) else {
            throw LyricsProviderError.invalidResponse
        }
        let filter = LyricsLineFilter(policy: config.filter)
        let translations = TimedLyricTrack.align(payload.tlyric?.lyric, to: lines, excluding: filter.matches)
        let romanizations = TimedLyricTrack.align(payload.romalrc?.lyric, to: lines, excluding: filter.matches)
        let annotated = lines.enumerated().map { index, line in
            LyricsLine(
                index: index, startTime: line.startTime, endTime: line.endTime, text: line.text,
                inlineSegments: line.inlineSegments,
                translations: translations[index].map { ["zh-Hans": $0] } ?? [:],
                romaji: romanizations[index]
            )
        }
        let filteredLines = filter.markCredits(in: annotated)
        return Lyrics(
            format: format, lines: filteredLines,
            metadata: LyricsMetadata(
                provider: id, serviceToken: token,
                hasWordByWord: filteredLines.contains { !$0.isFilteredOut && $0.inlineSegments != nil },
                hasTranslation: filteredLines.contains { !$0.isFilteredOut && !$0.translations.isEmpty },
                remoteURL: url
            )
        )
    }

    private func lyricResponse(token: String, timeout: TimeInterval) async throws -> (LyricResponse, URL) {
        let started = ContinuousClock.now
        do {
            return try await lyricResponse(token: token, host: "music.163.com", timeout: timeout)
        } catch let LyricsProviderError.httpStatus(status) where (500...599).contains(status) {
            let elapsed = started.duration(to: .now).components
            let remaining = timeout - Double(elapsed.seconds) - Double(elapsed.attoseconds) / 1e18
            guard remaining > 0 else { throw LyricsProviderError.timedOut }
            return try await lyricResponse(token: token, host: "interface.music.163.com", timeout: remaining)
        }
    }

    private func lyricResponse(
        token: String, host: String, timeout: TimeInterval
    ) async throws -> (LyricResponse, URL) {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/api/song/lyric"
        components.queryItems = [URLQueryItem(name: "id", value: token)]
            + ["lv", "kv", "tv", "rv", "yv"].map { URLQueryItem(name: $0, value: "-1") }
        guard let url = components.url else { throw LyricsProviderError.invalidResponse }
        let payload = try await response(LyricResponse.self, for: URLRequest(url: url, timeoutInterval: timeout))
        try Self.validate(code: payload.code)
        return (payload, url)
    }

    private func response<Payload: Decodable>(
        _ type: Payload.Type, for request: URLRequest
    ) async throws -> Payload {
        try Task.checkCancellation()
        var request = request
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await httpClient.data(for: request)
        try Task.checkCancellation()
        try Self.validate(code: response.statusCode)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw LyricsProviderError.invalidResponse
        }
    }

    private static func validate(code: Int) throws {
        switch code {
        case 200: return
        case 404: throw LyricsProviderError.notFound
        default: throw LyricsProviderError.httpStatus(code)
        }
    }
}

private struct SearchResponse: Decodable {
    struct Result: Decodable {
        struct Song: Decodable {
            struct Artist: Decodable {
                let name: String
            }
            let id: Int64
            let name: String
            let artists: [Artist]
            let duration: Int?
        }
        let songs: [Song]?
    }
    let code: Int
    let result: Result?
}

private struct LyricResponse: Decodable {
    struct Track: Decodable {
        let lyric: String?
    }
    let code: Int
    let nolyric: Bool?
    let uncollected: Bool?
    let yrc: Track?
    let lrc: Track?
    let tlyric: Track?
    let romalrc: Track?
}
