import Foundation
import LyricsEngineKit

public struct CurrentPlaybackSnapshot: Sendable {
    private let record: SnapshotRecord
    public let artworkJPEG: Data?

    package init(record: SnapshotRecord, artworkJPEG: Data?) {
        self.record = record
        self.artworkJPEG = artworkJPEG
    }

    public var id: UUID { record.id }
    public var playbackGeneration: UInt64 { record.playbackGeneration }
    public var artworkID: UUID? { record.artworkID }
    public var phase: PlaybackProjection.Phase { record.phase }
    public var track: MusicTrack? { record.track }
    public var playback: PlaybackState? { record.playback }
    public var lyrics: LyricPresentation { record.lyrics }
    public var isReconnecting: Bool { record.isReconnecting ?? false }
    public var isPendingSync: Bool { record.isPendingSync ?? false }
    public var trackOffsetSeconds: TimeInterval { record.trackOffsetSeconds ?? 0 }
    public var globalDelayMS: Int { record.globalDelayMS ?? 0 }
    package var lastConfirmedAt: Date? { record.lastConfirmedAt ?? playback?.observedAt }

    public func matchesPlaybackRound(of state: LyricsActivityState) -> Bool {
        guard let playbackRoundID = record.playbackRoundID else { return false }
        return playbackRoundID == state.playbackRoundID
    }

    public func currentLine(at date: Date) -> LyricsLine? {
        guard case let .timeline(timeline) = lyrics,
              let index = lyricIndex(in: timeline, at: date) else { return nil }
        return timeline.lines[index]
    }

    package func lyricIndex(in timeline: Lyrics, at date: Date) -> Int? {
        guard let effective = effectiveLyricPosition(in: timeline, at: date) else { return nil }
        return timeline.activeLineIndex(at: effective)
    }

    package func effectiveLyricPosition(in timeline: Lyrics, at date: Date) -> TimeInterval? {
        guard let position = playback?.extrapolatedPosition(at: date) else { return nil }
        return timeline.effectivePosition(
            position, trackOffsetSeconds: trackOffsetSeconds, globalDelayMS: globalDelayMS
        )
    }
}

public struct CurrentPlaybackSnapshotReader: Sendable {
    private let file: SnapshotFile

    public init(directory: URL = AppGroupResolver.current.directory) {
        file = SnapshotFile(directory: directory)
    }

    public func read() throws -> CurrentPlaybackSnapshot? {
        try file.coordinate(.read) { url in
            guard let record = try SnapshotFile.readRecord(at: url) else { return nil }
            let artwork = try record.artworkID.map { try Data(contentsOf: file.artworkURL(for: $0)) }
            return CurrentPlaybackSnapshot(record: record, artworkJPEG: artwork)
        }
    }
}

package struct SnapshotRecord: Codable, Sendable {
    package let schemaVersion: Int
    package let id: UUID
    package let playbackGeneration: UInt64
    package let playbackRoundID: UUID?
    package let phase: PlaybackProjection.Phase
    package let track: MusicTrack?
    package let playback: PlaybackState?
    package let lyrics: LyricPresentation
    package let trackOffsetSeconds: TimeInterval?
    package let globalDelayMS: Int?
    package let artworkID: UUID?
    package let isReconnecting: Bool?
    package let isPendingSync: Bool?
    package let lastConfirmedAt: Date?

    package init(generation: UInt64, projection: PlaybackProjection, artworkID: UUID?) {
        schemaVersion = 1
        id = UUID()
        playbackGeneration = generation
        playbackRoundID = projection.round?.id
        phase = projection.phase
        track = projection.track
        playback = projection.playback
        lyrics = projection.lyrics
        trackOffsetSeconds = projection.trackOffsetSeconds
        globalDelayMS = projection.globalDelayMS
        self.artworkID = artworkID
        isReconnecting = projection.isReconnecting
        isPendingSync = projection.isPendingSync
        lastConfirmedAt = projection.lastConfirmedAt
    }

    package func matches(generation: UInt64, projection: PlaybackProjection, artworkID: UUID?) -> Bool {
        let confirmationIsCurrent: Bool
        if let lastConfirmedAt, let confirmedAt = projection.lastConfirmedAt {
            // Equivalent position observations maintain freshness without writing at the player's sample rate.
            confirmationIsCurrent = confirmedAt.timeIntervalSince(lastConfirmedAt) < 2
        } else {
            confirmationIsCurrent = lastConfirmedAt == projection.lastConfirmedAt
        }
        return playbackGeneration == generation && playbackRoundID == projection.round?.id
            && phase == projection.phase && track == projection.track
            && playback == projection.playback && lyrics == projection.lyrics && self.artworkID == artworkID
            && (trackOffsetSeconds ?? 0) == projection.trackOffsetSeconds
            && (globalDelayMS ?? 0) == projection.globalDelayMS
            && (isReconnecting ?? false) == projection.isReconnecting
            && (isPendingSync ?? false) == projection.isPendingSync && confirmationIsCurrent
    }
}

package struct SnapshotFile: Sendable {
    package enum Access { case read, replace }
    package let url: URL
    package let artworkDirectory: URL

    package init(directory: URL) {
        url = directory.appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent("current.json")
        artworkDirectory = directory.appendingPathComponent("artwork", isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
    }

    package func artworkURL(for id: UUID) -> URL {
        artworkDirectory.appendingPathComponent(id.uuidString).appendingPathExtension("jpg")
    }

    package static func readRecord(at url: URL) throws -> SnapshotRecord? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
        let record = try JSONDecoder().decode(SnapshotRecord.self, from: data)
        guard record.schemaVersion == 1 else { throw CocoaError(.fileReadUnsupportedScheme) }
        return record
    }

    #if !canImport(Darwin)
    private static let testProcessLock = NSLock()
    #endif

    package func coordinate<T>(_ access: Access, _ work: (URL) throws -> T) throws -> T {
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<T, Error>?
        switch access {
        case .read:
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { file in
                result = Result { try work(file) }
            }
        case .replace:
            coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { file in
                result = Result { try work(file) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
        #else
        try Self.testProcessLock.withLock { try work(url) }
        #endif
    }
}
