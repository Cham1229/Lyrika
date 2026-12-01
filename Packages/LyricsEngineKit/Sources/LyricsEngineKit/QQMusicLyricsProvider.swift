import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct QQMusicLyricsProvider: LyricsProviderProtocol {
    public let id: LyricProviderID = .qqMusic
    private let httpClient: any HTTPClientProtocol
    private static let rpcURL = URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!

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

        let payload: SearchPayload = try await rpc(
            module: "music.search.SearchCgiService", method: "DoSearchForQQMusicDesktop",
            parameters: ["query": keyword, "num_per_page": policy.maxCandidates, "search_type": 0, "page_num": 1],
            timeout: timeout
        )
        try Self.validate(code: payload.code ?? 0)
        return (payload.body.song?.list ?? []).prefix(policy.maxCandidates).compactMap { song in
            guard let mid = song.mid, !mid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  song.id.map({ $0 > 0 }) ?? true,
                  !song.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return LyricsCandidate(
                provider: id, serviceToken: mid, title: song.name,
                artist: song.singer.map(\.name).joined(separator: " / "),
                duration: song.interval.flatMap { $0 > 0 ? $0 : nil }
            )
        }
    }

    public func fetchLyrics(
        token: String, query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw LyricsProviderError.notFound }
        let started = ContinuousClock.now
        do {
            let payload: LyricPayload = try await rpc(
                module: "music.musichallSong.PlayLyricServer", method: "GetCgiLyrics",
                parameters: ["songmid": token, "songtype": 0, "qrc": 1, "trans": 1, "roma": 1], timeout: timeout
            )
            return try makeLyrics(from: payload, token: token, url: Self.rpcURL, config: config)
        } catch let error as CancellationError {
            throw error
        } catch {
            return try await compatibilityLyrics(token: token, config: config, timeout: timeout, started: started)
        }
    }

    private func compatibilityLyrics(
        token: String, config: LyricsRemoteConfig, timeout: TimeInterval, started: ContinuousClock.Instant
    ) async throws -> Lyrics {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "c.y.qq.com"
        components.path = "/lyric/fcgi-bin/fcg_query_lyric_new.fcgi"
        components.queryItems = [
            URLQueryItem(name: "songmid", value: token),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "nobase64", value: "0")
        ]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard var url = components.url else { throw LyricsProviderError.invalidResponse }
        let payload: LyricPayload
        do {
            let remaining = try Self.remainingTime(timeout, started: started)
            payload = try await response(for: URLRequest(url: url, timeoutInterval: remaining))
        } catch LyricsProviderError.notFound {
            // The documented .fcgi path can return 404 while QQ serves this CGI at .fcg.
            components.path = "/lyric/fcgi-bin/fcg_query_lyric_new.fcg"
            guard let fallbackURL = components.url else { throw LyricsProviderError.invalidResponse }
            url = fallbackURL
            let remaining = try Self.remainingTime(timeout, started: started)
            payload = try await response(for: URLRequest(url: url, timeoutInterval: remaining))
        }
        return try makeLyrics(from: payload, token: token, url: url, config: config)
    }

    private func makeLyrics(
        from payload: LyricPayload, token: String, url: URL, config: LyricsRemoteConfig
    ) throws -> Lyrics {
        try Self.validate(code: payload.code ?? 0)
        try Self.validate(code: payload.retcode ?? 0)
        guard let encoded = payload.lyric, !encoded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LyricsProviderError.notFound
        }
        guard let original = Self.decodeTrack(encoded) else { throw LyricsProviderError.invalidResponse }
        let wordTimedLines = QRCParser.parse(original)
        let format: LyricsFormat = wordTimedLines.isEmpty ? .lrc : .qrc
        let lines = wordTimedLines.isEmpty ? LRCParser.parse(original).lines : wordTimedLines
        guard lines.contains(where: { $0.text.contains { !$0.isWhitespace } }) else {
            throw LyricsProviderError.invalidResponse
        }

        let filter = LyricsLineFilter(policy: config.filter)
        let translations = TimedLyricTrack.align(Self.decodeTrack(payload.trans), to: lines, excluding: filter.matches)
        let romanizations = TimedLyricTrack.align(Self.decodeTrack(payload.roma), to: lines, excluding: filter.matches)
        let annotated = lines.enumerated().map { index, line in
            LyricsLine(
                index: line.index, startTime: line.startTime, endTime: line.endTime, text: line.text,
                inlineSegments: line.inlineSegments,
                translations: translations[index].map { ["zh-Hans": $0] } ?? [:], romaji: romanizations[index]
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

    private func rpc<Payload: Decodable>(
        module: String, method: String, parameters: [String: Any], timeout: TimeInterval
    ) async throws -> Payload {
        var request = URLRequest(url: Self.rpcURL, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "req": ["module": module, "method": method, "param": parameters]
        ])

        let envelope: RPCResponse<Payload> = try await response(for: request)
        try Self.validate(code: envelope.code)
        guard let result = envelope.req else { throw LyricsProviderError.invalidResponse }
        try Self.validate(code: result.code)
        guard let payload = result.data else { throw LyricsProviderError.invalidResponse }
        return payload
    }

    private func response<Payload: Decodable>(for request: URLRequest) async throws -> Payload {
        try Task.checkCancellation()
        var request = request
        request.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        let (data, response) = try await httpClient.data(for: request)
        try Task.checkCancellation()
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 404 { throw LyricsProviderError.notFound }
            throw LyricsProviderError.httpStatus(response.statusCode)
        }
        do {
            return try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw LyricsProviderError.invalidResponse
        }
    }

    private static func validate(code: Int) throws {
        guard code == 0 else { throw LyricsProviderError.invalidResponse }
    }

    private static func remainingTime(_ timeout: TimeInterval, started: ContinuousClock.Instant) throws -> TimeInterval {
        try Task.checkCancellation()
        let elapsed = started.duration(to: .now).components
        let remaining = timeout - Double(elapsed.seconds) - Double(elapsed.attoseconds) / 1e18
        guard remaining > 0 else { throw LyricsProviderError.timedOut }
        return remaining
    }

    private static func decodeTrack(_ encoded: String?) -> String? {
        guard let encoded,
              let data = Data(base64Encoded: encoded.trimmingCharacters(in: .whitespacesAndNewlines)),
              let content = String(data: data, encoding: .utf8) else { return nil }
        return QRCParser.lyricContent(in: content)
    }
}

private struct RPCResponse<Payload: Decodable>: Decodable {
    struct Result: Decodable {
        let code: Int
        let data: Payload?
    }

    let code: Int
    let req: Result?
}

private struct SearchPayload: Decodable {
    struct Body: Decodable {
        struct SongList: Decodable {
            struct Song: Decodable {
                struct Singer: Decodable {
                    let name: String
                }

                let mid: String?
                let id: Int64?
                let name: String
                let singer: [Singer]
                let interval: TimeInterval?
            }

            let list: [Song]?
        }

        let song: SongList?
    }

    let code: Int?
    let body: Body
}

private struct LyricPayload: Decodable {
    let code: Int?
    let retcode: Int?
    let lyric: String?
    let trans: String?
    let roma: String?
}
