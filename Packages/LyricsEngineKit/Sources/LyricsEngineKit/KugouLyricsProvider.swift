import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct KugouLyricsProvider: LyricsProviderProtocol {
    public let id: LyricProviderID = .kugou
    private let httpClient: any HTTPClientProtocol

    public init(httpClient: (any HTTPClientProtocol)? = nil) {
        self.httpClient = httpClient ?? Self.defaultHTTPClient
    }

    public func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        guard let policy = config.providers.first(where: { $0.id == id.rawValue }),
              policy.enabled, policy.maxCandidates > 0 else { return [] }
        let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = query.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return [] }
        let keyword = artist.isEmpty ? title : "\(artist)-\(title)"
        let durationMS = (query.track.duration ?? 0) * 1_000
        let duration = Int(exactly: durationMS.rounded()) ?? 0
        let url = try Self.url(path: "/search", parameters: [
            ("man", "yes"), ("keyword", keyword), ("duration", String(max(0, duration))),
        ])
        guard let payload = try await response(KugouSearchResponse.self, url: url, timeout: timeout) else { return [] }
        try Self.validate(payload.status)
        guard let records = payload.candidates else { throw LyricsProviderError.invalidResponse }

        return Array(records
            .sorted { ($0.score ?? 0) > ($1.score ?? 0) }
            .lazy.compactMap { record -> LyricsCandidate? in
                guard let id = record.id, let accessKey = record.accessKey,
                      let token = KugouToken(id: id, accessKey: accessKey),
                      let title = record.song, title.contains(where: { !$0.isWhitespace }) else { return nil }
                return LyricsCandidate(
                    provider: self.id, serviceToken: token.value, title: title, artist: record.singer ?? "",
                    duration: record.duration.flatMap { $0 > 0 ? $0 / 1_000 : nil }
                )
            }
            .prefix(policy.maxCandidates))
    }

    public func fetchLyrics(
        token: String, query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics {
        guard let token = KugouToken(value: token) else { throw LyricsProviderError.notFound }
        let url = try Self.url(path: "/download", parameters: [
            ("id", token.id), ("accesskey", token.accessKey), ("fmt", "krc"), ("charset", "utf8"),
        ])
        guard let payload = try await response(KugouDownloadResponse.self, url: url, timeout: timeout) else {
            throw LyricsProviderError.notFound
        }
        try Self.validate(payload.status)
        guard payload.fmt == nil || payload.fmt == "krc", let content = payload.content else {
            throw LyricsProviderError.invalidResponse
        }
        let filter = LyricsLineFilter(policy: config.filter)
        let lines = filter.markCredits(in: try KRCParser.parse(content, filter: filter))
        try Task.checkCancellation()
        return Lyrics(
            format: .krc, lines: lines,
            metadata: LyricsMetadata(
                provider: id, serviceToken: token.value,
                hasWordByWord: lines.contains { !$0.isFilteredOut && $0.inlineSegments != nil },
                hasTranslation: lines.contains { !$0.isFilteredOut && !$0.translations.isEmpty }
            )
        )
    }

    private func response<Payload: Decodable>(
        _ type: Payload.Type, url: URL, timeout: TimeInterval
    ) async throws -> Payload? {
        try Task.checkCancellation()
        let (data, response) = try await httpClient.data(for: URLRequest(url: url, timeoutInterval: timeout))
        try Task.checkCancellation()
        guard response.url?.scheme?.lowercased() == "https" else { throw LyricsProviderError.invalidResponse }
        switch response.statusCode {
        case 200:
            guard let payload = try? JSONDecoder().decode(type, from: data) else {
                throw LyricsProviderError.invalidResponse
            }
            return payload
        case 204, 404:
            return nil
        default:
            throw LyricsProviderError.httpStatus(response.statusCode)
        }
    }

    private static func validate(_ status: Int?) throws {
        guard let status, status != 200 else { return }
        if (400...599).contains(status) { throw LyricsProviderError.httpStatus(status) }
        throw LyricsProviderError.invalidResponse
    }

    private static func url(path: String, parameters: [(String, String)]) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lyrics.kugou.com"
        components.path = path
        components.queryItems = ([("ver", "1"), ("client", "pc")] + parameters).map {
            URLQueryItem(name: $0.0, value: $0.1)
        }
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw LyricsProviderError.invalidResponse }
        return url
    }

    private static let defaultHTTPClient = URLSessionHTTPClient(session: URLSession(
        configuration: .ephemeral, delegate: HTTPSRedirectDelegate(), delegateQueue: nil
    ))
}

private struct KugouToken {
    let id: String
    let accessKey: String
    var value: String { "\(id):\(accessKey)" }

    init?(id: String, accessKey: String) {
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) }),
              accessKey.contains(where: { !$0.isWhitespace }) else { return nil }
        self.id = id
        self.accessKey = accessKey
    }

    init?(value: String) {
        let parts = value.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        self.init(id: String(parts[0]), accessKey: String(parts[1]))
    }
}

private struct KugouSearchResponse: Decodable {
    let status: Int?
    let candidates: [Candidate]?

    struct Candidate: Decodable {
        let id: String?
        let accessKey: String?
        let song: String?
        let singer: String?
        let duration: TimeInterval?
        let score: Int?

        private enum CodingKeys: String, CodingKey {
            case id, song, singer, duration, score
            case accessKey = "accesskey"
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? fields.decode(String.self, forKey: .id))
                ?? (try? fields.decode(Int64.self, forKey: .id)).map(String.init)
            accessKey = try fields.decodeIfPresent(String.self, forKey: .accessKey)
            song = try fields.decodeIfPresent(String.self, forKey: .song)
            singer = try fields.decodeIfPresent(String.self, forKey: .singer)
            duration = try fields.decodeIfPresent(TimeInterval.self, forKey: .duration)
            score = try fields.decodeIfPresent(Int.self, forKey: .score)
        }
    }
}

private struct KugouDownloadResponse: Decodable {
    let status: Int?
    let fmt: String?
    let content: String?
}
