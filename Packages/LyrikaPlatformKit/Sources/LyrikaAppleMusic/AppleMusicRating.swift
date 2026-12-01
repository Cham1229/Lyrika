#if os(iOS)
import Foundation
import LyricsEngineKit
import MusicKit

struct AppleMusicRating {
    private let resource: String
    private let catalogID: String

    init?(track: LyricsEngineKit.MusicTrack) {
        guard let key = track.stableKey, key.platform == .appleMusic else { return nil }
        if let id = key.rawExternalIDForAMLL {
            resource = "songs"
            catalogID = id
        } else if key.canonicalID.hasPrefix("mv:") {
            let id = key.canonicalID.dropFirst(3)
            guard id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            resource = "music-videos"
            catalogID = String(id)
        } else {
            return nil
        }
    }

    func isFavorite() async throws -> Bool {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.music.apple.com"
        url.path = "/v1/me/ratings/\(resource)"
        url.queryItems = [URLQueryItem(name: "ids", value: catalogID)]
        guard let endpoint = url.url else { throw URLError(.badURL) }
        let response = try await MusicDataRequest(urlRequest: URLRequest(url: endpoint)).response()
        return try JSONDecoder().decode(RatingsResponse.self, from: response.data)
            .data.first { $0.id == catalogID }?.attributes.value == 1
    }

    func setFavorite(_ favorite: Bool) async throws {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "api.music.apple.com"
        url.path = "/v1/me/ratings/\(resource)/\(catalogID)"
        guard let endpoint = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: endpoint)
        request.httpMethod = favorite ? "PUT" : "DELETE"
        if favorite {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(#"{"type":"rating","attributes":{"value":1}}"#.utf8)
        }
        _ = try await MusicDataRequest(urlRequest: request).response()
    }

    private struct RatingsResponse: Decodable {
        struct Rating: Decodable {
            struct Attributes: Decodable {
                let value: Int
            }
            let id: String
            let attributes: Attributes
        }
        let data: [Rating]
    }
}
#endif
