import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Resolves inline lyrics from a user-configured endpoint using the Lyrika v1 protocol.
public struct CustomHTTPProvider: LyricsProviderProtocol {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public enum ConfigurationError: Error, Equatable {
        case invalidEndpoint, invalidBearerToken
    }

    static let timeoutMS = 2_500
    public let id: LyricProviderID = .customHTTP
    private let resolveURL: URL
    private let bearerToken: String?
    private let transport: Transport

    public init(endpoint: String, bearerToken: String? = nil, transport: Transport? = nil) throws {
        resolveURL = try Self.validatedEndpoint(endpoint)
            .appendingPathComponent("v1/lyrics/resolve", isDirectory: false)
        if let bearerToken, bearerToken.wholeMatch(of: #/[A-Za-z0-9._~+\/-]+=*/#) == nil {
            throw ConfigurationError.invalidBearerToken
        }
        self.bearerToken = bearerToken
        self.transport = transport ?? { try await URLSessionHTTPClient.privateEndpoint.data(for: $0) }
    }

    static func hasSameConfiguration(_ left: Self?, _ right: Self?) -> Bool {
        left?.resolveURL == right?.resolveURL && left?.bearerToken == right?.bearerToken
    }

    public static func validatedEndpoint(_ endpoint: String) throws -> URL {
        let text = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text, encodingInvalidCharacters: false),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", components.host?.isEmpty == false,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw ConfigurationError.invalidEndpoint
        }
        return url
    }

    public func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        try Task.checkCancellation()
        let policy = config.customHTTPPolicy
        guard policy.enabled, policy.maxCandidates > 0 else { return [] }
        let limit = TimeInterval(min(Self.timeoutMS, policy.timeoutMS)) / 1_000
        guard timeout > 0, limit > 0 else { throw LyricsProviderError.timedOut }

        let track = query.track
        let variant = LyricsSearchQuery.variants(
            for: track, aliases: config.singerAliases, fuzzyMatch: query.fuzzyMatch,
            title: query.title, artist: query.artist
        ).dropFirst().first
        var request = URLRequest(
            url: resolveURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: min(timeout, limit)
        )
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Lyrika-Protocol-Version")
        if let bearerToken { request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(ResolveRequest(
            platform: track.platform, canonicalTrackId: track.stableKey?.canonicalID,
            title: query.title, artist: query.artist, aliasedTitle: variant?.title, aliasedArtist: variant?.artist,
            album: track.album, durationSeconds: track.duration, fuzzyMatch: query.fuzzyMatch
        ))

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            try Task.checkCancellation()
            // Transport errors can carry request details. Report only a provider outcome.
            switch (error as? URLError)?.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw LyricsProviderError.timedOut
            default: throw LyricsProviderError.invalidResponse
            }
        }
        try Task.checkCancellation()
        guard response.url == resolveURL else { throw LyricsProviderError.invalidResponse }
        if response.statusCode == 204 { return [] }
        guard response.statusCode == 200 else { throw LyricsProviderError.httpStatus(response.statusCode) }
        guard let result = try? JSONDecoder().decode(ResolveResponse.self, from: data),
              result.protocolVersion == 1 else { throw LyricsProviderError.invalidResponse }
        if result.candidates.isEmpty { return [] }

        let filter = LyricsLineFilter(policy: config.filter)
        let candidates = result.candidates.prefix(policy.maxCandidates).compactMap { $0.makeCandidate(filter: filter) }
        guard !candidates.isEmpty else { throw LyricsProviderError.invalidResponse }
        return candidates
    }

}

extension URLSessionHTTPClient {
    static let privateEndpoint: URLSessionHTTPClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
        return URLSessionHTTPClient(session: session)
    }()
}

private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // The request belongs only to the endpoint the user configured.
        completionHandler(nil)
    }
}

private struct ResolveRequest: Encodable {
    let platform: MusicPlatform
    let canonicalTrackId: String?
    let title: String
    let artist: String
    let aliasedTitle: String?
    let aliasedArtist: String?
    let album: String?
    let durationSeconds: TimeInterval?
    let fuzzyMatch: Bool
}

private struct ResolveResponse: Decodable {
    let protocolVersion: Int
    let candidates: [ResolveCandidate]
}

private struct ResolveCandidate: Decodable {
    let token: String
    let title: String
    let artist: String
    let durationSeconds: TimeInterval?
    let format: String
    let content: String
    let translationFormat: String?
    let translationContent: String?

    func makeCandidate(filter: LyricsLineFilter) -> LyricsCandidate? {
        guard let parsed = Self.parse(format, content, filter: filter),
              parsed.lines.contains(where: { $0.text.contains { !$0.isWhitespace } }) else { return nil }
        let lines = filter.markCredits(in: translatedLines(parsed, filter: filter))
        let metadata = LyricsMetadata(
            provider: .customHTTP, serviceToken: token, title: title, artist: artist,
            duration: durationSeconds, hasWordByWord: lines.contains { !$0.isFilteredOut && $0.inlineSegments?.isEmpty == false },
            hasTranslation: parsed.metadata.hasTranslation || lines.contains { !$0.translations.isEmpty }
        )
        let lyrics = Lyrics(
            format: parsed.format, lines: lines, isSynced: parsed.isSynced,
            lrcOffsetMS: parsed.lrcOffsetMS, metadata: metadata
        )
        return LyricsCandidate(
            provider: .customHTTP, serviceToken: token, title: title, artist: artist,
            duration: durationSeconds, inlineLyrics: lyrics
        )
    }

    private static func parse(_ format: String, _ content: String, filter: LyricsLineFilter) -> Lyrics? {
        switch LyricsFormat(rawValue: format) {
        case .lrc: return LRCParser.parse(content)
        case .lrcx: return LRCXParser.parse(content)
        case .ttml: return try? TTMLParser.parse(Data(content.utf8))
        case .yrc: return Lyrics(format: .yrc, lines: YRCParser.parse(content))
        case .qrc:
            guard let original = QRCParser.lyricContent(in: content) else { return nil }
            return Lyrics(format: .qrc, lines: QRCParser.parse(original))
        case .krc:
            guard let lines = try? KRCParser.parse(content, filter: filter) else { return nil }
            return Lyrics(format: .krc, lines: lines)
        case .plain:
            let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .enumerated().map { index, line in
                    LyricsLine(index: index, startTime: 0, text: String(line))
                }
            return Lyrics(format: .plain, lines: lines)
        case .none: return nil
        }
    }

    private func translatedLines(_ primary: Lyrics, filter: LyricsLineFilter) -> [LyricsLine] {
        guard let translationFormat, let translationContent, primary.isSynced,
              let translation = Self.parse(translationFormat, translationContent, filter: filter), translation.isSynced else {
            return primary.lines
        }
        let translated = translation.lines.filter { !$0.text.isEmpty && !$0.isFilteredOut }
        var index = translated.startIndex
        return primary.lines.map { line in
            while index + 1 < translated.endIndex,
                  abs(translated[index + 1].startTime - line.startTime) <= abs(translated[index].startTime - line.startTime) {
                index += 1
            }
            guard index < translated.endIndex, abs(translated[index].startTime - line.startTime) <= 0.05,
                  line.translations["default"] == nil else { return line }
            var translations = line.translations
            translations["default"] = translated[index].text
            return LyricsLine(
                index: line.index, startTime: line.startTime, endTime: line.endTime, text: line.text,
                inlineSegments: line.inlineSegments, translations: translations, furigana: line.furigana,
                romaji: line.romaji, backgroundVocals: line.backgroundVocals, isFilteredOut: line.isFilteredOut
            )
        }
    }
}
