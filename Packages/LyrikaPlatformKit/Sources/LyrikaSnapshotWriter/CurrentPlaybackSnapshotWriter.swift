import Foundation
import LyricsEngineKit
import LyrikaPlatformKit

/// The main process owns one writer and sends it projections from its PlaybackCoordinator.
public actor CurrentPlaybackSnapshotWriter {
    private let file: SnapshotFile
    private var latest: PlaybackProjection?
    private var generationBase: UInt64?
    private var artwork: (id: UUID, jpeg: Data)?

    public init(directory: URL = AppGroupResolver.current.directory) {
        file = SnapshotFile(directory: directory)
    }

    @discardableResult
    public func publish(_ projection: PlaybackProjection) throws -> CurrentPlaybackSnapshot? {
        guard projection.revision > 0, projection.revision >= (latest?.revision ?? 0) else { return nil }
        if projection.round != latest?.round || projection.track?.artworkURL != latest?.track?.artworkURL {
            artwork = nil
        }
        latest = projection
        return try commit(projection)
    }

    @discardableResult
    public func publishArtwork(_ jpeg: Data, for round: PlaybackRound, source: URL? = nil) throws -> CurrentPlaybackSnapshot? {
        guard let latest, latest.round == round, latest.track?.artworkURL == source else { return nil }
        guard !jpeg.isEmpty, jpeg.count <= 128 * 1024 else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        if artwork?.jpeg != jpeg { artwork = (UUID(), jpeg) }
        return try commit(latest)
    }

    private func commit(_ projection: PlaybackProjection) throws -> CurrentPlaybackSnapshot? {
        let files = FileManager.default
        try files.createDirectory(at: file.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try file.coordinate(.replace) { url in
            let existing: SnapshotRecord?
            do {
                existing = try SnapshotFile.readRecord(at: url)
            } catch is DecodingError {
                existing = nil
            }
            let base = generationBase ?? existing?.playbackGeneration ?? 0
            let generation = base + projection.generation
            guard generation >= (existing?.playbackGeneration ?? 0) else { return nil }
            let artworkID = artwork?.id
            if existing?.matches(generation: generation, projection: projection, artworkID: artworkID) == true { return nil }

            // Artwork is immutable. Replacing the manifest commits both payloads together.
            let record = SnapshotRecord(generation: generation, projection: projection, artworkID: artworkID)
            let data = try JSONEncoder().encode(record)
            if let artwork, artwork.id != existing?.artworkID {
                try files.createDirectory(at: file.artworkDirectory, withIntermediateDirectories: true)
                try artwork.jpeg.write(to: file.artworkURL(for: artwork.id), options: .atomic)
            }
            try data.write(to: url, options: .atomic)
            if generationBase == nil || existing?.artworkID != artworkID {
                pruneArtwork(keeping: artworkID)
            }
            generationBase = base
            return CurrentPlaybackSnapshot(record: record, artworkJPEG: artwork?.jpeg)
        }
    }

    private func pruneArtwork(keeping id: UUID?) {
        let files = FileManager.default
        let entries = (try? files.contentsOfDirectory(at: file.artworkDirectory, includingPropertiesForKeys: nil)) ?? []
        for url in entries where url.pathExtension == "jpg" {
            if let oldID = UUID(uuidString: url.deletingPathExtension().lastPathComponent), oldID != id {
                try? files.removeItem(at: url)
            }
        }
    }
}
