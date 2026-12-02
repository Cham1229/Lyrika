import Foundation

/// The current MusicKit entry's identity and metadata, before media library fallback.
public struct AppleMusicTrackSnapshot: Equatable, Sendable {
    public enum Item: Equatable, Sendable {
        case song(String)
        case musicVideo(String)
    }

    public struct LibraryItem: Sendable {
        public let persistentID: UInt64
        public let title: String?
        public let artist: String?
        public let album: String?
        public let duration: TimeInterval
        public let catalogID: String?

        public init(
            persistentID: UInt64, title: String?, artist: String?, album: String?,
            duration: TimeInterval, catalogID: String? = nil
        ) {
            self.persistentID = persistentID
            self.title = title
            self.artist = artist
            self.album = album
            self.duration = duration
            self.catalogID = catalogID
        }
    }

    public let entryID: String
    public let item: Item?
    public let title: String
    public let artist: String
    public let album: String?
    public let duration: TimeInterval?
    public let isrc: String?
    public let artworkURL: URL?

    public init(
        entryID: String, item: Item? = nil, title: String, artist: String, album: String? = nil,
        duration: TimeInterval? = nil, isrc: String? = nil, artworkURL: URL? = nil
    ) {
        self.entryID = entryID
        self.item = item
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.isrc = isrc
        self.artworkURL = artworkURL
    }

    public func libraryMatch(in candidates: [LibraryItem]) -> LibraryItem? {
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        if case .musicVideo = item { return nil }

        let catalogID = resolve().stableKey?.rawExternalIDForAMLL
        let matches = candidates.filter { candidate in
            guard candidate.persistentID != 0, candidate.title == title, candidate.artist == artist else {
                return false
            }
            if let catalogID, let otherID = candidate.catalogID, catalogID != otherID { return false }
            if let album, !album.isEmpty, candidate.album != album { return false }
            // The two frameworks may report durations at different precision.
            if let duration, !(candidate.duration > 0 && abs(candidate.duration - duration) <= 0.5) {
                return false
            }
            return true
        }
        if let catalogID {
            let catalogMatches = matches.filter { $0.catalogID == catalogID }
            if !catalogMatches.isEmpty {
                return catalogMatches.count == 1 ? catalogMatches.first : nil
            }
        }
        return matches.count == 1 ? matches.first : nil
    }

    public func resolve(libraryItem: LibraryItem? = nil) -> MusicTrack {
        let itemID: String?
        let isMusicVideo: Bool
        switch item {
        case let .song(id):
            itemID = Self.canonicalID(id, prefix: "song")
            isMusicVideo = false
        case let .musicVideo(id):
            itemID = Self.canonicalID(id, prefix: "mv")
            isMusicVideo = true
        case nil:
            itemID = nil
            isMusicVideo = false
        }

        let localItem = isMusicVideo ? nil : libraryItem
        let localID = localItem.map { "local:\($0.persistentID)" }
        return MusicTrack(
            platform: .appleMusic,
            stableKey: (itemID ?? localID).flatMap { PlatformTrackKey(platform: .appleMusic, rawID: $0) },
            ephemeralID: entryID,
            title: title, artist: artist, album: album ?? localItem?.album, isrc: isrc,
            duration: duration ?? localItem?.duration,
            artworkURL: artworkURL, isMusicVideo: isMusicVideo
        )
    }

    private static func canonicalID(_ id: String, prefix: String) -> String? {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id != "0" else { return nil }
        return "\(prefix):\(id)"
    }
}
