import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import LyricsEngineKit

public enum SpotifyWebControl: String, Sendable {
    case play, pause, next, previous

    fileprivate var method: String {
        switch self {
        case .play, .pause: return "PUT"
        case .next, .previous: return "POST"
        }
    }
}

public struct SpotifyWebAPI: Sendable {
    private let http: any HTTPClientProtocol
    private let session: SpotifyWebSession
    private let isPhoneCallActive: @Sendable () async -> Bool
    let now: @Sendable () -> Date

    public init(
        http: any HTTPClientProtocol, session: SpotifyWebSession,
        isPhoneCallActive: @escaping @Sendable () async -> Bool = { false },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        self.session = session
        self.isPhoneCallActive = isPhoneCallActive
        self.now = now
    }

    public func playback() async throws -> PlaybackObservation {
        guard !(await isPhoneCallActive()) else { throw URLError(.callIsActive) }
        let response: Result<(Data, Int), Error>
        do { response = .success(try await request("GET", path: "/v1/me/player")) }
        catch { response = .failure(error) }
        try Task.checkCancellation()
        guard !(await isPhoneCallActive()) else { throw URLError(.callIsActive) }
        let (data, status) = try response.get()
        let observedAt = now()
        if status == 204 { return .idle(observedAt: observedAt) }
        guard let sample = try? JSONDecoder().decode(PlayerState.self, from: data) else {
            throw SpotifyWebError.invalidResponse
        }
        return sample.observation(at: observedAt)
    }

    public func isSaved(_ track: PlatformTrackKey) async throws -> Bool {
        let uri = try libraryURI(for: track)
        let (data, _) = try await request("GET", path: "/v1/me/library/contains", uri: uri)
        guard let results = try? JSONDecoder().decode([Bool].self, from: data), results.count == 1 else {
            throw SpotifyWebError.invalidResponse
        }
        return results[0]
    }

    public func setSaved(_ saved: Bool, track: PlatformTrackKey) async throws {
        let uri = try libraryURI(for: track)
        _ = try await request(saved ? "PUT" : "DELETE", path: "/v1/me/library", uri: uri)
    }

    public func control(_ command: SpotifyWebControl) async throws {
        _ = try await request(command.method, path: "/v1/me/player/\(command.rawValue)", playerCommand: true)
    }

    private func libraryURI(for track: PlatformTrackKey) throws -> String {
        guard track.platform == .spotify, track.rawExternalIDForAMLL?.isEmpty == false else {
            throw SpotifyWebError.unsupportedTrack
        }
        return track.canonicalID
    }

    private func request(
        _ method: String, path: String, uri: String? = nil, playerCommand: Bool = false
    ) async throws -> (Data, Int) {
        var components = URLComponents(string: "https://api.spotify.com")!
        components.path = path
        if let uri {
            // Encode colons as in Spotify's reference example.
            components.percentEncodedQuery = "uris=" + uri.replacingOccurrences(of: ":", with: "%3A")
        }
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = method

        var access = try await session.access()
        var (data, response) = try await send(request, access: access)
        if response.statusCode == 401 {
            access = try await session.access(replacing: access)
            (data, response) = try await send(request, access: access)
            if response.statusCode == 401 { try await session.reject(access) }
        }
        if playerCommand {
            let reason = (try? JSONDecoder().decode(PlayerError.self, from: data))?.error.reason
            if response.statusCode == 403, reason == "PREMIUM_REQUIRED" {
                throw SpotifyWebError.premiumRequired
            }
            if response.statusCode == 404, reason == "NO_ACTIVE_DEVICE" {
                throw SpotifyWebError.noActiveDevice
            }
        }
        guard (200..<300).contains(response.statusCode) else { throw response.spotifyWebError }
        return (data, response.statusCode)
    }

    private func send(
        _ request: URLRequest, access: SpotifyWebSession.Access
    ) async throws -> (Data, HTTPURLResponse) {
        var request = request
        try await session.check(access)
        request.setValue("Bearer \(access.token)", forHTTPHeaderField: "Authorization")
        let result = try await http.data(for: request)
        try await session.check(access)
        return result
    }
}

private struct PlayerError: Decodable {
    struct Detail: Decodable { let reason: String? }
    let error: Detail
}

private struct PlayerState: Decodable {
    let progress_ms: TimeInterval?
    let is_playing: Bool
    let item: Track?

    func observation(at date: Date) -> PlaybackObservation {
        guard let item, let track = item.musicTrack else { return .idle(observedAt: date) }
        let playback = PlaybackState(
            status: is_playing ? .playing : .paused, rawPosition: progress_ms.map { $0 / 1000 },
            duration: track.duration, observedAt: date, source: .spotifyWebPoll
        )
        return .track(track, playback)
    }

    struct Track: Decodable {
        let type: String?
        let id: String?
        let uri: String?
        let is_local: Bool?
        let name: String?
        let duration_ms: TimeInterval?
        let artists: [Artist]?
        let album: Album?
        let external_ids: ExternalIDs?

        var musicTrack: MusicTrack? {
            guard type == "track", let name else { return nil }
            let artist = artists?.map(\.name).joined(separator: ", ") ?? ""
            let duration = duration_ms.map { $0 / 1000 }
            let key = is_local == true ? nil : [id, uri].compactMap { $0 }.lazy.compactMap {
                PlatformTrackKey(platform: .spotify, rawID: $0)
            }.first { $0.rawExternalIDForAMLL?.isEmpty == false }
            return MusicTrack(
                platform: .spotify, stableKey: key,
                ephemeralID: uri ?? "\(name)|\(artist)|\(album?.name ?? "")|\(duration_ms ?? 0)",
                title: name, artist: artist, album: album?.name, isrc: external_ids?.isrc,
                duration: duration, artworkURL: album?.images?.first(where: { $0.url.scheme == "https" })?.url
            )
        }

        struct Artist: Decodable { let name: String }
        struct Album: Decodable {
            let name: String?
            let images: [Image]?
        }
        struct Image: Decodable { let url: URL }
        struct ExternalIDs: Decodable { let isrc: String? }
    }
}
