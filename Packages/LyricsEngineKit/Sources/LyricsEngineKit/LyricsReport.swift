import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum LyricsReportType: String, CaseIterable, Identifiable, Sendable {
    case delay, wrongLyrics = "wrong_lyrics", pureMusic = "pure_music"
    public var id: String { rawValue }
}

public struct LyricsReport: Encodable, Sendable {
    private let platformKey: String
    private let providerID: LyricProviderID
    private let serviceToken: String
    private let reportType: String
    private let suggestedOffsetSeconds: TimeInterval?

    public init?(playback: PlaybackProjection, type: LyricsReportType) {
        guard let key = playback.track?.stableKey, key.rawExternalIDForAMLL != nil else { return nil }
        let lyrics: Lyrics
        switch playback.lyrics {
        case let .timeline(value), let .plain(value): lyrics = value
        default: return nil
        }
        guard lyrics.metadata.provider != .localFile, lyrics.metadata.provider != .customHTTP,
              let token = lyrics.metadata.serviceToken, !token.isEmpty else { return nil }
        platformKey = key.storageKey
        providerID = lyrics.metadata.provider
        serviceToken = token
        reportType = type.rawValue
        suggestedOffsetSeconds = type == .delay ? playback.trackOffsetSeconds : nil
    }

    public func send(endpoint: String, enabled: Bool, client: (any HTTPClientProtocol)? = nil) async throws {
        guard enabled else { throw URLError(.unsupportedURL) }
        let url = try CustomHTTPProvider.validatedEndpoint(endpoint)
            .appendingPathComponent("v1/lyrics/report", isDirectory: false)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(self)
        let (_, response) = try await (client ?? URLSessionHTTPClient.privateEndpoint).data(for: request)
        guard response.url == url, (200..<300).contains(response.statusCode) else {
            throw URLError(.badServerResponse)
        }
    }
}
