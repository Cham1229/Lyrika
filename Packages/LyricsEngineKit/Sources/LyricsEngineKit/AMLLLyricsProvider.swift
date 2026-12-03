import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Direct lookup of AMLL TTML by a stable external track ID.
public struct AMLLLyricsProvider: Sendable {
    public enum Platform: Sendable {
        case appleMusic
        case spotify

        fileprivate var directory: String {
            switch self {
            case .appleMusic: return "am-lyrics"
            case .spotify: return "spotify-lyrics"
            }
        }

        fileprivate func accepts(id: String) -> Bool {
            guard !id.isEmpty else { return false }
            return id.utf8.allSatisfy { byte in
                if (48...57).contains(byte) { return true }
                return self == .spotify && ((65...90).contains(byte) || (97...122).contains(byte))
            }
        }
    }

    public enum LookupError: Swift.Error, Equatable {
        case invalidMirror(URL)
        case httpStatus(Int)
    }

    public static let defaultBaseURLs = [
        URL(string: "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main")!,
        URL(string: "https://cdn.jsdelivr.net/gh/amll-dev/amll-ttml-db@main")!
    ]

    private let enabled: Bool
    private let baseURLs: [URL]
    private let timeout: TimeInterval
    private let httpClient: any HTTPClientProtocol

    public init(
        enabled: Bool = true,
        baseURLs: [URL] = Self.defaultBaseURLs,
        timeout: TimeInterval = 1.2,
        httpClient: any HTTPClientProtocol = URLSessionHTTPClient()
    ) {
        self.enabled = enabled
        self.baseURLs = baseURLs
        self.timeout = timeout
        self.httpClient = httpClient
    }

    /// Returns nil for an ineligible track, a disabled source, or a definitive 404.
    public func lookup(platform: Platform, rawExternalID: String?) async throws -> Lyrics? {
        guard enabled, let id = rawExternalID, platform.accepts(id: id) else { return nil }

        let started = ContinuousClock.now
        for (index, baseURL) in baseURLs.enumerated() {
            try Task.checkCancellation()
            guard baseURL.scheme?.lowercased() == "https", baseURL.host != nil else {
                throw LookupError.invalidMirror(baseURL)
            }
            let url = baseURL.appendingPathComponent(platform.directory).appendingPathComponent("\(id).ttml")
            let elapsed = started.duration(to: .now).components
            let remaining = timeout - Double(elapsed.seconds) - Double(elapsed.attoseconds) / 1e18
            guard remaining > 0 else { throw URLError(.timedOut) }
            let remainingMirrors = baseURLs.count - index
            // Leave time for each subsequent mirror if the current one times out.
            let request = URLRequest(url: url, timeoutInterval: remaining / Double(remainingMirrors))
            let hasMirror = remainingMirrors > 1
            let data: Data
            let response: HTTPURLResponse
            do {
                (data, response) = try await httpClient.data(for: request)
            } catch let error as URLError where hasMirror && error.code == .timedOut {
                continue
            }
            try Task.checkCancellation()

            switch response.statusCode {
            case 200:
                return try TTMLParser.parse(data, provider: .amllTTML, serviceToken: id, remoteURL: url)
            case 404:
                return nil
            case 500...599 where hasMirror:
                continue
            default:
                throw LookupError.httpStatus(response.statusCode)
            }
        }

        return nil
    }
}

extension AMLLLyricsProvider: LyricsProviderProtocol {
    public var id: LyricProviderID { .amllTTML }

    public func search(
        query: LyricsSearchQuery, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> [LyricsCandidate] {
        []
    }

    public func lookupDirect(
        track: MusicTrack, config: LyricsRemoteConfig, timeout: TimeInterval
    ) async throws -> Lyrics? {
        guard enabled, config.amll.enabled,
              let id = track.stableKey?.rawExternalIDForAMLL else { return nil }
        let platform: Platform = track.platform == .appleMusic ? .appleMusic : .spotify
        let source = Self(baseURLs: config.amll.baseURLs, timeout: timeout, httpClient: httpClient)
        do {
            return try await source.lookup(platform: platform, rawExternalID: id)
        } catch let LookupError.httpStatus(status) {
            throw LyricsProviderError.httpStatus(status)
        }
    }
}
