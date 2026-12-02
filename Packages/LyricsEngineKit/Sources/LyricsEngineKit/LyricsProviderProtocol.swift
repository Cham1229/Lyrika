import Foundation

/// One metadata variant of the current track. The engine searches original and mapped names.
public struct LyricsSearchQuery: Hashable, Sendable {
    public let track: MusicTrack
    public let title: String
    public let artist: String
    public let fuzzyMatch: Bool
}

public struct LyricsCandidate: Hashable, Sendable {
    public let provider: LyricProviderID
    public let serviceToken: String
    public let title: String
    public let artist: String
    public let duration: TimeInterval?
    public let inlineLyrics: Lyrics?

    public init(
        provider: LyricProviderID, serviceToken: String, title: String, artist: String,
        duration: TimeInterval? = nil, inlineLyrics: Lyrics? = nil
    ) {
        self.provider = provider
        self.serviceToken = serviceToken
        self.title = title
        self.artist = artist
        self.duration = duration
        self.inlineLyrics = inlineLyrics
    }
}

public enum LyricsProviderError: Error, Equatable, Sendable {
    case notFound, instrumental, timedOut, invalidResponse
    case httpStatus(Int)
}

public protocol LyricsProviderProtocol: Sendable {
    var id: LyricProviderID { get }

    /// Return candidates with their service metadata, or an empty array for a successful miss.
    /// The supplied policy is shared by all calls in this search.
    func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate]

    /// Explicit search can expose versions that a provider's automatic lookup would skip.
    func searchForSelection(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate]

    /// Required for candidates that carry only a service token.
    func fetchLyrics(
        token: String, query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics

    /// AMLL sources resolve eligible platform IDs directly.
    func lookupDirect(
        track: MusicTrack, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics?
}

public extension LyricsProviderProtocol {
    func searchForSelection(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        try await search(query: query, config: config, timeout: timeout)
    }

    func fetchLyrics(
        token: String, query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics {
        throw LyricsProviderError.notFound
    }

    func lookupDirect(
        track: MusicTrack, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics? {
        nil
    }
}
