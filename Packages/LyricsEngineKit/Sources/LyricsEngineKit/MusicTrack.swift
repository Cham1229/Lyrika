import Foundation

public enum MusicPlatform: String, Codable, Hashable, Sendable, CaseIterable {
    case appleMusic = "apple_music"
    case spotify
    case shazam
}

public struct PlatformTrackKey: Codable, Hashable, Sendable {
    public let platform: MusicPlatform
    public let canonicalID: String

    public init?(platform: MusicPlatform, rawID: String) {
        guard let canonicalID = Self.normalize(platform: platform, rawID: rawID) else { return nil }
        self.platform = platform
        self.canonicalID = canonicalID
    }

    public static func normalize(platform: MusicPlatform, rawID: String) -> String? {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        switch platform {
        case .spotify:
            if id.hasPrefix("spotify:") {
                guard Self.hasID(id, prefixes: ["spotify:track:", "spotify:episode:"]) else { return nil }
                return id
            }
            return "spotify:track:\(id)"
        case .appleMusic:
            return Self.hasID(id, prefixes: ["song:", "mv:", "local:"]) ? id : nil
        case .shazam:
            return id
        }
    }

    public var storageKey: String { "\(platform.rawValue)::\(canonicalID)" }

    public var rawExternalIDForAMLL: String? {
        switch platform {
        case .spotify:
            let prefix = "spotify:track:"
            guard canonicalID.hasPrefix(prefix) else { return nil }
            let id = canonicalID.dropFirst(prefix.count)
            guard id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
            else { return nil }
            return String(id)
        case .appleMusic:
            guard canonicalID.hasPrefix("song:") else { return nil }
            let id = canonicalID.dropFirst("song:".count)
            return id.utf8.allSatisfy { (48...57).contains($0) } ? String(id) : nil
        case .shazam:
            return nil
        }
    }

    private static func hasID(_ rawID: String, prefixes: [String]) -> Bool {
        prefixes.contains { rawID.hasPrefix($0) && rawID.count > $0.count }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let platform = try values.decode(MusicPlatform.self, forKey: .platform)
        let id = try values.decode(String.self, forKey: .canonicalID)
        guard let key = Self(platform: platform, rawID: id) else {
            throw DecodingError.dataCorruptedError(forKey: .canonicalID, in: values, debugDescription: "Invalid platform track ID")
        }
        self = key
    }
}

public struct MusicTrack: Codable, Hashable, Sendable {
    public let platform: MusicPlatform
    public let stableKey: PlatformTrackKey?
    public let ephemeralID: String
    public let title: String
    public let artist: String
    public let album: String?
    public let isrc: String?
    public let duration: TimeInterval?
    public let artworkURL: URL?
    public let isMusicVideo: Bool

    public init(
        platform: MusicPlatform, stableKey: PlatformTrackKey? = nil, ephemeralID: String,
        title: String, artist: String, album: String? = nil, isrc: String? = nil,
        duration: TimeInterval? = nil, artworkURL: URL? = nil, isMusicVideo: Bool = false
    ) {
        self.platform = platform
        self.stableKey = stableKey?.platform == platform ? stableKey : nil
        self.ephemeralID = ephemeralID.isEmpty ? UUID().uuidString : ephemeralID
        self.title = title
        self.artist = artist
        self.album = album
        self.isrc = isrc
        self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.artworkURL = artworkURL
        self.isMusicVideo = isMusicVideo
    }

    public var dedupKey: String { stableKey?.storageKey ?? "\(platform.rawValue)::ephemeral::\(ephemeralID)" }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            platform: try values.decode(MusicPlatform.self, forKey: .platform),
            stableKey: try values.decodeIfPresent(PlatformTrackKey.self, forKey: .stableKey),
            ephemeralID: try values.decode(String.self, forKey: .ephemeralID),
            title: try values.decode(String.self, forKey: .title),
            artist: try values.decode(String.self, forKey: .artist),
            album: try values.decodeIfPresent(String.self, forKey: .album),
            isrc: try values.decodeIfPresent(String.self, forKey: .isrc),
            duration: try values.decodeIfPresent(TimeInterval.self, forKey: .duration),
            artworkURL: try values.decodeIfPresent(URL.self, forKey: .artworkURL),
            isMusicVideo: try values.decodeIfPresent(Bool.self, forKey: .isMusicVideo) ?? false
        )
    }
}
